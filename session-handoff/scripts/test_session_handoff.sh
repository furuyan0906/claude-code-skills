#!/usr/bin/env bash
# 使い方: test_session_handoff.sh [作業ディレクトリ]  (既定は mktemp -d)
# 作業ディレクトリの下に偽の projects ツリーを作り直し、find_session.sh と hook_session_info.sh を検査する。
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
FIND="$SCRIPT_DIR/find_session.sh"
HOOK="$SCRIPT_DIR/hook_session_info.sh"

BASE="$(realpath -m -- "${1:-$(mktemp -d)}")"
P="$BASE/projects"
rm -rf -- "$P"
mkdir -p "$P/-w-proj" "$P/-w-proj-wt" "$P/-w-proj/1111aaaa-0000-4000-8000-000000000001/subagents"
ID1=1111aaaa-0000-4000-8000-000000000001
ID2=2222bbbb-0000-4000-8000-000000000002
ID3=3333cccc-0000-4000-8000-000000000003

# ID1: 1 度だけ名付け。ID2: 「旧名」から「新名」へ付け直し。ID3(worktree 側): 名前なし、本文に名前の文字列を含む。
{
  echo '{"type":"user","cwd":"/w/proj","sessionId":"'$ID1'"}'
  echo '{"type":"custom-title","customTitle":"alpha (0)","sessionId":"'$ID1'"}'
} > "$P/-w-proj/$ID1.jsonl"
{
  echo '{"type":"user","cwd":"/w/proj-wt","sessionId":"'$ID2'"}'
  echo '{"type":"custom-title","customTitle":"旧名","sessionId":"'$ID2'"}'
  echo '{"type":"custom-title","customTitle":"新名","sessionId":"'$ID2'"}'
} > "$P/-w-proj-wt/$ID2.jsonl"
echo '{"type":"user","message":"\"customTitle\":\"alpha (0)\" を探して","cwd":"/w/proj-wt"}' > "$P/-w-proj-wt/$ID3.jsonl"
echo '{"type":"custom-title","customTitle":"sub-only","sessionId":"x"}' > "$P/-w-proj/$ID1/subagents/agent-x.jsonl"
echo '{"type":"custom-title","customTitle":"alpha (0)","sessionId":"x"}' >> "$P/-w-proj/$ID1/subagents/agent-x.jsonl"

# 出力は「終了コード|標準出力」。
run() {
  local out rc
  set +e
  out="$(SESSION_HANDOFF_PROJECTS_DIR="$P" "$@" 2>/dev/null)"
  rc=$?
  set -e
  printf '%s|%s' "$rc" "$out"
}
lines() { local o="${1#*|}"; [[ -z "$o" ]] && echo 0 || wc -l <<<"$o"; }
field() { awk -F'\t' -v k="$2" '{for(i=2;i<=NF;i++) if (index($i, k"=")==1) print substr($i, length(k)+2)}' <<<"${1#*|}"; }

r="$(run "$FIND" "alpha (0)")"
check "(a) 名前で 1 件(本文中の文字列と subagents は当たらない)" "0:1" "${r%%|*}:$(lines "$r")"
check "(a) 当たったのは ID1、印あり、起動 cwd" "* $P/-w-proj/$ID1.jsonl|$ID1|/w/proj" \
  "$(cut -f1 <<<"${r#*|}")|$(field "$r" id)|$(field "$r" cwd)"

r="$(run "$FIND" "新名")"
check "(b) 付け直し後の名前 -> 現在名が一致して印あり" "0|新名|*|$ID2" \
  "${r%%|*}|$(field "$r" name)|$(cut -c1 <<<"${r#*|}")|$(field "$r" id)"

r="$(run "$FIND" "旧名")"
check "(c) 古い名前でも当たる(現在名は新名)" "0|新名|$ID2" "${r%%|*}|$(field "$r" name)|$(field "$r" id)"
check "(c) 古い名前では印なし" "-" "$(cut -c1 <<<"${r#*|}")"

r="$(run "$FIND" "$ID3")"
check "(d) id で見つかる(名前なしは ?)" "0|*|?|$P/-w-proj-wt/$ID3.jsonl" \
  "${r%%|*}|$(cut -c1 <<<"${r#*|}")|$(field "$r" name)|$(cut -f1 <<<"${r#*|}" | cut -c3-)"

r="$(run "$FIND" "無い名前")"
check "(e) 無い名前 -> exit 1、出力なし" "1|" "$r"
r="$(run "$FIND" "9999dddd-0000-4000-8000-000000000009")"
check "(e) 無い id -> exit 1" "1|" "$r"

r="$(run "$FIND" "sub-only")"
check "(f) subagents 配下の名前は無視" "1|" "$r"
r="$(run "$FIND" "agent-x")"
check "(f) subagents 配下は id でも無視" "1|" "$r"

j='{"session_id":"abc123","transcript_path":"/h/.claude/projects/-w-proj/abc123.jsonl","cwd":"/w/proj","hook_event_name":"SessionStart","source":"startup","model":"m"}'
r="$(run bash -c 'printf "%s" "$1" | "$2"' _ "$j" "$HOOK")"
check "(g) hook: サンプル JSON -> 1 行" \
  "0|[session-handoff] session_id=abc123 cwd=/w/proj transcript=/h/.claude/projects/-w-proj/abc123.jsonl source=startup" "$r"
j='{"session_id":"s","transcript_path":"/t.jsonl","cwd":"/c","source":"resume","session_title":"名前 あり"}'
r="$(run bash -c 'printf "%s" "$1" | "$2"' _ "$j" "$HOOK")"
check "(g) hook: session_title があれば末尾に付く" "0|[session-handoff] session_id=s cwd=/c transcript=/t.jsonl source=resume title=名前 あり" "$r"

for case in "空入力|" "不正 JSON|{not json" "配列|[1,2]" "session_id なし|{\"transcript_path\":\"/t\"}"; do
  r="$(run bash -c 'printf "%s" "$1" | "$2"' _ "${case#*|}" "$HOOK")"
  check "(h) hook: ${case%%|*} -> 出力なし exit 0" "0|" "$r"
done
r="$(run env PATH=/nonexistent /bin/bash "$HOOK" <<<"$j")"
check "(h) hook: jq が無い -> 出力なし exit 0" "0|" "$r"

finish
