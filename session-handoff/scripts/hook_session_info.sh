#!/usr/bin/env bash
# 使い方: SessionStart hook として登録する。stdin の JSON から session_id 等を取り、1 行を標準出力に出す。
# SessionStart の標準出力(exit 0)はそのままモデルの文脈に入る(公式 hooks.md)ので、JSON は組まずにプレーンな 1 行を出す。
# jq が無い、JSON でない、session_id か transcript_path が無いときは何も出さずに exit 0 で終わる(セッション起動を止めないため)。
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0

input="$(cat 2>/dev/null)" || exit 0
[[ -n "$input" ]] || exit 0

line="$(jq -r '
  select(type == "object")
  | select((.session_id // "") != "" and (.transcript_path // "") != "")
  | "[session-handoff] session_id=\(.session_id) cwd=\(.cwd // "?") transcript=\(.transcript_path) source=\(.source // "?")"
    + (if (.session_title // "") != "" then " title=\(.session_title)" else "" end)
' <<<"$input" 2>/dev/null)" || exit 0

[[ -n "$line" ]] && printf '%s\n' "$line"
exit 0
