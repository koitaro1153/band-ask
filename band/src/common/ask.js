// iPhone とバンドの間でやり取りするメッセージ（版 1）
//
// iPhone → バンド（文字列の JSON）
//   質問:     {"v":1,"t":"q","id":"q-1","q":"質問文","c":["選択肢1","選択肢2"]}
//   取り消し: {"v":1,"t":"x","id":"q-1"}
// バンド → iPhone（conn.send にはオブジェクトで渡す）
//   表示した: {v:1,t:"r",id:"q-1"}
//   答え:     {v:1,t:"a",id:"q-1",i:0}   i は選択肢の番号（0 から）

const VERSION = 1
const MAX_QUESTION = 400
const MAX_CHOICE = 40
const MIN_CHOICES = 2
const MAX_CHOICES = 4
const ID_PATTERN = /^[A-Za-z0-9_-]{1,32}$/

function text(value, max) {
  return typeof value === 'string' && value.trim().length > 0 && value.length <= max
}

function decode(raw) {
  var message = raw
  if (typeof raw === 'string') {
    try { message = JSON.parse(raw) } catch (_) { return null }
  }
  if (!message || message.v !== VERSION || typeof message.id !== 'string' || !ID_PATTERN.test(message.id)) {
    return null
  }
  if (message.t === 'x') return { t: 'x', id: message.id }
  if (message.t !== 'q' || !text(message.q, MAX_QUESTION) || !Array.isArray(message.c) ||
      message.c.length < MIN_CHOICES || message.c.length > MAX_CHOICES) {
    return null
  }
  for (var i = 0; i < message.c.length; i++) {
    if (!text(message.c[i], MAX_CHOICE)) return null
  }
  return { t: 'q', id: message.id, q: message.q, c: message.c.slice() }
}

function shown(id) { return { v: VERSION, t: 'r', id: id } }
function answer(id, index) { return { v: VERSION, t: 'a', id: id, i: index } }

// 選択肢の頭に付ける記号
const MARKS = ['A', 'B', 'C', 'D']

// iPhone なしで見た目を確かめるための見本
const SAMPLES = [
  { t: 'q', id: 'sample-1', q: '明日の打ち合わせは何時にしますか？', c: ['10時', '14時'] },
  {
    t: 'q', id: 'sample-2',
    q: '週末の買い物リストに「牛乳」を追加しておきますか？それとも今日の帰りに買うよう通知しますか？',
    c: ['リストに追加', '帰りに通知', '両方', 'しない']
  },
  {
    t: 'q', id: 'sample-3',
    q: 'プルリクエストのレビューで指摘が3件ありました。1件目は変数名、2件目はテストの追加、3件目はエラー処理の抜けです。' +
      'すべて直してから再レビューを依頼しますか？それとも急ぎの3件目だけ直して先にマージしますか？' +
      '直す範囲によっては今日中に終わらない可能性があります。',
    c: ['全部直す', '3件目だけ直す', '相談したい']
  }
]

module.exports = {
  VERSION, MAX_QUESTION, MAX_CHOICE, MIN_CHOICES, MAX_CHOICES, MARKS, SAMPLES, decode, shown, answer
}
