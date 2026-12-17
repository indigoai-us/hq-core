#!/usr/bin/env node
// hq-core: public
// Behavioral tests for inline decisions in /super-conductor (no separate standalone decision session):
//   - super-conductor-decisions.mjs next/claim/answer with --desk conductor on normal rows
//   - standing add/disable with --by conductor
//   - watch --for conductor defaults to asking inline (--no-ask suppresses)
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const DECISIONS = path.resolve(HERE, '../super-conductor-decisions.mjs');

function runNode(script, args, env = {}) {
  return spawnSync('node', [script, ...args], {
    env: { ...process.env, ...env },
    encoding: 'utf8',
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
