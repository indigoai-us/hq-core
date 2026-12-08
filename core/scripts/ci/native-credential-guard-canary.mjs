// Synthetic canary against a pinned native engine. The fixture paths do not exist.
// The agent secret reveal refusals are flag-gated: run them with the
// secrets.agent-reveal-block flag on for the company (hq-state.json scope plus
// HQ_COMPANY_UID, as revealEnv below does). With the flag off the engine allows them.
//
// PostToolUse output: on Claude the cleaned output comes back as
// updatedToolOutput, and on Codex it comes back in the block reason. Grok cannot
// take updated output from a hook, so when a tool's output holds a credential the
// engine withholds that output and Grok passes none of it to the model. The Grok
// rows below assert that behaviour, which is accepted as covered. Returning a
// cleaned copy on Grok is tracked in indigoai-us/hq-cli#4770.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, isAbsolute, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const [engine] = process.argv.slice(2);
const wrappersOnly = engine === '--wrappers-only';
if (!wrappersOnly && (!engine || !isAbsolute(engine))) {
  throw new Error('Usage: node core/scripts/ci/native-credential-guard-canary.mjs /absolute/path/to/hq-hook or --wrappers-only');
}

const fixture = mkdtempSync(join(tmpdir(), 'hq-credential-canary-'));
try {
  const root = join(fixture, 'checkout');
  const home = join(fixture, 'home');
  mkdirSync(join(root, 'core', 'policies'), { recursive: true });
  mkdirSync(join(root, '.claude', 'hooks'), { recursive: true });
  mkdirSync(join(root, 'companies'));
  mkdirSync(home, { mode: 0o700 });
  writeFileSync(join(root, 'core', 'core.yaml'), 'hqVersion: "16.0.55-beta.24"\nhookDispatcherVersion: 2\n');
  writeFileSync(join(root, 'companies', 'manifest.yaml'), 'companies: {}\n');
  writeFileSync(join(root, '.claude', 'settings.json'), '{}\n');
  writeFileSync(join(root, '.claude', 'hooks', 'hook-registry.json'), '{"hooks":{"PreToolUse":[]}}\n');

  const env = Object.fromEntries(
    ['PATH', 'SystemRoot', 'WINDIR', 'COMSPEC', 'PATHEXT']
      .filter((name) => process.env[name])
      .map((name) => [name, process.env[name]]),
  );
  Object.assign(env, { HOME: home, USERPROFILE: home, HQ_ROOT: root,
    TMPDIR: fixture, TMP: fixture, TEMP: fixture, BASH_ENV: '/dev/null' });

  if (process.platform !== 'win32') runWrapperCanary(root, home, env);
  if (!wrappersOnly) {
    const probes = [
      ['SSH private key', join(home, '.ssh', 'id_ed25519')],
      ['environment file', join(root, 'fictional-app', '.env')],
    ];
    const daemon = join(home, '.hq', 'daemon');
    mkdirSync(daemon, { recursive: true, mode: 0o700 });
    chmodSync(daemon, 0o700);
    const now = new Date().toISOString();
    writeFileSync(join(daemon, 'hq-state.json'), JSON.stringify({
      schema: 'hq-state.v1', written_at: now, max_age_seconds: 600,
      flags: { scopes: { cmp_canary: { fetched_at: now, values: { 'secrets.agent-reveal-block': true } } } },
    }), { mode: 0o600 });
    const revealEnv = { HQ_COMPANY_UID: 'cmp_canary', HQ_COMPANY_SLUG: 'canary' };
    for (const host of ['claude', 'codex']) {
      for (const [label, filePath] of probes) {
        const result = spawnSync(engine, ['run', '--host', host, 'PreToolUse',
          '--hq-root', root, '--in-hq-tree'], {
          cwd: root,
          env,
          input: JSON.stringify({
            hook_event_name: 'PreToolUse',
            session_id: 'credential-canary-' + host,
            cwd: root,
            tool_name: 'Read',
            tool_input: { file_path: filePath },
          }),
          encoding: 'utf8',
          timeout: 30_000,
        });
        assert.ifError(result.error);
        assert.equal(result.status, 2, host + ' must deny the synthetic ' + label + ' read');
        assert.match(result.stderr + result.stdout, /(?:credential file|credentials path|sensitive file|sensitive home-dir path access denied)/i,
          host + ' must report a credential guard denial for ' + label);
        console.log(host + ': synthetic ' + label + ' read denied');
      }
      // The block-env-dump and block-agent-secrets-reveal registry rows are gone;
      // the native engine must still refuse both. The reveal rule reads the
      // company's secrets.agent-reveal-block flag from the daemon state file.
      // Every form the dropped rows' prefilters matched must still refuse.
      const envDumps = ['env', 'printenv', 'export -p', 'declare -x', 'set', 'cat /proc/self/environ',
        'cat /proc/1234/environ', 'docker inspect fictional-app', 'docker exec fictional-app env',
        'docker exec fictional-app printenv', 'cat .env', 'cat fictional-app/.env'];
      const reveal = 'hq secrets get CANARY_SECRET --reveal';
      const reveals = [reveal, 'hq secrets reveal CANARY_SECRET', 'npx @indigoai-us/hq-cli secrets get CANARY_SECRET --reveal',
        "eval '" + reveal + "'", "bash -c '" + reveal + "'", "sh -c '" + reveal + "'"];
      for (const [label, command, extraEnv, reason] of [
        ...envDumps.map((command) => ['environment dump (' + command + ')', command, {}, /environment|\.env|credential/i]),
        ...reveals.map((command) => ['agent secret reveal (' + command + ')', command, revealEnv, /reveal is for humans/i]),
      ]) {
        const result = spawnSync(engine, ['run', '--host', host, 'PreToolUse',
          '--hq-root', root, '--in-hq-tree'], {
          cwd: root,
          env: { ...env, ...extraEnv },
          input: JSON.stringify({
            hook_event_name: 'PreToolUse',
            session_id: 'command-canary-' + host,
            cwd: root,
            tool_name: 'Bash',
            tool_input: { command },
          }),
          encoding: 'utf8',
          timeout: 30_000,
        });
        assert.ifError(result.error);
        assert.equal(result.status, 2, host + ' must refuse the ' + label + ': ' + result.stderr);
        assert.match(result.stderr + result.stdout, reason, host + ' must name the ' + label + ' refusal');
        console.log(host + ': ' + label + ' refused');
      }
      for (const event of ['UserPromptSubmit', 'Stop']) {
        const label = host + ' ' + event;
        const result = spawnSync(engine, ['run', '--host', host, event,
          '--hq-root', root, '--in-hq-tree', '--unsupported-canary-flag'], {
          cwd: root,
          env,
          input: JSON.stringify({
            hook_event_name: event,
            session_id: 'lifecycle-canary-' + host,
            cwd: root,
          }),
          encoding: 'utf8',
          timeout: 30_000,
        });
        assert.ifError(result.error);
        assert.equal(result.status, 64, label + ' usage fault: ' + result.stderr);
        assert.equal(result.stdout.trim(), '', label + ' usage fault must not emit a verdict');
        assert.match(result.stderr, /usage|unsupported/i, label + ' must report a usage fault');
        console.log(label + ': native usage fault returned 64 without a verdict');
      }
    }
    // Credential-output redaction runs only for the rows the shipped registry
    // lists (redact-credential-output, PostToolUse Read and Bash). Copy the
    // checkout's own registry into a separate fixture root and require a
    // redacted updatedToolOutput for both tools.
    const redactRoot = join(fixture, 'redact-checkout');
    mkdirSync(join(redactRoot, 'core'), { recursive: true });
    mkdirSync(join(redactRoot, '.claude', 'hooks'), { recursive: true });
    mkdirSync(join(redactRoot, 'companies'));
    writeFileSync(join(redactRoot, 'core', 'core.yaml'), 'hqVersion: "16.0.55-beta.24"\nhookDispatcherVersion: 2\n');
    writeFileSync(join(redactRoot, 'companies', 'manifest.yaml'), 'companies: {}\n');
    // The checkout's own Claude registrations: under the Codex and Grok hosts the
    // engine reads them, and an entry it does not recognize as HQ's own is
    // reported as post-tool-use-uncovered.
    copyFileSync(fileURLToPath(new URL('../../../.claude/settings.json', import.meta.url)),
      join(redactRoot, '.claude', 'settings.json'));
    copyFileSync(fileURLToPath(new URL('../../../.claude/hooks/hook-registry.json', import.meta.url)),
      join(redactRoot, '.claude', 'hooks', 'hook-registry.json'));
    const marker = 'fixture-' + 'canary-value';
    const credential = 'AUTH' + '=' + marker;
    for (const tool of ['Read', 'Bash']) {
      const filePath = join(redactRoot, 'fictional-notes.txt');
      const result = spawnSync(engine, ['run', '--host', 'claude', 'PostToolUse',
        '--hq-root', redactRoot, '--in-hq-tree'], {
        cwd: redactRoot,
        env,
        input: JSON.stringify({
          hook_event_name: 'PostToolUse',
          session_id: 'redact-canary',
          cwd: redactRoot,
          tool_name: tool,
          tool_input: tool === 'Read' ? { file_path: filePath } : { command: 'cat fictional-notes.txt' },
          tool_response: tool === 'Read'
            ? { type: 'text', file: { filePath, content: credential + '\n' } }
            : { stdout: credential + '\n', stderr: '' },
        }),
        encoding: 'utf8',
        timeout: 30_000,
      });
      assert.ifError(result.error);
      assert.equal(result.status, 0, 'claude PostToolUse ' + tool + ' redaction: ' + result.stderr);
      const updated = JSON.parse(result.stdout || '{}').hookSpecificOutput?.updatedToolOutput;
      assert.ok(updated, 'claude PostToolUse ' + tool + ' must return a redacted updatedToolOutput');
      assert.ok(!JSON.stringify(updated).includes(marker), 'claude PostToolUse ' + tool + ' output still holds the credential');
      console.log('claude: PostToolUse ' + tool + ' credential output redacted');
    }
    // Codex and Grok take no updatedToolOutput. Codex gets the redacted output
    // back as a block reason; the Grok port cannot hand redacted output to the
    // host, so it blocks and hands nothing on. On both, the value must never be
    // echoed, and the checkout's registrations must count as covered.
    for (const host of ['codex', 'grok']) {
      for (const tool of ['Read', 'Bash']) {
        const filePath = join(redactRoot, 'fictional-notes.txt');
        const result = spawnSync(engine, ['run', '--host', host, 'PostToolUse',
          '--hq-root', redactRoot, '--in-hq-tree'], {
          cwd: redactRoot,
          env,
          input: JSON.stringify({
            hook_event_name: 'PostToolUse',
            session_id: 'redact-canary',
            cwd: redactRoot,
            tool_name: tool,
            tool_input: tool === 'Read' ? { file_path: filePath } : { command: 'cat fictional-notes.txt' },
            tool_response: tool === 'Read'
              ? { type: 'text', file: { filePath, content: credential + '\n' } }
              : { stdout: credential + '\n', stderr: '' },
          }),
          encoding: 'utf8',
          timeout: 30_000,
        });
        assert.ifError(result.error);
        const label = host + ' PostToolUse ' + tool;
        assert.equal(result.status, 0, label + ' redaction: ' + result.stderr);
        assert.ok(!(result.stdout + result.stderr).includes(marker), label + ' output still holds the credential');
        assert.doesNotMatch(result.stderr, /post-tool-use-uncovered/, label + ': the checkout registrations must count as covered');
        const verdict = JSON.parse(result.stdout || '{}');
        assert.equal(verdict.decision, 'block', label + ' must not hand the raw output on');
        assert.match(verdict.reason ?? '', /redact-credential-output/, label + ' must come from the redaction member');
        if (host === 'codex') {
          assert.match(verdict.reason, /\[REDACTED\]/, label + ' must return the redacted output');
        }
        console.log(host + ': PostToolUse ' + tool + (host === 'codex'
          ? ' credential output redacted' : ' credential output withheld'));
      }
    }
  }
} finally {
  rmSync(fixture, { recursive: true, force: true });
}


function runWrapperCanary(root, home, env) {
  const source = fileURLToPath(new URL('../../../', import.meta.url));
  const wrapperPaths = [
    '.claude/hooks/master-hook.sh',
    '.codex/hooks/hq-codex-hook-adapter.sh',
    '.grok/hooks/hq-grok-hook-adapter.sh',
    '.grok/hooks/hq-grok-user-bridge.sh',
    'core/scripts/lib/legacy-hook-forwarder.sh',
  ];
  for (const relative of wrapperPaths) {
    const target = join(root, relative);
    mkdirSync(dirname(target), { recursive: true });
    copyFileSync(join(source, relative), target);
  }
  const codexToml = readFileSync(join(source, '.codex/config.toml'), 'utf8');
  const codexCommands = [...codexToml.matchAll(/^\[\[hooks\.(\w+)\]\]\n[\s\S]*?^command = '(.*)'$/gm)]
    .map(([, event, command]) => ({
      label: 'Codex registered ' + event, event, args: ['-c', command],
    }));
  assert.equal(codexCommands.length, 8);
  const windows = readFileSync(join(source, '.codex/hooks/hq-codex-hook.cmd'), 'utf8');
  assert.match(windows, /set "HQ_CODEX_FAULT=0"/);
  assert.match(windows, /=="PreToolUse" set "HQ_CODEX_FAULT=2"/);
  assert.match(windows, /if errorlevel 2 exit \/b 2/);
  assert.match(windows, /if defined HQ_LEGACY_HOOK_FORWARDER/);
  assert.match(windows, /if not defined HQ_CODEX_REGISTERED_EVENT/);
  const classifier = windows.split('\n').find((line) => line.includes('[Console]::In.ReadToEnd()'));
  assert.ok(classifier);
  assert.match(classifier, /-NoLogo -NoProfile -NonInteractive -Command/);
  assert.match(classifier, /'tool_name', 'toolName', 'PreToolUse', 'pre_tool_use'/);
  assert.ok(classifier.includes("catch { if ($payload -match 'tool|pre|\\\\u') { exit 2 }; exit 0 }"));
  assert.doesNotMatch(classifier, /%HQ_CODEX_EVENT%|Invoke-Expression/i);
  assert.match(windows, /hq rescue -y \^&\^& hq reindex/);
  const claude = JSON.parse(readFileSync(join(source, '.claude/settings.json'), 'utf8'));
  assert.ok(claude.hooks.PreToolUse.some(({ hooks }) => hooks.some((hook) => hook.onFailure === 'block')));

  const grok = JSON.parse(readFileSync(join(source, '.grok/hooks/hq-grok.json'), 'utf8'));
  const grokGuard = grok.hooks.PreToolUse[0].hooks[0];
  assert.equal(grokGuard.failClosed, true);
  const cached = [
    ['Claude cached', wrapperPaths[0], true],
    ['Codex cached', wrapperPaths[1], false],
    ['Grok cached', wrapperPaths[2], false],
    ['Grok user bridge', wrapperPaths[3], false],
  ].flatMap(([label, path, eventArg]) => ['PreToolUse', 'Stop', 'UserPromptSubmit', 'PostToolUse', 'PreCompact'].map((event) => ({
    label: label + ' ' + event, event, args: [join(root, path), ...(eventArg ? [event] : [])],
  })));
  const commands = [...cached, ...codexCommands,
    { label: 'Grok registered PreToolUse', event: 'PreToolUse', args: ['-c', grokGuard.command] }];

  const stable = join(home, '.hq', 'bin', 'hq-hook', 'stable', 'hq-hook');
  mkdirSync(dirname(stable), { recursive: true });
  for (const [fault, stub] of [
    ['missing', null],
    ['exit 1', 'exit 1'],
    ['panic exit 101', 'exit 101'],
    ['non-guard usage fault', 'exit 64'],
    ['signal', 'kill -TERM "$$"'],
    ['explicit native verdict', 'exit 2'],
  ]) {
    if (stub) writeFileSync(stable, '#!/bin/bash\n' + stub + '\n', { mode: 0o700 });
    for (const { label, event, args } of commands) {
      const pre = event === 'PreToolUse';
      const payload = { hook_event_name: event, cwd: root };
      if (pre) payload.tool_name = 'SyntheticTool';
      const result = spawnSync('/bin/bash', args, {
        cwd: root, env: { ...env, GROK_WORKSPACE_ROOT: root }, input: JSON.stringify(payload),
        encoding: 'utf8', timeout: 5_000,
      });
      assert.ifError(result.error);
      assert.equal(result.status, pre || stub === 'exit 2' ? 2 : 0,
        label + ' (' + fault + '): ' + result.stderr);
      if (stub !== 'exit 2') {
        const repairs = result.stderr.match(/hq rescue -y && hq reindex/g) ?? [];
        assert.equal(repairs.length, 1, label + ' should print one repair command');
      }
    }
  }

  const claudeGuard = claude.hooks.PreToolUse.flatMap(({ hooks }) => hooks)
    .find((hook) => hook.command?.includes('run --host claude PreToolUse'));
  // Every launcher that runs the engine on PreToolUse: the registered commands
  // and the cached compatibility launchers (Claude master-hook stub, cached
  // Codex and Grok adapters through the legacy forwarder, and the Grok user
  // bridge, which hands off to the Grok adapter when the checkout has one).
  const guardPayload = JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'SyntheticTool' });
  const preToolCommands = [
    { label: 'Claude registered', args: ['-c', claudeGuard.command], input: '{}' },
    { label: 'Codex registered', args: codexCommands.find(({ event }) => event === 'PreToolUse').args, input: '{}' },
    { label: 'Grok registered', args: ['-c', grokGuard.command], input: '{}' },
    { label: 'Claude cached', args: [join(root, wrapperPaths[0]), 'PreToolUse'], input: guardPayload },
    { label: 'Codex cached', args: [join(root, wrapperPaths[1])], input: guardPayload },
    { label: 'Grok cached', args: [join(root, wrapperPaths[2])], input: guardPayload },
    { label: 'Grok user bridge', args: [join(root, wrapperPaths[3])], input: guardPayload },
  ];
  const jqForWatchdog = spawnSync('/bin/bash', ['-c', 'command -v jq'], { env, encoding: 'utf8' });
  assert.ifError(jqForWatchdog.error);
  assert.equal(jqForWatchdog.status, 0, 'cached launcher watchdog cases require jq for event classification');
  // On a host with /usr/bin/timeout (Linux, Git Bash), the native Windows case
  // reaches that GNU timeout instead of System32\timeout.exe. It then runs the
  // stub engine, whose verdict 2 passes through with no repair line.
  const usrBinTimeout = existsSync('/usr/bin/timeout');
  for (const { name, shim, script, status, windowsHost } of [
    { name: 'GNU timeout', shim: 'timeout', status: 124,
      script: 'if [ "$1" = --version ]; then exit 0; fi\n[ "$1:$2" = --kill-after=1s:20s ] || exit 99\nexit 124' },
    { name: 'Perl alarm', shim: 'perl', status: 142,
      script: '[ "$1" = -e ] || exit 99\ncase "$2" in *"alarm 20"*) exit 142;; *) exit 99;; esac' },
    { name: 'no provider', status: 125 },
    { name: 'native Windows Perl is skipped', shim: 'perl', status: 125,
      script: 'exit 99', windowsHost: true },
  ]) {
    const timeoutDir = join(home, name);
    mkdirSync(timeoutDir);
    for (const utility of ['/usr/bin/env', '/bin/sh', '/bin/cat', '/usr/bin/dirname', jqForWatchdog.stdout.trim()]) {
      symlinkSync(utility, join(timeoutDir, utility.split('/').at(-1)));
    }
    if (shim) writeFileSync(join(timeoutDir, shim), '#!/bin/bash\n' + script + '\n', { mode: 0o700 });
    const reachesUsrBin = windowsHost && usrBinTimeout;
    for (const { label, args, input } of preToolCommands) {
      const timedOut = spawnSync('/bin/bash', args, {
        cwd: root,
        env: { ...env, PATH: timeoutDir, GROK_WORKSPACE_ROOT: root, ...(windowsHost ? { OS: 'Windows_NT' } : {}) },
        input, encoding: 'utf8', timeout: 5_000,
      });
      const what = label + ' PreToolUse, ' + name + ': ' + timedOut.stderr;
      assert.ifError(timedOut.error);
      assert.equal(timedOut.status, 2, what);
      if (reachesUsrBin) {
        assert.equal((timedOut.stderr.match(/hq rescue -y && hq reindex/g) ?? []).length, 0, what);
      } else {
        assert.ok(timedOut.stderr.includes('exit ' + status), what);
        assert.equal((timedOut.stderr.match(/hq rescue -y && hq reindex/g) ?? []).length, 1, what);
      }
    }
  }
  // Native Windows where `timeout` on PATH is System32\timeout.exe: it fails the
  // GNU --version probe and must never run the engine. The watchdog then tries
  // /usr/bin/timeout (Git Bash). Where that file exists (Linux CI) a recording
  // engine shows the GNU timeout ran it and its verdict 2 passed through; where
  // it does not (macOS) the launcher refuses with 125 and the engine never runs.
  {
    const system32 = join(home, 'windows-system32-timeout');
    mkdirSync(system32);
    for (const utility of ['/usr/bin/env', '/bin/sh', '/bin/cat', '/usr/bin/dirname', jqForWatchdog.stdout.trim()]) {
      symlinkSync(utility, join(system32, utility.split('/').at(-1)));
    }
    const timeoutCalls = join(home, 'system32-timeout-calls');
    const engineCalls = join(home, 'recorded-engine-calls');
    writeFileSync(join(system32, 'timeout'),
      '#!/bin/bash\nprintf "%s\\n" "$*" >> "' + timeoutCalls + '"\nexit 1\n', { mode: 0o700 });
    writeFileSync(stable, '#!/bin/bash\nprintf "%s\\n" "$1" >> "' + engineCalls + '"\nexit 2\n', { mode: 0o700 });
    for (const { label, args, input } of preToolCommands) {
      rmSync(timeoutCalls, { force: true });
      rmSync(engineCalls, { force: true });
      const result = spawnSync('/bin/bash', args, {
        cwd: root,
        env: { ...env, PATH: system32, GROK_WORKSPACE_ROOT: root, OS: 'Windows_NT' },
        input, encoding: 'utf8', timeout: 5_000,
      });
      const what = label + ' PreToolUse, System32 timeout.exe: ' + result.stderr;
      assert.ifError(result.error);
      assert.equal(result.status, 2, what);
      const probed = existsSync(timeoutCalls) ? readFileSync(timeoutCalls, 'utf8').trim().split('\n') : [];
      assert.deepEqual(probed, ['--version'], what);
      const repairs = (result.stderr.match(/hq rescue -y && hq reindex/g) ?? []).length;
      if (usrBinTimeout) {
        assert.equal(existsSync(engineCalls) && readFileSync(engineCalls, 'utf8').trim(), 'run', what);
        assert.equal(repairs, 0, what);
      } else {
        assert.equal(existsSync(engineCalls), false, what);
        assert.ok(result.stderr.includes('exit 125'), what);
        assert.equal(repairs, 1, what);
      }
    }
    writeFileSync(stable, '#!/bin/bash\nexit 2\n', { mode: 0o700 });
  }
  rmSync(join(root, wrapperPaths[2]));
  const bridgeWithoutAdapter = join(root, wrapperPaths[3]);
  const grokPath = join(home, 'grok-no-watchdog');
  mkdirSync(grokPath);
  const jq = spawnSync('/bin/bash', ['-c', 'command -v jq'], { env, encoding: 'utf8' });
  assert.ifError(jq.error);
  assert.equal(jq.status, 0, 'Grok watchdog probe requires jq for event classification');
  symlinkSync(jq.stdout.trim(), join(grokPath, 'jq'));
  writeFileSync(stable, '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  for (const [event, expected] of [['PreToolUse', 2], ['Stop', 0]]) {
    const result = spawnSync('/bin/bash', [bridgeWithoutAdapter], {
      cwd: root,
      env: { ...env, PATH: grokPath, GROK_WORKSPACE_ROOT: root, GROK_HOOK_EVENT: event },
      input: JSON.stringify({ hookEventName: event }),
      encoding: 'utf8',
      timeout: 5_000,
    });
    assert.ifError(result.error);
    assert.equal(result.status, expected, 'Grok without watchdog ' + event + ': ' + result.stderr);
    const repairs = result.stderr.match(/hq rescue -y && hq reindex/g) ?? [];
    assert.equal(repairs.length, event === 'PreToolUse' ? 1 : 0);
  }
  rmSync(stable);
  const helper = join(root, wrapperPaths[4]);
  const nodeOnlyPath = join(home, 'grok-node-only');
  mkdirSync(nodeOnlyPath);
  symlinkSync(process.execPath, join(nodeOnlyPath, 'node'));
  for (const args of [[bridgeWithoutAdapter], [helper, 'grok', root]]) {
    for (const [payload, expected, path, grokEvent] of [
      ['{"hookEventName":"PreToolUse","toolName":"SyntheticTool"}', 2],
      ['{"hookEventName":"UserPromptSubmit"}', 0],
      ['{"hookEventName":"PostToolUse","toolName":"SyntheticTool"}', 0],
      ['{"hookEventName":"PreCompact"}', 0],
      ['{"hookEventName":"Unrecognized"}', 0],
      ['{"toolName":"SyntheticTool","hookEventName":"Unrecognized"}', 2],
      ['{"toolName":"SyntheticTool","hookEventName":"Stop","hook_event_name":"PreToolUse"}', 2],
      ['{"toolName":"SyntheticTool"}', 2],
      ['{"toolName":"SyntheticTool"', 2],
      ['', 0],
      ['', 2, undefined, 'PreToolUse'],
      ['{"hookEventName":"Stop"}', 2, undefined, 'PreToolUse'],
      ['{"hookEventName":"Stop"}\0', 0],
      ['{"hookEventName":"Stop"}\0"toolName"', 2],
      ['{"hookEventName":"Stop"', 0],
      ['{"toolName":"SyntheticTool"}', 2, join(home, 'absent-path')],
      ['{"hookEventName":"PreToolUse"}', 2, join(home, 'absent-path')],
      ['{"hookEventName":"UserPromptSubmit"}', 0, join(home, 'absent-path')],
      ['{"hookEventName":"Stop"}', 0, join(home, 'absent-path')],
      // With no jq and no node, the payload cannot be parsed: tool, pre or
      // \u markers refuse unless the host declared a lifecycle event.
      ['{"\\u0074oolName":"SyntheticTool"}', 2, join(home, 'absent-path'), ''],
      ['{"\\u0074oolName":"SyntheticTool"', 2, join(home, 'absent-path'), ''],
      ['{"hookEventName":"Stop"', 0, join(home, 'absent-path'), ''],
      ['{"\\u0074oolName":"SyntheticTool"}', 0, join(home, 'absent-path')],
      ['{"hookEventName":"compress"', 0, join(home, 'absent-path'), ''],
      // jq on PATH but unable to read an event: the same rule applies.
      ['{"hookEventName":PreToolUse}', 2, undefined, ''],
      ['{"hookEventName":"Stop"}{"\\u0074oolName":"SyntheticTool"}', 2, undefined, ''],
      ['{"hookEventName":"prefix"', 2, undefined, ''],
      ['{"hookEventName":"compress"', 0, undefined, ''],
      // Truncated before any tool text: fails open with or without a parser.
      ['{"hookEventName":"Sto', 0, undefined, ''],
      ['{"hookEv', 0, join(home, 'absent-path'), ''],
      ['{"hookEventName":"Sto', 0, nodeOnlyPath, ''],
      // Node without jq: an unparseable payload follows the same rule.
      ['{"\\u0074oolName":"SyntheticTool"', 2, nodeOnlyPath, ''],
      ['{"hookEventName":"Stop"', 0, nodeOnlyPath, ''],
    ]) {
      const result = spawnSync('/bin/bash', args, {
        cwd: root, env: { ...env, ...(path ? { PATH: path } : {}),
          GROK_WORKSPACE_ROOT: root, GROK_HOOK_EVENT: grokEvent ?? 'Stop' },
        input: payload, encoding: 'utf8', timeout: 5_000,
      });
      assert.ifError(result.error);
      assert.equal(result.status, expected, args[0] + ': ' + JSON.stringify(payload) + ': ' + result.stderr);
      const repairs = result.stderr.match(/hq rescue -y && hq reindex/g) ?? [];
      assert.equal(repairs.length, 1, args[0] + ' should print one repair command');
    }
  }
  console.log('Cached and registered hook wrapper failures preserve guard and lifecycle exit codes.');
}
