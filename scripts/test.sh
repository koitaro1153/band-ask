#!/usr/bin/env bash
# Swift のテスト（Linux では SQLite の開発用ファイルの場所を環境変数で渡せる）とバンドのアプリのテスト。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

args=()
if [[ "$(uname -s)" == Linux ]]; then
    [[ -n "${SQLITE3_INCLUDE_DIR:-}" ]] && args+=(-Xcc "-I$SQLITE3_INCLUDE_DIR")
    [[ -n "${SQLITE3_LIBRARY_DIR:-}" ]] && args+=(-Xlinker "-L$SQLITE3_LIBRARY_DIR")
fi
swift test "${args[@]}"
(cd band && node --test)
(cd hooks && node --test)
