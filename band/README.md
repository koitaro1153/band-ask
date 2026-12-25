# 質問（バンドのアプリ）

Xiaomi Smart Band 10 向けの Vela アプリです。パッケージ名は `dev.bandask.ask`、画面は 212×520 の縦向きです。

- iPhone から届いた質問と選択肢（2〜4 個）を表示し、振動します。
- 選択肢をタップすると確認画面になり、「送る」で答えを iPhone に返します。間違えたときは「戻る」で選び直せます。
- つながっていないときに送った答えは覚えておき、つながったら送ります。届かなかったときは「もう一度送る」が出ます。
- 同じ質問がもう一度届いたら、送った答えを送り直します（iPhone が答えを受け取り損ねたときのため）。
- iPhone なしでも「見本を表示」で 3 つの見本（短い 2 択・4 択・長い文）を確かめられます。見本の答えは送りません。
- 長押しで終了します。下端に直近の出来事が 1 行出ます（`[ask]` としてログにも残ります）。

## メッセージ（版 1）

iPhone → バンド（`interconnect` の 20/8、文字列の JSON）

```json
{"v":1,"t":"q","id":"q1766650000-1","q":"明日の打ち合わせは何時にしますか？","c":["10時","14時"]}
{"v":1,"t":"x","id":"q1766650000-1"}
```

- `t` は質問 `q` か取り消し `x`。`id` は英数字と `-` `_` で 32 文字まで。
- 質問文は 400 字まで、選択肢は 2〜4 個でそれぞれ 40 字まで（JavaScript の文字数、絵文字は 2 字）。

バンド → iPhone（20/9）

```json
{"v":1,"t":"r","id":"q1766650000-1"}
{"v":1,"t":"a","id":"q1766650000-1","i":1}
```

- `r` は表示した、`a` は答え。`i` は選んだ選択肢の番号（0 から）。

## テスト

```sh
npm ci
npm test
```

## RPK をビルドする

turnbitmoto-band の [RPK のビルド手順](https://github.com/koitaro1153/turnbitmoto-band/blob/main/band/README.md#rpk-をビルドする)と同じです。署名の鍵はリポジトリの外に置き、リポジトリ外の作業用ディレクトリでビルドします。`SIGN_DIR` は `private.pem` と `certificate.pem` があるディレクトリです。

```sh
umask 077
root=$(mktemp -d)
mkdir -p "$root/project/sign/debug"
cp -R src package.json package-lock.json "$root/project/"
cp "$SIGN_DIR/private.pem" "$SIGN_DIR/certificate.pem" "$root/project/sign/debug/"
cd "$root/project"
npm ci
npm run build
ls dist/   # dev.bandask.ask.debug.0.1.0.rpk
```

できた RPK を AstroBox でバンドに入れます。

## 実機で確かめること

- 日本語の表示と折り返し、長い質問のときに画面を上下に動かして選択肢まで届くか
- 届いたときの振動（`vibrator.vibrate({ mode: 'long' })`）
- 400 字の質問が 1 通で届くか（iPhone の試験アプリの「長さの試験」）
- タップの押し間違いが起きにくいか（確認画面の要否）
