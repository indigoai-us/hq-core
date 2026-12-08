import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, symlinkSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

const settings = (file) => JSON.parse(readFileSync(new URL(file, import.meta.url), 'utf8'));
const claude = settings('../../../.claude/settings.json');
const grok = settings('../../../.grok/hooks/hq-grok.json');

function registrationFor(config, host, event) {
  const hooks = (config.hooks[event] ?? [])
    .flatMap((group) => group.hooks)
    .filter((hook) => hook.command?.includes('run --host ' + host + ' ' + event + ' '));
  assert.equal(hooks.length, 1, host + ' ' + event + ' native registration');
  return hooks[0];
}

// PreToolUse guards bound the engine with a 20 s watchdog that maps expiry to a
// refusal. Its Perl branch execs inside Perl; the shell itself must never exec.
const WATCHDOG = 'run_hq_pretool() { if command -v timeout >/dev/null 2>&1 && timeout --version >/dev/null 2>&1; then timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" = Windows_NT ] && [ -x /usr/bin/timeout ] && /usr/bin/timeout --version >/dev/null 2>&1; then /usr/bin/timeout --kill-after=1s 20s "$@"; elif [ "${OS:-}" != Windows_NT ] && command -v perl >/dev/null 2>&1; then HQ_PERL_LC_ALL="${LC_ALL-}" HQ_PERL_LC_ALL_SET="${LC_ALL+1}" LC_ALL=C perl -e "if (\\$ENV{HQ_PERL_LC_ALL_SET}) { \\$ENV{LC_ALL} = \\$ENV{HQ_PERL_LC_ALL}; } else { delete \\$ENV{LC_ALL}; } delete @ENV{qw(HQ_PERL_LC_ALL HQ_PERL_LC_ALL_SET)}; alarm 20; exec @ARGV or exit 127" "$@"; else return 125; fi; }; ';

function assertWatchdog(command, host) {
  assert.equal(command.split(WATCHDOG).length, 2, host + ' PreToolUse defines the watchdog once');
  assert.ok(command.includes(WATCHDOG + 'run_hq_pretool "$h" run --host ' + host + ' PreToolUse '),
    host + ' PreToolUse runs the engine under the watchdog');
}

test('Codex PreToolUse runs the engine under the same watchdog', () => {
  const toml = readFileSync(new URL('../../../.codex/config.toml', import.meta.url), 'utf8');
  const commands = [...toml.matchAll(/^\[\[hooks\.PreToolUse\]\]\n[\s\S]*?^command = '(.*)'$/gm)].map((m) => m[1]);
  assert.equal(commands.length, 1, 'one Codex PreToolUse command');
  const [command] = commands;
  assert.equal(command.split(WATCHDOG).length, 2, 'codex PreToolUse defines the watchdog once');
  assert.ok(command.includes(WATCHDOG + 'if run_hq_pretool "$h" run --host codex PreToolUse '),
    'codex PreToolUse runs the engine under the watchdog');
});

test('the watchdog Perl branch carries the perl-child-locale restore step', () => {
  const lib = readFileSync(new URL('../lib/perl-child-locale.sh', import.meta.url), 'utf8');
  const restore = lib.match(/^HQ_PERL_RESTORE_LOCALE='([^']*)'$/m)?.[1];
  assert.ok(restore, 'perl-child-locale.sh defines HQ_PERL_RESTORE_LOCALE');
  // The watchdog sits in a double-quoted shell string, so its Perl `$` are written `\$`.
  assert.ok(WATCHDOG.replaceAll('\\$', '$').includes(restore + 'alarm 20; exec @ARGV'),
    'WATCHDOG restores the caller LC_ALL with the library text before exec');
});

// The locale case links these tools into a PATH with no timeout and runs
// /bin/bash. On a machine that lacks one of them it skips instead of failing.
const LOCALE_TOOLS = ['/usr/bin/perl', '/usr/bin/env', '/bin/sh'];
const missingLocaleTools = [...LOCALE_TOOLS, '/bin/bash'].filter((tool) => !existsSync(tool));

test('the watchdog Perl branch hands the child the caller LC_ALL', {
  skip: missingLocaleTools.length ? 'missing ' + missingLocaleTools.join(', ') : false,
}, () => {
  // PATH holds perl, env and sh but no timeout, so the Perl branch runs.
  const dir = mkdtempSync(join(tmpdir(), 'hq-watchdog-locale-'));
  try {
    for (const tool of LOCALE_TOOLS) symlinkSync(tool, join(dir, tool.split('/').at(-1)));
    const definition = WATCHDOG.replace(/; $/, '');
    for (const [label, extra, want] of [
      ['unset', {}, null],
      ['empty', { LC_ALL: '' }, ''],
      ['set', { LC_ALL: 'en_US.UTF-8' }, 'en_US.UTF-8'],
      ['C.utf8', { LC_ALL: 'C.utf8' }, 'C.utf8'],
    ]) {
      const result = spawnSync('/bin/bash', ['-c', definition + '\nrun_hq_pretool env'], {
        env: { PATH: dir, ...extra }, encoding: 'utf8', timeout: 10_000,
      });
      assert.equal(result.status, 0, label + ': ' + result.stderr);
      const lines = result.stdout.split('\n');
      const seen = lines.find((line) => line.startsWith('LC_ALL='));
      assert.equal(seen === undefined ? null : seen.slice('LC_ALL='.length), want, label + ' LC_ALL reaches the child');
      assert.ok(!lines.some((line) => line.startsWith('HQ_PERL_LC_ALL')), label + ': carrier variables do not reach the child');
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('cached launchers define the same PreToolUse watchdog as the registrations', () => {
  const definition = WATCHDOG.replace(/; $/, '');
  for (const [file, call] of [
    ['../../../.claude/hooks/master-hook.sh', 'run_hq_pretool "$h" run --host claude "$EVENT"'],
    ['../lib/legacy-hook-forwarder.sh', 'run_hq_pretool "$engine" run --host "$host" "$event"'],
    ['../../../.grok/hooks/hq-grok-user-bridge.sh', 'run_hq_pretool "$ENGINE" run --host grok "$EVENT"'],
  ]) {
    const lines = readFileSync(new URL(file, import.meta.url), 'utf8').split('\n').map((line) => line.trim());
    assert.equal(lines.filter((line) => line.startsWith('run_hq_pretool() {')).length, 1, file + ' defines one watchdog');
    assert.ok(lines.includes(definition), file + ' watchdog matches the registrations byte for byte');
    assert.ok(lines.some((line) => line.includes(call)), file + ' runs PreToolUse under the watchdog');
  }
});

function assertStatusMapping(command, fallback) {
  assert.doesNotMatch(command.replace(WATCHDOG, ''), /\bexec\b/);
  assert.ok(command.includes('case $s in 0|2) exit "$s";; esac'));
  assert.ok(command.endsWith('>&2; exit ' + fallback + "'"));
}

test('Claude PreToolUse preserves guard denials and refuses engine failures', () => {
  const { command, onFailure } = registrationFor(claude, 'claude', 'PreToolUse');
  assert.equal(onFailure, 'block');
  assert.ok(command.includes('a guard hook that cannot answer fails closed'));
  assert.ok(command.includes('>&2; exit 2; };'));
  assertWatchdog(command, 'claude');
  assertStatusMapping(command, 2);
});

// hq-cli's shipped portable wrapper for a non-guard event (hq-hook
// stop/precompact/guard.rs portable_claude_body, host-registration.ts
// shippedPortableClaudeCommand, pinned in hq-hook
// tests/fixtures/portable-claude-commands.json). Under the Codex and Grok hosts
// the engine counts a .claude/settings.json entry as HQ's own only when it
// matches these bytes exactly; any other text is reported as an uncovered hook
// and the native PostToolUse members, credential redaction included, are skipped.
function shippedPortableClaudeCommand(event) {
  const root = '$CLAUDE_PROJECT_DIR';
  return "env BASH_ENV=/dev/null sh -c '"
    + 'h="$HOME/.hq/bin/hq-hook/stable/hq-hook.app/Contents/MacOS/hq-hook"; [ -x "$h" ] || '
    + 'h="$HOME/.hq/bin/hq-hook/stable/hq-hook"; [ -x "$h" ] || { echo "hq-hook not found under '
    + '$HOME/.hq/bin/hq-hook/stable (' + event + ' not checked, exit 1) - run: hq reindex --repo-root \\"' + root + '\\"" >&2; exit 1; }; '
    + 'exec "$h" run --host claude ' + event + ' --hq-root "' + root + '"' + "'";
}

test('Claude lifecycle and routing events use hq-cli shipped portable command byte for byte', () => {
  // The hq-cli fixture's PostToolUse entry, verbatim.
  assert.equal(shippedPortableClaudeCommand('PostToolUse'),
    'env BASH_ENV=/dev/null sh -c \'h="$HOME/.hq/bin/hq-hook/stable/hq-hook.app/Contents/MacOS/hq-hook"; [ -x "$h" ] || h="$HOME/.hq/bin/hq-hook/stable/hq-hook"; [ -x "$h" ] || { echo "hq-hook not found under $HOME/.hq/bin/hq-hook/stable (PostToolUse not checked, exit 1) - run: hq reindex --repo-root \\"$CLAUDE_PROJECT_DIR\\"" >&2; exit 1; }; exec "$h" run --host claude PostToolUse --hq-root "$CLAUDE_PROJECT_DIR"\'');
  for (const event of ['PostToolUse', 'PreCompact', 'Stop', 'SessionStart',
    'UserPromptSubmit', 'Notification', 'SubagentStart', 'SubagentStop', 'SessionEnd']) {
    const { command, onFailure, args } = registrationFor(claude, 'claude', event);
    assert.equal(onFailure, undefined, event + ' does not block on failure');
    assert.equal(args, undefined, event + ' has no args field');
    assert.equal(command, shippedPortableClaudeCommand(event), event + ' matches the shipped bytes');
  }
});

test('Grok checkout registers only the native PreToolUse fallback', () => {
  assert.deepEqual(Object.keys(grok.hooks), ['PreToolUse']);
  const { command, env, failClosed } = registrationFor(grok, 'grok', 'PreToolUse');
  assert.equal(failClosed, true);
  assert.ok(command.includes('--in-hq-tree'));
  assert.ok(command.includes('a guard hook that cannot answer fails closed'));
  assert.doesNotMatch(command, /hq-grok-hook-adapter\.sh/);
  assert.equal(env.BASH_ENV, '/dev/null');
  assertWatchdog(command, 'grok');
  assertStatusMapping(command, 2);
});
