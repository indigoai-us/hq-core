import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const SCHEMA_PATH = path.resolve(__dirname, '../../schemas/agent-session-request.schema.json');
const FIXTURES_DIR = path.resolve(__dirname, 'fixtures/agent-session/requests');

const schema = JSON.parse(fs.readFileSync(SCHEMA_PATH, 'utf8'));

test('agent-session-request schema declares optional task with strict pattern', () => {
  assert.equal(schema.additionalProperties, false);
  assert.equal(schema.required.includes('task'), false, 'task must remain optional');
  assert.ok(schema.properties.task, 'task property must be declared');
  assert.equal(schema.properties.task.type, 'string');
  assert.equal(schema.properties.task.pattern, '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

  const taskRe = new RegExp(schema.properties.task.pattern);
  for (const valid of ['US-023', 'US-007B', 'T-1', 't-abc123', 'task_01.2', 'a'.repeat(128)]) {
    assert.equal(taskRe.test(valid), true, `expected valid task: ${valid}`);
  }
  for (const invalid of ['', '../escape', 'has space', 'foo\nbar', '-leading-dash', '.leading-dot', 'a'.repeat(129)]) {
    assert.equal(taskRe.test(invalid), false, `expected invalid task: ${JSON.stringify(invalid)}`);
  }
});

test('all request fixtures conform to allowed keys and optional task rule', () => {
  const allowed = new Set(Object.keys(schema.properties));
  const files = fs.readdirSync(FIXTURES_DIR).filter((f) => f.endsWith('.json'));
  assert.ok(files.length > 0, 'expected at least one request fixture');
  for (const file of files) {
    const req = JSON.parse(fs.readFileSync(path.join(FIXTURES_DIR, file), 'utf8'));
    for (const key of Object.keys(req)) {
      assert.equal(allowed.has(key), true, `${file}: unexpected key ${key}`);
    }
    for (const key of schema.required) {
      assert.equal(key in req, true, `${file}: missing required key ${key}`);
    }
  }
});
