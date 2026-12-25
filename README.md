# band-ask

Xiaomi Smart Band 10 で、質問に選択肢で答えるための試験用リポジトリです。iPhone から質問を送り、バンドで選んだ答えを iPhone に返します。

**状態: 計画中です。まだコードはありません。**

## 構成（予定）

- `band/` — バンドの Vela アプリ「質問」。届いた質問と選択肢（2〜4個）を表示して振動し、タップした答えを返します。
- `probe/` — iPhone の試験アプリ。質問を送り、答えを受け取って記録します。[turnbitmoto-band](https://github.com/koitaro1153/turnbitmoto-band) の BandProbe と TurnBitMotoBand パッケージ（認証と通信）を使います。

答えをメールなどで届ける部分（受け口の URL、認証情報）はこのリポジトリに入れず、非公開の場所で管理します。

試験の進め方は [docs/PLAN.md](docs/PLAN.md) にあります。

## ライセンス

自作部分は [Apache-2.0](LICENSE) です。turnbitmoto-band から流用する部分は、元の著作権表示とライセンスを [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) に引き継ぎます。BlueBand Map の表示も含みます。
