#!/usr/bin/env bash
# 使い方: find_session.sh <名前|session-id>
# 会話記録 jsonl を名前(custom-title)か session-id で探し、1 件 1 行で出す。
# 探す先は $SESSION_HANDOFF_PROJECTS_DIR、無ければ ${CLAUDE_CONFIG_DIR:-~/.claude}/projects。subagents 配下は除く。
# 見つからなければ標準エラーに理由を出して exit 1。引数の誤りは exit 2。
set -euo pipefail

if [[ $# -ne 1 || -z "$1" ]]; then
  echo "使い方: find_session.sh <名前|session-id>" >&2
  exit 2
fi
command -v jq >/dev/null 2>&1 || { echo "find_session: jq が必要です" >&2; exit 2; }

key="$1"
root="${SESSION_HANDOFF_PROJECTS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
[[ -d "$root" ]] || { echo "find_session: 探す先がありません: $root" >&2; exit 1; }

# 1 ファイルの要約を出す。印は、id で引いたときと、最後の custom-title 行の名前(現在の名前)が引いた名前と一致するときに "*"、それ以外は "-"。
# 記録は数十 MB になるので全文は読まず、grep で必要な行だけを取る。
describe() {
  local f="$1" want="$2" by="${3:-name}" cur cwd mark
  cur="$(grep -F '"type":"custom-title"' -- "$f" | tail -n 1 | jq -r '.customTitle // empty' 2>/dev/null || true)"
  cwd="$(grep -m 1 -o '"cwd":"[^"]*"' -- "$f" | jq -Rr 'split("\":\"")[1] | rtrimstr("\"")' 2>/dev/null || true)"
  mark="-"
  if [[ "$by" == id || "$cur" == "$want" ]]; then mark="*"; fi
  printf '%s %s\tname=%s\tid=%s\tcwd=%s\tmtime=%s\tsize=%s\n' \
    "$mark" "$f" "${cur:-?}" "$(basename -- "$f" .jsonl)" "${cwd:-?}" \
    "$(date -r "$f" '+%Y-%m-%d %H:%M')" "$(stat -c %s -- "$f")"
}

list_jsonl() {
  find "$root" -type d -name subagents -prune -o -type f -name "$1" -print0
}

found=0
if [[ "$key" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
  while IFS= read -r f; do
    describe "$f" "" id
    found=1
  done < <(list_jsonl "$key.jsonl" | xargs -0 -r printf '%s\n')
  [[ $found -eq 1 ]] || { echo "find_session: session-id の記録がありません: $key ($root)" >&2; exit 1; }
else
  # 記録の中では名前は JSON 文字列として書かれるので、同じ形に符号化してから固定文字列で探す。
  pat="\"customTitle\":$(jq -n --arg n "$key" '$n')"
  while IFS= read -r f; do
    describe "$f" "$key"
    found=1
  done < <(list_jsonl '*.jsonl' | xargs -0 -r grep -lF -- "$pat" || true)
  [[ $found -eq 1 ]] || { echo "find_session: その名前の記録がありません: $key ($root)" >&2; exit 1; }
fi
