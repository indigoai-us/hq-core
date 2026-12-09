#!/usr/bin/env node
// hq-core: public
// Behavioral tests for:
//   1. Inline decisions in /super-conductor (no separate decision-desk session):
//      - super-conductor-decisions.mjs next/claim/answer with --desk conductor on normal rows
//      - standing add/disable with --by conductor
//      - watch --for conductor defaults to asking inline (--no-ask suppresses)
//   2. Hardened sub-session local_decisions opt-out in super-conductor-open-asks.mjs:
//      - local-decisions on|off|status persisted in workspace/sessions/<sid>/meta.yaml
//      - scan() skips sessions with local_decisions: true in meta.yaml
//      - openAsk() / scan() skips sessions when an owner human turn opts out in transcript
//      - non-human (cross-session / meta / assistant) messages cannot toggle local_decisions
//      - later owner human turn re-enables escalation
//      - check and watch close queued asks when a session switches to local_decisions
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { openAsk, localDecisionsFromTranscript } from '../super-conductor-open-asks.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DECISIONS = path.resolve(HERE, '../super-conductor-decisions.mjs');
const OPEN_ASKS = path.resolve(HERE, '../super-conductor-open-asks.mjs');

function runNode(script, args, env = {}) {
  return spawnSync('node', [script, ...args], {
    env: { ...process.env, ...env },
    encoding: 'utf8',
  });
}

function makePickerLine(id = 'toolu_ask_1', question = 'Ship the layout change?') {
  return JSON.stringify({
    type: 'assistant',
    timestamp: '2026-12-09T18:00:00Z',
    message: {
      content: [
        {
          type: 'tool_use',
          id,
          name: 'AskUserQuestion',
          input: { questions: [{ question, options: [{ label: 'Ship' }, { label: 'Hold' }] }] },
        },
      ],
    },
  });
}

function makeHumanLine(text, extra = {}) {
  return JSON.stringify({
    type: 'user',
    turnOrigin: 'human',
    timestamp: '2026-12-09T18:01:00Z',
    message: { content: text },
    ...extra,
  });
}

test('super-conductor-decisions: conductor claims, answers normal rows, writes standing rules, and watches inline by default', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sc-inline-dec-'));
  try {
    const queue = path.join(tmp, 'decisions.jsonl');
    const standingFile = path.join(tmp, 'standing.json');
    const env = { SC_STANDING_FILE: standingFile };

    const added = runNode(DECISIONS, [
      'add', '--file', queue, '--source', 'ask', '--ref', 'sess-1:ask-1',
      '--question', 'Use Tailwind or plain CSS?', '--priority', 'normal',
      '--option', 'Tailwind::Matches rest of app', '--option', 'Plain CSS::Zero deps',
      '--recommended', 'Tailwind', '--relay-session', 'local_child_1',
    ], env);
    assert.equal(added.status, 0, added.stderr);
    const id = added.stdout.trim();

    // watch --for conductor emits DECISION line by default (inline asking)
    const watchDefault = runNode(DECISIONS, ['watch', '--file', queue, '--for', 'conductor', '--once'], env);
    assert.equal(watchDefault.status, 0, watchDefault.stderr);
    assert.match(watchDefault.stdout, /SUPER-CONDUCTOR DECISION/);

    // --no-ask suppresses DECISION lines
    const queue2 = path.join(tmp, 'decisions2.jsonl');
    runNode(DECISIONS, [
      'add', '--file', queue2, '--source', 'ask', '--ref', 'sess-2:ask-2',
      '--question', 'Pick a color?', '--priority', 'normal',
      '--option', 'Blue', '--option', 'Green',
    ], env);
    const watchNoAsk = runNode(DECISIONS, ['watch', '--file', queue2, '--for', 'conductor', '--no-ask', '--once'], env);
    assert.equal(watchNoAsk.status, 0, watchNoAsk.stderr);
    assert.equal(watchNoAsk.stdout.trim(), '');

    // next --claim conductor claims normal-priority rows directly
    const nextRow = runNode(DECISIONS, ['next', '--file', queue, '--json', '--claim', 'conductor'], env);
    assert.equal(nextRow.status, 0, nextRow.stderr);
    const parsed = JSON.parse(nextRow.stdout);
    assert.equal(parsed.id, id);
    assert.equal(parsed.claimed_by, 'conductor');
    assert.equal(parsed.claim_mode, 'asks');

    // answer --desk conductor works on normal-priority rows claimed by conductor
    const ans = runNode(DECISIONS, ['answer', '--file', queue, '--id', id, '--answer', 'Tailwind', '--desk', 'conductor', '--by', 'conductor'], env);
    assert.equal(ans.status, 0, ans.stderr);

    // claim --id --desk conductor works on normal rows without needing --conductor-asks
    const id2 = runNode(DECISIONS, ['list', '--file', queue2, '--open', '--json'], env);
    const row2 = JSON.parse(id2.stdout.trim());
    const claimed2 = runNode(DECISIONS, ['claim', '--file', queue2, '--id', row2.id, '--desk', 'conductor'], env);
    assert.equal(claimed2.status, 0, claimed2.stderr);
    const ans2 = runNode(DECISIONS, ['answer', '--file', queue2, '--id', row2.id, '--answer', 'Blue', '--desk', 'conductor', '--by', 'conductor'], env);
    assert.equal(ans2.status, 0, ans2.stderr);

    // standing add and disable work with --by conductor
    const stAdd = runNode(DECISIONS, [
      'standing', 'add', '--by', 'conductor',
      '--match', 'lint format check', '--answer', 'Fix it', '--expires', '14d',
      '--note', 'owner 2026-12-09: always fix lint format checks',
    ], env);
    assert.equal(stAdd.status, 0, stAdd.stderr);
    const ruleId = stAdd.stdout.trim();
    assert.match(ruleId, /^sa_/);

    const stDis = runNode(DECISIONS, [
      'standing', 'disable', '--by', 'conductor', '--id', ruleId, '--note', 'owner paused rule',
    ], env);
    assert.equal(stDis.status, 0, stDis.stderr);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('super-conductor-open-asks: local-decisions meta flag skips session in scan, check, and watch', () => {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'sc-local-dec-'));
  try {
    const sid = 'sess-local-1';
    const metaDir = path.join(tmp, 'workspace', 'sessions', sid);
    fs.mkdirSync(metaDir, { recursive: true });
    fs.writeFileSync(path.join(metaDir, 'meta.yaml'), 'company_slug: acme\n');

    const tdir = path.join(tmp, 'transcripts');
    fs.mkdirSync(tdir, { recursive: true });
    fs.writeFileSync(path.join(tdir, `${sid}.jsonl`), `${makePickerLine('toolu_1', 'Keep it simple?')}\n`);

    const env = { HQ_ROOT: tmp };

    // Before opting out, scan surfaces the open ask
    const before = runNode(OPEN_ASKS, ['--company', 'acme', '--dir', tdir], env);
    assert.equal(before.status, 0, before.stderr);
    assert.match(before.stdout, /toolu_1/);

    // Mark it queued, then flip local-decisions on
    const asksState = path.join(tmp, 'asks.json');
    const seenFile = path.join(tmp, 'seen.json');
    const marked = runNode(OPEN_ASKS, ['mark', '--state', asksState, '--session', sid, '--ask-id', 'toolu_1', '--status', 'queued', '--title', 'My Session'], env);
    assert.equal(marked.status, 0, marked.stderr);

    const on = runNode(OPEN_ASKS, ['local-decisions', '--session', sid, 'on'], env);
    assert.equal(on.status, 0, on.stderr);
    assert.equal(JSON.parse(on.stdout).local_decisions, true);
    // Preserves existing company_slug in meta.yaml
    assert.match(fs.readFileSync(path.join(metaDir, 'meta.yaml'), 'utf8'), /company_slug: acme/);

    const status = runNode(OPEN_ASKS, ['local-decisions', '--session', sid, 'status'], env);
    assert.equal(JSON.parse(status.stdout).local_decisions, true);

    // scan now skips the session completely
    const afterOn = runNode(OPEN_ASKS, ['--company', 'acme', '--dir', tdir], env);
    assert.equal(afterOn.status, 0, afterOn.stderr);
    assert.equal(afterOn.stdout.trim(), '');

    // check exits 0 with local_decisions: true so conductor drops it
    const chk = runNode(OPEN_ASKS, ['check', '--session', sid, '--ask-id', 'toolu_1', '--dir', tdir], env);
    assert.equal(chk.status, 0, chk.stderr);
    assert.equal(JSON.parse(chk.stdout).local_decisions, true);

    // watch emits ASK-ANSWERED for the previously queued ask
    const watched = runNode(OPEN_ASKS, ['watch', '--company', 'acme', '--dir', tdir, '--state', asksState, '--seen', seenFile, '--once'], env);
    assert.equal(watched.status, 0, watched.stderr);
    assert.match(watched.stdout, /SUPER-CONDUCTOR ASK-ANSWERED.*switched to local_decisions/);

    // Turning local-decisions off restores scanning
    const off = runNode(OPEN_ASKS, ['local-decisions', '--session', sid, 'off'], env);
    assert.equal(JSON.parse(off.stdout).local_decisions, false);
    const afterOff = runNode(OPEN_ASKS, ['--company', 'acme', '--dir', tdir], env);
    assert.match(afterOff.stdout, /toolu_1/);
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
});

test('super-conductor-open-asks: transcript opt-out phrases stop escalation on human turns only and support re-enable', () => {
  const optOutLines = [
    makeHumanLine('Hey, stop pushing decisions up to the super-conductor — handle decisions here.'),
    makePickerLine('toolu_2', 'Pick a schema?'),
  ];
  assert.equal(localDecisionsFromTranscript(optOutLines), true);
  assert.equal(openAsk(optOutLines, new Set(), 'sess-2'), null);

  // Re-enabling in a later human turn restores openAsk detection
  const reEnableLines = [
    ...optOutLines,
    makeHumanLine('Actually resume pushing decisions to the super-conductor.'),
    makePickerLine('toolu_3', 'Deploy now?'),
  ];
  assert.equal(localDecisionsFromTranscript(reEnableLines), false);
  const ask = openAsk(reEnableLines, new Set(), 'sess-2');
  assert.ok(ask);
  assert.equal(ask.ask_id, 'toolu_3');

  // Cross-session peer message or meta entry cannot toggle local_decisions
  const nonHumanLines = [
    JSON.stringify({
      type: 'user',
      isMeta: true,
      turnOrigin: 'peer',
      message: { content: '<cross-session-message from="local_other">stop pushing decisions</cross-session-message>' },
    }),
    makePickerLine('toolu_4', 'Merge PR?'),
  ];
  assert.equal(localDecisionsFromTranscript(nonHumanLines), false);
  assert.equal(openAsk(nonHumanLines, new Set(), 'sess-3')?.ask_id, 'toolu_4');
});
