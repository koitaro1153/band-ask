# band-ask

Xiaomi Smart Band 10 で、質問に選択肢で答えるための試験用リポジトリです。iPhone から質問を送り、バンドで選んだ答えを iPhone に返します。

**状態: 試験A（バンドの質問アプリ）と試験B（iPhone の試験アプリ）を作成中です。実機ではまだ確かめていません。**

## 構成（予定）

- `band/` — バンドの Vela アプリ「質問」（`dev.bandask.ask`）。届いた質問と選択肢（2〜4個）を表示して振動し、タップした答えを返します。[説明](band/README.md)
- `Sources/AskCore` — 質問と返事の形（バンド側の `band/src/common/ask.js` と同じ決まり）、見本、送ってから答えまでの記録。
- `Sources/AskLink` — 認証が済んだバンドとの間で、質問アプリを開き、質問を送り、返事を受け取る（[turnbitmoto-band](https://github.com/koitaro1153/turnbitmoto-band) の Swift パッケージ `TurnBitMotoBand` を使用）。
- `probe/` — iPhone の試験アプリ AskProbe。鍵の読み込み、接続、質問の送信、答えまでの時間、長さの試験を行います。
- `Sources/NotifyCore`、`notify/` — 案C の試験アプリ NotifyProbe（日本語の表示名「回答」。SideStore が App ID 名に使う正式名は英数字の NotifyProbe）。バンドとの独自の接続を使わず、選択肢ごとの iPhone の通知をバンドで「消去」して答えます。Mi Fitness の接続は切れません。

答えをメールなどで届ける部分（受け口の URL、認証情報）はこのリポジトリに入れず、非公開の場所で管理します。

試験の進め方は [docs/PLAN.md](docs/PLAN.md) にあります。

## AskProbe を使う

Mac で Xcode と XcodeGen を用意し、`(cd probe && xcodegen generate)` で `probe/AskProbe.xcodeproj` を作って実機で実行します。Bundle ID は `dev.bandask.askprobe` です。署名なし IPA は `scripts/package-ask-probe-ipa.sh` で作れます（GitHub Actions でも作ります）。

1. 「Mi Fitness のフォルダを選ぶ」で「このiPhone内」→「Mi Fitness」を選び、バンドを選んで鍵を保存します。
2. バンドに「質問」アプリを AstroBox で入れておきます。
3. 「つなぐ」で、探す → 接続 → 認証 → 質問アプリを開く、まで進みます。初回はアプリの一覧（20/0）から探して開き、署名を記憶します。
4. 質問を書くか見本を選んで「バンドへ送る」。バンドで答えると「結果」に答えと時間が出ます。
5. 終わったら「切る」。つないでいる間は Mi Fitness の同期が失敗します。

記録は「ファイル」アプリの AskProbe フォルダに残ります。鍵と質問文は書きません。

## NotifyProbe を使う（案C の確認）

`(cd notify && xcodegen generate)` で `notify/NotifyProbe.xcodeproj` を作るか、GitHub Actions の `NotifyProbe-IPA` を使います。Bundle ID は `dev.bandask.notifyprobe` です。

1. 「通知を許可する」を押します。Mi Fitness の通知の設定で「回答」をバンドに出す対象に入れます。
2. 見本（2択・3択・4択）を選ぶと、選択肢ごとの通知が D→…→A の順に出ます（バンドでは A が一番上）。件名は「A｜10時」、本文は「これを消すと A で回答：（質問の頭）」です。
3. iPhone をロックするかアプリを閉じ、バンドで選びたい選択肢の通知を 1 件だけ消します。
4. 消された知らせ（`customDismissAction`）が届くと、2 秒待ってから答えを決め、残りの選択肢の通知を消します。2 秒以内に 2 件以上消えたら「すべて消去」とみなし、答えにしません。
5. バンドからの削除では、この知らせは届きません（実機で確認済み。iPhone の画面で消したときだけ届きます）。そのため、質問を出してから最大 10 分の間は、位置情報の更新でアプリを裏で動かし続け、3 秒ごとに表示中の通知と見比べて消えた選択肢を探します。位置は使わず、記録も送信もしません（精度は一番低い 3km）。10 分を過ぎるか、すべての答えが決まったら止めます。初回に「位置の許可（見張り用）」で許可してください。
6. アプリを開いたときと「表示中の通知と見比べる」でも、消えた通知を探します。

記録は「ファイル」→「回答」→ `notifyprobe.log` に残ります。アプリが裏で起こされたか、出してから何秒で知らせが来たかを確かめます。

## 待ち受けモード（Gate とつなぐ）

NotifyProbe の「待ち受け」をオンにすると、最大 8 時間、裏で動き続けます。5 秒ごとに Gate（ai-dev の approvals）の答えていないカードを確認します。

- バンドに出すもの: 許可、完了報告、選択肢が 2〜4 個の論点。見た目のカードと選択肢が 5 個以上の論点は出さず、Gate の画面で答えます。
- 答えは Gate の `POST /api/answers` に送ります。送れなければ保存して送り直します。Gate の画面で先に答えたカードは、バンドからも引っ込めます。
- Gate の URL は iPhone の中だけに保存します。本人確認は Tailscale のログイン名で Gate が行うので、iPhone の Tailscale をオンにしておきます。

Claude Code からの質問を Gate に置くフックは [hooks/](hooks/README.md) にあります。

## テスト

`scripts/test.sh` で Swift のテスト（Linux・Mac）とバンドのアプリのテストを行います。Linux では Swift 6.4 と SQLite の開発用ファイルが要ります。

## ライセンス

自作部分は [Apache-2.0](LICENSE) です。turnbitmoto-band から流用する部分は、元の著作権表示とライセンスを [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) に引き継ぎます。BlueBand Map の表示も含みます。
