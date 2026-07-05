#!/usr/bin/env bash
# LexerKit の TLA+ 仕様を TLC モデル検査器で検証する。
#
#   ./formal/tla/check.sh            # 全仕様を検査
#   ./formal/tla/check.sh ModeStack  # 個別の仕様を検査
#
# tla2tools.jar が無ければ自動でダウンロードする (TLA_TOOLS_JAR で上書き可)。
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JAR="${TLA_TOOLS_JAR:-$DIR/tla2tools.jar}"
VERSION="v1.8.0"
URL="https://github.com/tlaplus/tlaplus/releases/download/${VERSION}/tla2tools.jar"

if ! command -v java >/dev/null 2>&1; then
  echo "error: java が必要です (TLC の実行に使用)" >&2
  exit 1
fi

if [ ! -f "$JAR" ]; then
  echo "tla2tools.jar が見つかりません。${VERSION} を取得します..." >&2
  curl -fsSL -o "$JAR" "$URL"
fi

specs=("$@")
if [ ${#specs[@]} -eq 0 ]; then
  specs=(ModeStack LongestMatch TokenSpans Progress KeywordLookup ModeEmit \
         DfaRun ScanUntil TrieRun ScanEscapeCase1 SwitchByte CommitBest EndToEnd)
fi

cd "$DIR"
status=0
for spec in "${specs[@]}"; do
  echo "=== TLC: ${spec} ==="
  if java -XX:+UseParallelGC -cp "$JAR" tlc2.TLC -nowarning "${spec}.tla"; then
    :
  else
    status=1
  fi
  echo
done

if [ $status -eq 0 ]; then
  echo "全仕様の検査に成功しました。"
else
  echo "検査に失敗した仕様があります。" >&2
fi
exit $status
