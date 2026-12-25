# Claude Code のフック（Gate 経由でバンドに聞く）

`band-hook.js` は Claude Code のフックです。許可の確認と選択肢つきの質問を、Gate（ai-dev の approvals）に急ぎのカードとして置きます。答えが返ったら Claude Code に返します。バンドの「回答」アプリ（待ち受けモード）が Gate のカードを取りに行って答えます。Gate の画面から答えても同じです。

- **許可の確認（`PermissionRequest`）**: Gate の許可カードにします。許可なら `allow`、却下なら `deny` を返します。
- **選択肢つきの質問（`PreToolUse` の `AskUserQuestion`）**: 質問が 1 つで、選択肢が 2〜4 個で、複数選択でないときだけ Gate の論点カードにします。答えは `updatedInput` の `answers` に入れて返します。
- 次のときは何も出力せず、普段どおり画面で聞かれます。
  - 目印のファイルがない
  - バンドに出せない形の質問
  - 時間切れ（標準 540 秒。カードは取り消します）
  - 取り消し
  - エラー

Gate 本体には手を入れません。カードの登録と待機には、既存の `bin/ask` を使います。

## オン・オフ

```sh
mkdir -p ~/.config/band-ask && touch ~/.config/band-ask/enabled   # オン
rm ~/.config/band-ask/enabled                                     # オフ
```

## 設定（試験用のプロジェクトの `.claude/settings.local.json`）

`/path/to/band-ask` はこのリポジトリの場所です。

```json
{
  "hooks": {
    "PermissionRequest": [
      { "matcher": "*", "hooks": [{ "type": "command", "command": "node /path/to/band-ask/hooks/band-hook.js permission", "timeout": 600 }] }
    ],
    "PreToolUse": [
      { "matcher": "AskUserQuestion", "hooks": [{ "type": "command", "command": "node /path/to/band-ask/hooks/band-hook.js question", "timeout": 600 }] }
    ]
  }
}
```

## 環境変数

| 変数 | 既定値 | 用途 |
| --- | --- | --- |
| `BAND_ASK_FLAG` | `~/.config/band-ask/enabled` | 目印のファイル |
| `BAND_ASK_ASK` | `~/projects/ai-dev/bin/ask` | Gate の CLI |
| `BAND_ASK_TIMEOUT_SECONDS` | `540` | 答えを待つ長さ。フックの時間切れ（600 秒）より短くします |

## テスト

```sh
cd hooks && node --test
```

`test/gate-e2e.test.js` は、approvals（`~/projects/ai-dev/projects/approvals`、`BAND_ASK_APPROVALS_DIR` で変更可）があれば、一時的に別の Gate を空きポートと一時データで起動します。フックから Gate、回答、フックの出力までを通しで確かめます。動いている Gate には触りません。approvals がなければ飛ばします。
