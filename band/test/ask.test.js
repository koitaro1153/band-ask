const test = require('node:test')
const assert = require('node:assert/strict')
const ask = require('../src/common/ask.js')

const question = (fields = {}) => JSON.stringify(Object.assign(
  { v: 1, t: 'q', id: 'q-1', q: '明日は晴れますか？', c: ['はい', 'いいえ'] }, fields))

test('decodes a question and a cancel', () => {
  assert.deepEqual(ask.decode(question()), { t: 'q', id: 'q-1', q: '明日は晴れますか？', c: ['はい', 'いいえ'] })
  assert.deepEqual(ask.decode('{"v":1,"t":"x","id":"q-1"}'), { t: 'x', id: 'q-1' })
  // interconnect がオブジェクトで渡してきた場合も読む
  assert.equal(ask.decode(JSON.parse(question())).id, 'q-1')
})

test('rejects malformed messages', () => {
  const bad = [
    'not json', '', 'null', question({ v: 2 }), question({ t: 'z' }), question({ id: '' }),
    question({ id: 'a b' }), question({ id: 'x'.repeat(33) }), question({ q: '' }), question({ q: '   ' }),
    question({ q: 'あ'.repeat(ask.MAX_QUESTION + 1) }), question({ c: ['一つだけ'] }),
    question({ c: ['1', '2', '3', '4', '5'] }), question({ c: ['ok', ''] }), question({ c: ['ok', 3] }),
    question({ c: ['ok', 'あ'.repeat(ask.MAX_CHOICE + 1)] }), question({ c: 'はい' })
  ]
  for (const raw of bad) assert.equal(ask.decode(raw), null, raw)
})

test('accepts the limits exactly', () => {
  const message = ask.decode(question({ q: 'あ'.repeat(ask.MAX_QUESTION), c: ['1', '2', '3', 'い'.repeat(ask.MAX_CHOICE)] }))
  assert.equal(message.c.length, 4)
})

test('builds replies as plain objects', () => {
  assert.deepEqual(ask.shown('q-1'), { v: 1, t: 'r', id: 'q-1' })
  assert.deepEqual(ask.answer('q-1', 2), { v: 1, t: 'a', id: 'q-1', i: 2 })
})

test('samples are valid questions', () => {
  for (const sample of ask.SAMPLES) {
    assert.deepEqual(ask.decode(JSON.stringify(Object.assign({ v: 1 }, sample))), sample)
  }
})

test('a full question fits in one band write of 512 bytes', () => {
  // 最大の質問を UTF-8 にしたときの大きさ（分割が必要かどうかの目安）
  const largest = question({ id: 'x'.repeat(32), q: 'あ'.repeat(ask.MAX_QUESTION), c: Array(4).fill('い'.repeat(ask.MAX_CHOICE)) })
  const bytes = Buffer.byteLength(largest)
  assert.ok(bytes > 512, 'largest question is ' + bytes + ' bytes and needs to be split by the transport')
  const typical = Buffer.byteLength(JSON.stringify(Object.assign({ v: 1 }, ask.SAMPLES[1])))
  assert.ok(typical < 512, 'typical question is ' + typical + ' bytes')
})
