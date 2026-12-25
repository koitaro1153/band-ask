#!/usr/bin/env node
'use strict';

// Claude Code のフック。許可の確認（PermissionRequest）と選択肢つきの質問（PreToolUse: AskUserQuestion）を
// Gate（ai-dev の approvals）にカードとして置き、答えが返ったら Claude Code に返す。
// バンドの「回答」アプリは Gate のカードを取りに行って答えるので、このフックは Gate と話すだけ。
//
// 使い方（settings.json の hooks）:
//   PermissionRequest:           node band-hook.js permission
//   PreToolUse（AskUserQuestion）: node band-hook.js question
//
// 何も出力せずに終わると、Claude Code は普段どおり画面で聞く。次のときはそうする:
// 目印のファイルがない、バンドに出せない質問、時間切れ、取り消し、エラー。

const { spawn } = require('node:child_process');
const { existsSync, readFileSync } = require('node:fs');
const { homedir } = require('node:os');
const { basename, join } = require('node:path');

const MARKS = ['A', 'B', 'C', 'D'];
const BAND_MAX_CHOICES = 4;
const TITLE_MAX = 200;
const BODY_MAX = 8000;
const COMMAND_MAX = 2000;

function settings(env = process.env) {
  return {
    flag: env.BAND_ASK_FLAG || join(homedir(), '.config', 'band-ask', 'enabled'),
    ask: env.BAND_ASK_ASK || join(homedir(), 'projects', 'ai-dev', 'bin', 'ask'),
    // フックの標準の時間切れは 600 秒。その前に自分で区切って、画面での確認に戻す。
    timeoutSeconds: Number(env.BAND_ASK_TIMEOUT_SECONDS) > 0 ? Number(env.BAND_ASK_TIMEOUT_SECONDS) : 540,
  };
}

function clip(text, max) {
  const chars = [...String(text ?? '')];
  return chars.length > max ? chars.slice(0, max - 1).join('') + '…' : chars.join('');
}

function sourceOf(input) {
  const source = { task: 'band-hook' };
  if (typeof input.cwd === 'string' && input.cwd) source.project = clip(basename(input.cwd), 80);
  if (typeof input.session_id === 'string' && input.session_id) source.session = clip(input.session_id, 80);
  return source;
}

/** 許可の確認 → Gate の許可カード */
function permissionCard(input) {
  const tool = typeof input.tool_name === 'string' ? input.tool_name : 'ツール';
  const toolInput = input.tool_input && typeof input.tool_input === 'object' ? input.tool_input : {};
  const card = {
    type: 'permission',
    title: clip(`${tool} を許可しますか`, TITLE_MAX),
    source: sourceOf(input),
    urgent: true,
  };
  const lines = [];
  if (typeof toolInput.description === 'string') lines.push(toolInput.description);
  if (typeof toolInput.file_path === 'string') lines.push(`ファイル: ${toolInput.file_path}`);
  if (typeof toolInput.url === 'string') lines.push(`URL: ${toolInput.url}`);
  if (typeof toolInput.command === 'string') {
    card.commands = [clip(toolInput.command, COMMAND_MAX)];
    if (!lines.length) lines.push(clip(toolInput.command, 300));
  }
  if (!lines.length) lines.push(clip(JSON.stringify(toolInput), 1000));
  card.body = clip(lines.join('\n'), BODY_MAX);
  return card;
}

/** Gate の答え → PermissionRequest の出力。決まらなければ null（何も出さない） */
function permissionOutput(result) {
  if (result?.status !== 'answered') return null;
  const decision = result.answer?.decision;
  if (decision === 'approve') {
    return { hookSpecificOutput: { hookEventName: 'PermissionRequest', decision: { behavior: 'allow' } } };
  }
  if (decision === 'reject') {
    const note = typeof result.answer.note === 'string' && result.answer.note ? `（${result.answer.note}）` : '';
    return {
      hookSpecificOutput: {
        hookEventName: 'PermissionRequest',
        decision: { behavior: 'deny', message: `利用者が Gate（バンド）で却下しました${note}` },
      },
    };
  }
  return null;
}

/** AskUserQuestion → Gate の論点カード。バンドに出せない形なら null */
function questionCard(input) {
  const questions = input.tool_input?.questions;
  if (!Array.isArray(questions) || questions.length !== 1) return null;
  const [question] = questions;
  const options = question?.options;
  if (typeof question?.question !== 'string' || !question.question.trim() || question.multiSelect === true ||
      !Array.isArray(options) || options.length < 2 || options.length > BAND_MAX_CHOICES) return null;
  if (!options.every((option) => typeof option?.label === 'string' && option.label.trim())) return null;
  const header = typeof question.header === 'string' && question.header.trim() ? question.header : '質問';
  return {
    type: 'choice',
    title: clip(`${header}: ${question.question}`, TITLE_MAX),
    body: clip(question.question, BODY_MAX),
    source: sourceOf(input),
    urgent: true,
    options: options.map((option, index) => {
      const value = { id: MARKS[index], label: clip(option.label, 200) };
      if (typeof option.description === 'string' && option.description) value.detail = clip(option.description, 1000);
      return value;
    }),
  };
}

/** Gate の答え → PreToolUse の出力（元の質問に answers を足して、そのまま進めさせる） */
function questionOutput(input, result) {
  if (result?.status !== 'answered' || result.answer?.decision !== 'choose') return null;
  const [question] = input.tool_input.questions;
  const index = MARKS.indexOf(result.answer.option);
  const option = question.options[index];
  if (!option) return null;
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'allow',
      updatedInput: { ...input.tool_input, answers: { [question.question]: option.label } },
    },
  };
}

/** bin/ask を動かす。標準出力・終了コードを返す */
function run(ask, args, { stdin, timeoutMs } = {}) {
  return new Promise((resolve) => {
    const child = spawn(ask, args, { stdio: ['pipe', 'pipe', 'ignore'] });
    let stdout = '';
    let timedOut = false;
    const timer = timeoutMs ? setTimeout(() => { timedOut = true; child.kill('SIGTERM'); }, timeoutMs) : null;
    child.stdout.setEncoding('utf8').on('data', (chunk) => { stdout += chunk; });
    child.on('error', () => { clearTimeout(timer); resolve({ code: 1, stdout, timedOut }); });
    child.on('close', (code) => { clearTimeout(timer); resolve({ code, stdout, timedOut }); });
    child.stdin.end(stdin ?? '');
  });
}

function lastJson(text) {
  const line = text.trim().split('\n').filter(Boolean).pop();
  try { return line ? JSON.parse(line) : null; } catch { return null; }
}

/** カードを置いて答えを待つ。時間切れならカードを取り消して null */
async function askGate(card, config, runner = run) {
  const posted = await runner(config.ask, ['post', '--no-wait'], { stdin: JSON.stringify(card), timeoutMs: 150_000 });
  const id = posted.code === 0 ? posted.stdout.trim().split('\n').pop() : null;
  if (!id || !/^[a-f0-9]{16}$/.test(id)) return null;
  const waited = await runner(config.ask, ['wait', id], { timeoutMs: config.timeoutSeconds * 1000 });
  if (waited.timedOut) {
    await runner(config.ask, ['cancel', id, 'フックの時間切れ（画面での確認に戻しました）'], { timeoutMs: 30_000 });
    return null;
  }
  // 0: 回答、3: 取り消し、4: 取り消そうとしたら回答済み
  return [0, 3, 4].includes(waited.code) ? lastJson(waited.stdout) : null;
}

async function handle(mode, input, config, runner = run) {
  if (!existsSync(config.flag)) return null;
  if (mode === 'permission') {
    const card = permissionCard(input);
    return permissionOutput(await askGate(card, config, runner));
  }
  if (mode === 'question') {
    if (input.tool_name !== 'AskUserQuestion') return null;
    const card = questionCard(input);
    return card ? questionOutput(input, await askGate(card, config, runner)) : null;
  }
  return null;
}

async function main() {
  const mode = process.argv[2];
  let input;
  try { input = JSON.parse(readFileSync(0, 'utf8')); } catch { return; }
  try {
    const output = await handle(mode, input, settings());
    if (output) process.stdout.write(JSON.stringify(output) + '\n');
  } catch {
    // 失敗したら何も出さない（普段どおり画面で聞かれる）
  }
}

if (require.main === module) main();

module.exports = {
  permissionCard, permissionOutput, questionCard, questionOutput, askGate, handle, settings, clip,
};
