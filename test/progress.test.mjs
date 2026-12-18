import { test } from 'node:test';
import assert from 'node:assert/strict';
import { summarizeClaude, summarizeCodex, describeCommand, parseTail } from '../lib/progress.mjs';

const T = (s) => `2026-12-10T10:00:${String(s).padStart(2, '0')}Z`;
const NOW = Date.parse(T(30));
const user = (text, s) => ({ type: 'user', timestamp: T(s), message: { content: text } });
const tool = (id, name, input, s) => ({ type: 'assistant', timestamp: T(s), message: { content: [{ type: 'tool_use', id, name, input }] } });
const result = (id, s) => ({ type: 'user', timestamp: T(s), message: { content: [{ type: 'tool_result', tool_use_id: id }] } });
const say = (text, s) => ({ type: 'assistant', timestamp: T(s), message: { content: [{ type: 'text', text }] } });

test('commands become plain words, never code', () => {
  assert.equal(describeCommand('npm test'), 'Running tests');
  assert.equal(describeCommand('git commit -m x'), 'Committing changes');
  assert.equal(describeCommand('git status --short'), 'Reviewing changes');
  assert.equal(describeCommand('pnpm install'), 'Installing dependencies');
  assert.equal(describeCommand('xcodebuild -scheme App'), 'Building the project');
  assert.equal(describeCommand('rg foo src'), 'Looking through files');
  assert.equal(describeCommand('weird-binary --flag'), 'Running a command');
});

test('Claude: running tool with its own description and start time', () => {
  const s = summarizeClaude([
    user('Fix the login bug please.', 1),
    tool('a', 'Bash', { command: 'npm run build', description: 'Rebuilding API container' }, 5),
  ], NOW);
  assert.equal(s.state, 'working');
  assert.equal(s.now, 'Rebuilding API container');
  assert.equal(s.nowSince, T(5));
  assert.equal(s.task, 'Fix the login bug please.');
});

test('Claude: file tools show only the file name', () => {
  const s = summarizeClaude([user('go', 1), tool('a', 'Edit', { file_path: '/Users/x/project/src/main.swift' }, 2)], NOW);
  assert.equal(s.now, 'Editing main.swift');
});

test('Claude: checklist step follows advance, and resets on a new request', () => {
  const lines = [
    user('first request', 1),
    tool('p1', 'mcp__ccd_turn__update_plan', { items: [{ content: 'Read code', status: 'in_progress' }, { content: 'Write fix', status: 'pending' }] }, 2),
    result('p1', 3),
    tool('p2', 'mcp__ccd_turn__update_plan', { advance: true }, 4),
    result('p2', 5),
  ];
  assert.equal(summarizeClaude(lines, NOW).step, 'Step 2 of 2: Write fix');
  assert.equal(summarizeClaude([...lines, user('second request', 6)], NOW).step, null);
});

test('Claude: TodoWrite checklist is understood too', () => {
  const s = summarizeClaude([user('go', 1), tool('t', 'TodoWrite', { todos: [
    { content: 'A', status: 'completed' }, { content: 'B', status: 'in_progress' }, { content: 'C', status: 'pending' },
  ] }, 2), result('t', 3)], NOW);
  assert.equal(s.step, 'Step 2 of 3: B');
});

test('Claude: asking a question means waiting for you', () => {
  const s = summarizeClaude([user('go', 1), tool('q', 'AskUserQuestion', { questions: [] }, 2)], NOW);
  assert.equal(s.state, 'waiting');
  assert.equal(s.now, 'Waiting for your answer');
});

test('Claude: finished reply is done, with the first sentence as the note', () => {
  const s = summarizeClaude([user('go', 1), tool('a', 'Read', { file_path: '/a/b.txt' }, 2), result('a', 3), say('All tests pass. Details follow.', 4)], NOW);
  assert.equal(s.state, 'done');
  assert.equal(s.note, 'All tests pass.');
});

test('Claude: injected reminders and tool results are not mistaken for the request', () => {
  const s = summarizeClaude([
    user('Real request here.', 1),
    { type: 'user', timestamp: T(2), message: { content: '<system-reminder>noise</system-reminder>' } },
    { type: 'user', isMeta: true, timestamp: T(3), message: { content: 'meta' } },
  ], NOW);
  assert.equal(s.task, 'Real request here.');
});

test('Claude: markdown and code are stripped from notes', () => {
  const s = summarizeClaude([user('go', 1), say('**Fixed** the `parser` bug. ```js\nx()\n```', 2)], NOW);
  assert.equal(s.note, 'Fixed the parser bug.');
});

test('Codex: running command, progress note and finish', () => {
  const started = { type: 'event_msg', timestamp: T(1), payload: { type: 'task_started', started_at: String(Date.parse(T(1)) / 1000) } };
  const note = { type: 'response_item', timestamp: T(2), payload: { type: 'message', role: 'assistant', phase: 'commentary', content: [{ text: 'Checking the schema first. Then the API.' }] } };
  const call = { type: 'response_item', timestamp: T(3), payload: { type: 'custom_tool_call', call_id: 'c1', name: 'exec', input: 'text(await tools.exec_command({cmd:"npm test"}))' } };
  const running = summarizeCodex([started, note, call]);
  assert.equal(running.state, 'working');
  assert.equal(running.now, 'Running tests');
  assert.equal(running.nowSince, T(3));
  assert.equal(running.note, 'Checking the schema first.');
  const done = summarizeCodex([started, note, call,
    { type: 'response_item', timestamp: T(4), payload: { type: 'custom_tool_call_output', call_id: 'c1' } },
    { type: 'event_msg', timestamp: T(5), payload: { type: 'task_complete', last_agent_message: 'Implemented the change. More text.' } },
  ]);
  assert.equal(done.state, 'done');
  assert.equal(done.note, 'Implemented the change.');
});

test('parseTail drops a partial first line and bad rows', () => {
  assert.deepEqual(parseTail('{"a":1}\n{"b":2}\nnot json\n', true), [{ b: 2 }]);
  assert.deepEqual(parseTail('{"a":1}\n', false), [{ a: 1 }]);
});

test('sessions are opt-in: only providers with a sessions tile are read', async () => {
  const { sessionProviders } = await import('../lib/progress.mjs');
  assert.equal(sessionProviders([{ items: [{ type: 'quota', provider: 'claude' }] }]).size, 0);
  assert.equal(sessionProviders([]).size, 0);
  assert.equal(sessionProviders(undefined).size, 0);
  const one = sessionProviders([{ items: [{ type: 'sessions', provider: 'codex' }, { type: 'sessions', provider: 'bogus' }] }]);
  assert.deepEqual([...one], ['codex']);
  const both = sessionProviders([{ items: [{ type: 'sessions', provider: 'claude' }] }, { items: [{ type: 'sessions', provider: 'codex' }] }]);
  assert.deepEqual([...both].sort(), ['claude', 'codex']);
});

test('the default layout has no sessions tile', async () => {
  const { sessionProviders } = await import('../lib/progress.mjs');
  const { readFileSync } = await import('node:fs');
  const profiles = JSON.parse(readFileSync(new URL('../config/profiles.json', import.meta.url), 'utf8')).profiles;
  assert.equal(sessionProviders(profiles).size, 0);
  assert.ok(profiles.some((p) => p.id === 'monitor') && profiles.some((p) => p.id === 'workspace'), 'Status and Apps layers stay');
});
