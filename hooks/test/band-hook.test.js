'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { mkdtempSync, writeFileSync, rmSync } = require('node:fs');
const { tmpdir } = require('node:os');
const { join } = require('node:path');
const hook = require('../band-hook.js');

const bash = {
  hook_event_name: 'PermissionRequest', cwd: '/home/u/projects/demo', session_id: 'abc',
  tool_name: 'Bash', tool_input: { command: 'rm -rf node_modules', description: 'Remove node_modules directory' },
};
const question = (fields = {}) => ({
  hook_event_name: 'PreToolUse', cwd: '/home/u/projects/demo', tool_name: 'AskUserQuestion',
  tool_input: {
    questions: [Object.assign({
      question: 'どの構成にしますか？', header: '構成', multiSelect: false,
      options: [{ label: '横並び', description: '広い画面向け' }, { label: '縦並び' }],
    }, fields)],
  },
});

test('builds an urgent permission card from the tool input', () => {
  assert.deepEqual(hook.permissionCard(bash), {
    type: 'permission', title: 'Bash を許可しますか', urgent: true,
    source: { task: 'band-hook', project: 'demo', session: 'abc' },
    commands: ['rm -rf node_modules'], body: 'Remove node_modules directory',
  });
  const edit = hook.permissionCard({ tool_name: 'Edit', tool_input: { file_path: '/a/b.txt', old_string: 'x' } });
  assert.equal(edit.body, 'ファイル: /a/b.txt');
  assert.equal(edit.commands, undefined);
  const other = hook.permissionCard({ tool_name: 'mcp__x__y', tool_input: { q: 1 } });
  assert.equal(other.body, '{"q":1}');
})

test('maps Gate answers to permission decisions', () => {
  assert.deepEqual(hook.permissionOutput({ status: 'answered', answer: { decision: 'approve' } }),
    { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow' } } });
  const deny = hook.permissionOutput({ status: 'answered', answer: { decision: 'reject', note: '危ない' } });
  assert.equal(deny.hookSpecificOutput.decision.behavior, 'deny');
  assert.match(deny.hookSpecificOutput.decision.message, /却下.*危ない/);
  assert.equal(hook.permissionOutput({ status: 'cancelled' }), null);
  assert.equal(hook.permissionOutput(null), null);
});

test('builds a choice card only for questions the band can show', () => {
  const card = hook.questionCard(question());
  assert.equal(card.type, 'choice');
  assert.equal(card.title, '構成: どの構成にしますか？');
  assert.deepEqual(card.options, [{ id: 'A', label: '横並び', detail: '広い画面向け' }, { id: 'B', label: '縦並び' }]);
  assert.equal(hook.questionCard(question({ multiSelect: true })), null);
  assert.equal(hook.questionCard(question({ options: [{ label: '1つだけ' }] })), null);
  assert.equal(hook.questionCard(question({ options: [1, 2, 3, 4, 5].map((n) => ({ label: String(n) })) })), null);
  assert.equal(hook.questionCard(question({ options: [{ label: 'a' }, { label: ' ' }] })), null);
  const two = question();
  two.tool_input.questions.push(two.tool_input.questions[0]);
  assert.equal(hook.questionCard(two), null);
});

test('answers AskUserQuestion with the chosen label and keeps the original questions', () => {
  const input = question();
  const output = hook.questionOutput(input, { status: 'answered', answer: { decision: 'choose', option: 'B' } });
  assert.deepEqual(output, {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse', permissionDecision: 'allow',
      updatedInput: { questions: input.tool_input.questions, answers: { 'どの構成にしますか？': '縦並び' } },
    },
  });
  assert.equal(hook.questionOutput(input, { status: 'answered', answer: { decision: 'choose', option: 'D' } }), null);
  assert.equal(hook.questionOutput(input, { status: 'cancelled' }), null);
});

function fakeRunner(script) {
  const calls = [];
  const runner = async (ask, args, options) => {
    calls.push({ args, stdin: options?.stdin });
    return script(args);
  };
  return { calls, runner };
}

test('posts, waits and returns the answer', async () => {
  const { calls, runner } = fakeRunner((args) => args[0] === 'post'
    ? { code: 0, stdout: '0123456789abcdef\n' }
    : { code: 0, stdout: '{"status":"answered","answer":{"decision":"approve"}}\n' });
  const result = await hook.askGate({ type: 'permission', title: 't' }, { ask: 'ask', timeoutSeconds: 5 }, runner);
  assert.equal(result.answer.decision, 'approve');
  assert.deepEqual(calls.map((call) => call.args), [['post', '--no-wait'], ['wait', '0123456789abcdef']]);
  assert.equal(JSON.parse(calls[0].stdin).type, 'permission');
});

test('cancels the card when the wait times out', async () => {
  const { calls, runner } = fakeRunner((args) => args[0] === 'post'
    ? { code: 0, stdout: '0123456789abcdef\n' }
    : args[0] === 'wait' ? { code: null, stdout: '', timedOut: true } : { code: 0, stdout: '' });
  assert.equal(await hook.askGate({}, { ask: 'ask', timeoutSeconds: 1 }, runner), null);
  assert.equal(calls[2].args[0], 'cancel');
  assert.equal(calls[2].args[1], '0123456789abcdef');
});

test('gives up quietly when posting fails', async () => {
  const { calls, runner } = fakeRunner(() => ({ code: 1, stdout: '' }));
  assert.equal(await hook.askGate({}, { ask: 'ask', timeoutSeconds: 1 }, runner), null);
  assert.equal(calls.length, 1);
});

test('does nothing unless the flag file exists', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'band-hook-'));
  try {
    const flag = join(dir, 'enabled');
    const { calls, runner } = fakeRunner(() => ({ code: 0, stdout: '0123456789abcdef\n' }));
    const config = { flag, ask: 'ask', timeoutSeconds: 1 };
    assert.equal(await hook.handle('permission', bash, config, runner), null);
    assert.equal(calls.length, 0);
    writeFileSync(flag, '');
    // 質問のツール以外の PreToolUse は相手にしない
    assert.equal(await hook.handle('question', { tool_name: 'Bash', tool_input: {} }, config, runner), null);
    assert.equal(calls.length, 0);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
