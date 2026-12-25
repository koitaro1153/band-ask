const test = require('node:test')
const assert = require('node:assert/strict')
const { readFileSync } = require('node:fs')
const { join } = require('node:path')
const { runInNewContext } = require('node:vm')

// vm の別領域で作られたオブジェクトは原型が違うので、JSON を通して比べる
const plain = value => JSON.parse(JSON.stringify(value))
const same = (actual, expected) => assert.deepEqual(plain(actual), expected)

const source = path => readFileSync(join(__dirname, '../src', path), 'utf8')
const script = source('pages/index/index.ux').split('<script>')[1].split('</script>')[0]
  .replace('export default', 'page =')

function fixture({ ready = true, sendFails = false, noVibrator = false } = {}) {
  const module = { exports: {} }
  runInNewContext(source('common/ask.js'), { module })
  const sent = []
  const calls = []
  const connection = {
    getReadyState({ success }) { success({ status: ready ? 1 : 0 }) },
    send({ data, success, fail }) {
      sent.push(data)
      if (sendFails) fail('send failed', 1006)
      else success()
    }
  }
  const features = {
    interconnect: { instance() { calls.push('connect'); return connection } },
    vibrator: noVibrator ? null : { vibrate({ mode }) { calls.push('vibrate ' + mode) } }
  }
  const context = {
    require: name => name.startsWith('@system.') ? features[name.slice(8)] : module.exports,
    console: { info() {} }
  }
  runInNewContext(script, context)
  const page = Object.assign({}, context.page, context.page.private, {
    $app: { exit() { calls.push('exit') } }
  })
  page.onInit()
  return { page, sent, calls, connection }
}

const question = (id = 'q-1', choices = ['はい', 'いいえ', 'あとで']) =>
  JSON.stringify({ v: 1, t: 'q', id, q: '今日の夕方に会議を入れますか？', c: choices })

test('shows a question, vibrates and reports that it was shown', () => {
  const { page, sent, calls, connection } = fixture()
  assert.equal(page.connected, true)
  connection.onmessage({ data: question() })
  assert.equal(page.view, 'question')
  same(page.choices, ['はい', 'いいえ', 'あとで'])
  same(calls, ['connect', 'vibrate long'])
  same(sent, [{ v: 1, t: 'r', id: 'q-1' }])
})

test('asks for confirmation before sending the answer', () => {
  const { page, sent, connection } = fixture()
  connection.onmessage({ data: question() })
  page.pick(1)
  assert.equal(page.view, 'confirm')
  page.back()
  assert.equal(page.view, 'question')
  assert.equal(sent.length, 1)
  page.pick(2)
  page.send()
  assert.equal(page.view, 'done')
  assert.equal(page.status, '送りました')
  same(sent.at(-1), { v: 1, t: 'a', id: 'q-1', i: 2 })
  assert.equal(page.pending, null)
})

test('ignores taps outside the current step', () => {
  const { page, sent, connection } = fixture()
  page.send()
  page.pick(0)
  assert.equal(page.view, 'wait')
  connection.onmessage({ data: question() })
  page.pick(5)
  assert.equal(page.view, 'question')
  assert.equal(sent.length, 1)
})

test('keeps the answer while disconnected and sends it after reconnecting', () => {
  const { page, sent, connection } = fixture({ ready: false })
  assert.equal(page.connected, false)
  connection.onmessage({ data: question() })
  page.pick(0)
  page.send()
  assert.equal(page.status, '未接続です。つながったら送ります')
  assert.equal(page.canRetry, true)
  assert.equal(sent.filter(item => item.t === 'a').length, 0)
  connection.onopen()
  assert.equal(page.status, '送りました')
  same(sent.at(-1), { v: 1, t: 'a', id: 'q-1', i: 0 })
})

test('offers a retry when sending fails', () => {
  const { page, connection } = fixture({ sendFails: true })
  connection.onmessage({ data: question() })
  page.pick(1)
  page.send()
  assert.equal(page.status, '送れませんでした')
  assert.equal(page.canRetry, true)
  assert.match(page.log, /1006/)
  page.retry()
  assert.equal(page.status, '送れませんでした')
})

test('resends the answer when an answered question arrives again', () => {
  const { page, sent, calls, connection } = fixture()
  connection.onmessage({ data: question() })
  page.pick(1)
  page.send()
  page.toWaiting()
  connection.onmessage({ data: question() })
  assert.equal(page.view, 'wait')
  same(sent.at(-1), { v: 1, t: 'a', id: 'q-1', i: 1 })
  assert.equal(calls.filter(call => call.startsWith('vibrate')).length, 1)
})

test('a repeated unanswered question does not vibrate again', () => {
  const { page, sent, calls, connection } = fixture()
  connection.onmessage({ data: question() })
  page.pick(0)
  connection.onmessage({ data: question() })
  assert.equal(page.view, 'confirm')
  assert.equal(calls.filter(call => call.startsWith('vibrate')).length, 1)
  same(sent.at(-1), { v: 1, t: 'r', id: 'q-1' })
})

test('a new question replaces the current one and a cancel closes it', () => {
  const { page, connection } = fixture()
  connection.onmessage({ data: question('q-1') })
  connection.onmessage({ data: question('q-2', ['A案', 'B案']) })
  assert.equal(page.id, 'q-2')
  connection.onmessage({ data: '{"v":1,"t":"x","id":"q-1"}' })
  assert.equal(page.view, 'question')
  connection.onmessage({ data: '{"v":1,"t":"x","id":"q-2"}' })
  assert.equal(page.view, 'wait')
  assert.equal(page.notice, '質問が取り消されました')
})

test('samples never send anything', () => {
  const { page, sent } = fixture()
  page.showSample()
  assert.equal(page.isSample, true)
  page.pick(0)
  page.send()
  assert.equal(page.status, '見本なので送っていません')
  page.showSample()
  assert.equal(page.sampleIndex, 1)
  assert.equal(page.choices.length, 4)
  same(sent, [])
})

test('unreadable messages and a missing vibrator are reported but not fatal', () => {
  const { page, connection } = fixture({ noVibrator: true })
  connection.onmessage({ data: '{"v":1,"t":"q"}' })
  assert.equal(page.view, 'wait')
  assert.equal(page.log, '読めないメッセージ')
  connection.onmessage({ data: question() })
  assert.equal(page.view, 'question')
  assert.match(page.log, /^質問 q-1/)
})

test('long press exits once', () => {
  const { page, calls } = fixture()
  page.exitApp()
  page.exitApp()
  same(calls.filter(call => call === 'exit'), ['exit'])
})
