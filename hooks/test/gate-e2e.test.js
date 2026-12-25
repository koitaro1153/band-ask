'use strict';

// 一時的に別の Gate（approvals）を空きポートと一時データで起動し、フック → Gate → 回答 → フックの出力を通しで確かめる。
// 動いている Gate には触らない。approvals が手元にないときは飛ばす。

const test = require('node:test');
const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { existsSync, mkdtempSync, rmSync, writeFileSync } = require('node:fs');
const { homedir, tmpdir } = require('node:os');
const { join } = require('node:path');

const APPROVALS = process.env.BAND_ASK_APPROVALS_DIR || join(homedir(), 'projects', 'ai-dev', 'projects', 'approvals');
const HOOK = join(__dirname, '..', 'band-hook.js');
const available = existsSync(join(APPROVALS, 'src', 'server.js'));

async function startGate(dir) {
  const server = spawn(process.execPath, ['src/server.js'], {
    cwd: APPROVALS,
    env: { ...process.env, PORT: '0', OWNER_CHECK: 'off', DATA_DIR: join(dir, 'data'), ASK_TOKEN_FILE: join(dir, 'token') },
    stdio: ['ignore', 'pipe', 'inherit'],
  });
  const url = await new Promise((resolve, reject) => {
    let out = '';
    server.stdout.setEncoding('utf8').on('data', (chunk) => {
      out += chunk;
      const found = /approvals: (http:\/\/\S+)/.exec(out);
      if (found) resolve(found[1]);
    });
    server.on('exit', (code) => reject(new Error(`Gate exited ${code}`)));
  });
  return { server, url };
}

function runHook(mode, input, env) {
  return new Promise((resolve) => {
    const child = spawn(process.execPath, [HOOK, mode], { env: { ...process.env, ...env }, stdio: ['pipe', 'pipe', 'inherit'] });
    let out = '';
    child.stdout.setEncoding('utf8').on('data', (chunk) => { out += chunk; });
    child.on('close', () => resolve(out.trim()));
    child.stdin.end(JSON.stringify(input));
  });
}

async function answerFirstCard(url, answer) {
  for (let i = 0; i < 100; i++) {
    const { cards } = await (await fetch(`${url}/api/cards`)).json();
    if (cards.length) {
      const response = await fetch(`${url}/api/answers`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ answers: [{ id: cards[0].id, answer }] }),
      });
      const body = await response.json();
      assert.equal(body.results[0].ok, true, JSON.stringify(body));
      return cards[0];
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error('card never appeared');
}

test('permission and question hooks round-trip through a temporary Gate', { skip: !available && 'approvals not found' }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'band-hook-e2e-'));
  const { server, url } = await startGate(dir);
  try {
    const flag = join(dir, 'enabled');
    writeFileSync(flag, '');
    const env = {
      BAND_ASK_FLAG: flag, BAND_ASK_ASK: join(APPROVALS, 'bin', 'ask'), BAND_ASK_TIMEOUT_SECONDS: '20',
      APPROVALS_URL: url, ASK_TOKEN_FILE: join(dir, 'token'),
    };

    const permission = runHook('permission', { tool_name: 'Bash', tool_input: { command: 'ls', description: '一覧' } }, env);
    const card = await answerFirstCard(url, { decision: 'approve' });
    assert.equal(card.type, 'permission');
    assert.equal(card.urgent, true);
    assert.deepEqual(JSON.parse(await permission),
      { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow' } } });

    const questionInput = {
      tool_name: 'AskUserQuestion',
      tool_input: { questions: [{ question: 'どちら？', header: '選択', multiSelect: false, options: [{ label: '左' }, { label: '右' }] }] },
    };
    const question = runHook('question', questionInput, env);
    const choice = await answerFirstCard(url, { decision: 'choose', option: 'B' });
    assert.deepEqual(choice.options.map((option) => option.id), ['A', 'B']);
    const output = JSON.parse(await question);
    assert.deepEqual(output.hookSpecificOutput.updatedInput.answers, { 'どちら？': '右' });

    // 目印のファイルを消すと、何も出さずにすぐ終わる（画面での確認に任せる）
    rmSync(flag);
    assert.equal(await runHook('permission', { tool_name: 'Bash', tool_input: { command: 'ls' } }, env), '');
  } finally {
    server.kill();
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a timed-out hook cancels its card and prints nothing', { skip: !available && 'approvals not found' }, async () => {
  const dir = mkdtempSync(join(tmpdir(), 'band-hook-e2e-'));
  const { server, url } = await startGate(dir);
  try {
    const flag = join(dir, 'enabled');
    writeFileSync(flag, '');
    const env = {
      BAND_ASK_FLAG: flag, BAND_ASK_ASK: join(APPROVALS, 'bin', 'ask'), BAND_ASK_TIMEOUT_SECONDS: '2',
      APPROVALS_URL: url, ASK_TOKEN_FILE: join(dir, 'token'),
    };
    assert.equal(await runHook('permission', { tool_name: 'Bash', tool_input: { command: 'ls' } }, env), '');
    const { cards } = await (await fetch(`${url}/api/cards`)).json();
    assert.equal(cards.length, 0);
    const { cards: history } = await (await fetch(`${url}/api/history`)).json();
    assert.equal(history[0].status, 'cancelled');
  } finally {
    server.kill();
    rmSync(dir, { recursive: true, force: true });
  }
});
