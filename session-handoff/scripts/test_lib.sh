#!/usr/bin/env bash
# 検査の判定と集計。anchor-path の test_lib.sh から check/finish を写したもの(仮リポジトリの作成は不要なので除いた)。
set -euo pipefail

FAILS=0

check() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    printf 'PASS  %s\n' "$name"
  else
    printf 'FAIL  %s\n      期待: %s\n      実際: %s\n' "$name" "$expected" "$actual"
    FAILS=$((FAILS + 1))
  fi
}

finish() {
  if [[ $FAILS -gt 0 ]]; then
    echo "FAIL 件数: $FAILS"
    exit 1
  fi
  echo "全件 PASS"
}
