#!/usr/bin/env bash
# 使い方: test_hook.sh [作業ディレクトリ]  (既定は mktemp -d)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
HOOK="$SCRIPT_DIR/hook_anchor_redirect.sh"

BASE="$(realpath -m -- "${1:-$(mktemp -d)}")"
mkdir -p "$BASE"
make_fixture "$BASE"
A="$BASE/proj"
W="$BASE/proj-wt"

# 引数: JSON、hook の引数… 。出力は「終了コード|標準出力」。
run_hook() {
  local json="$1" out rc
  shift
  set +e
  out="$(printf '%s' "$json" | "$HOOK" "$@" 2>/dev/null)"
  rc=$?
  set -e
  printf '%s|%s' "$rc" "$out"
}

tool_json() {
  jq -nc --arg t "$1" --arg c "$2" --argjson i "$3" '{tool_name: $t, cwd: $c, tool_input: $i}'
}

ui() { jq -c "$1" <<<"${2#*|}"; }

j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/claude/a.md" '{file_path: $p, offset: 3, limit: 10}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Read 両方あり(worktree 内対象) -> file_path が anchor 側" "\"$A/docs/claude/a.md\"" "$(ui '.hookSpecificOutput.updatedInput.file_path' "$r")"
check "Read 他キー不変" '[3,10]' "$(ui '[.hookSpecificOutput.updatedInput.offset, .hookSpecificOutput.updatedInput.limit]' "$r")"
check "Read permissionDecision なし" 'null' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"
check "Read hookEventName" '"PreToolUse"' "$(ui '.hookSpecificOutput.hookEventName' "$r")"

j="$(tool_json Edit "$W" "$(jq -nc --arg p "$W/sub/docs/claude/keep.md" '{file_path: $p, old_string: "s\n", new_string: "t \"q\"\n", replace_all: false}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Edit old_string/new_string/replace_all 保持" \
  "$(jq -nc --arg p "$A/sub/docs/claude/keep.md" '{file_path: $p, old_string: "s\n", new_string: "t \"q\"\n", replace_all: false}')" \
  "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Write "$W" "$(jq -nc --arg p "$W/sub/docs/claude/new/x.md" '{file_path: $p, content: "x"}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Write 未存在パス -> anchor 側" "{\"file_path\":\"$A/sub/docs/claude/new/x.md\",\"content\":\"x\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

echo only > "$W/docs/claude/only_wt.md"
j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/claude/only_wt.md" '{file_path: $p}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Read worktree 側のみ -> deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"
check "Read worktree 側のみ -> 理由に anchor 側パス、updatedInput なし" 'true' \
  "$(jq --arg p "$A/docs/claude/only_wt.md" '(.hookSpecificOutput.permissionDecisionReason | contains($p)) and (.hookSpecificOutput.updatedInput == null)' <<<"${r#*|}")"
j="$(tool_json Edit "$W" "$(jq -nc --arg p "$W/docs/claude/only_wt.md" '{file_path: $p, old_string: "a", new_string: "b"}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Edit worktree 側のみ -> deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"
j="$(tool_json Write "$W" "$(jq -nc --arg p "$W/docs/claude/only_wt.md" '{file_path: $p, content: "x"}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Write worktree 側のみ -> 置き換え(deny しない)" "\"$A/docs/claude/only_wt.md\"" "$(ui '.hookSpecificOutput.updatedInput.file_path' "$r")"
j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/claude/none.md" '{file_path: $p}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Read 両方なし -> 置き換え" "\"$A/docs/claude/none.md\"" "$(ui '.hookSpecificOutput.updatedInput.file_path' "$r")"

j="$(tool_json Read "$A" "$(jq -nc --arg p "$A/docs/claude/a.md" '{file_path: $p}')")"
check "Read anchor 内 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/design/b.md" '{file_path: $p}')")"
check "Read docs/design -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/claude2/c.md" '{file_path: $p}')")"
check "Read docs/claude2 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Read "$W" "$(jq -nc --arg p "$BASE/outside/docs/claude/x.md" '{file_path: $p}')")"
check "Read git の外 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Grep "$W" "$(jq -nc --arg p "$W/docs/claude" '{pattern: "a", path: $p, output_mode: "content"}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Grep path -> anchor 側、他キー不変" \
  "{\"pattern\":\"a\",\"path\":\"$A/docs/claude\",\"output_mode\":\"content\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" '{"pattern":"**/*.md","path":"docs/claude"}')"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob 相対 path(cwd 起点) -> anchor 側" "\"$A/docs/claude\"" "$(ui '.hookSpecificOutput.updatedInput.path' "$r")"

j="$(tool_json Grep "$W" '{"pattern":"a"}')"
check "Grep path 省略 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Glob "$W" "$(jq -nc --arg p "$W" '{pattern: "docs/claude/*.md", path: $p}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob pattern に区切り、path=worktree ルート -> path が anchor 側、pattern は残り" \
  "{\"pattern\":\"*.md\",\"path\":\"$A/docs/claude\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" '{"pattern":"sub/docs/claude/**/*.md"}')"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob pattern に区切り、path 省略(cwd 起点) -> path が anchor 側" \
  "{\"pattern\":\"**/*.md\",\"path\":\"$A/sub/docs/claude\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" "$(jq -nc --arg p "$W/docs/claude/*.md" '{pattern: $p}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob pattern が worktree の絶対パス、path 省略 -> path が anchor 側" \
  "{\"pattern\":\"*.md\",\"path\":\"$A/docs/claude\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" '{"pattern":"docs/claude"}')"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob pattern が区切りだけ -> pattern は *" \
  "{\"pattern\":\"*\",\"path\":\"$A/docs/claude\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" '{"pattern":"*/docs/claude/*.md"}')"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob 区切りより前にワイルドカード -> deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"

j="$(tool_json Glob "$W" "$(jq -nc --arg p "$W/docs/claude" '{pattern: "*.md", path: $p}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Glob pattern に区切りなし、path=worktree の docs/claude -> path だけ置き換え" \
  "{\"pattern\":\"*.md\",\"path\":\"$A/docs/claude\"}" "$(ui '.hookSpecificOutput.updatedInput' "$r")"

j="$(tool_json Glob "$W" "$(jq -nc --arg p "$A" '{pattern: "*/docs/claude/*.md", path: $p}')")"
check "Glob path が anchor 内 -> pattern に区切りがあっても出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Glob "$W" '{"pattern":"docs/claude2/*.md"}')"
check "Glob pattern が docs/claude2 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Bash "$W" "$(jq -nc --arg c "bash ~/.claude/skills/anchor-path/scripts/resolve_anchor.sh $W/docs/claude/a.md" '{command: $c}')")"
check "Bash resolve_anchor.sh に worktree 側パス -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Bash "$W" "$(jq -nc --arg c "cat $W/docs/claude/a.md" '{command: $c}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Bash 単なる cat -> 従来どおり deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"

j="$(tool_json Bash "$W" "$(jq -nc --arg c "cat \"$W/docs/claude/a.md\" | wc -l" '{command: $c}')")"
r="$(run_hook "$j" --dir docs/claude)"
check "Bash 絶対パス -> deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"
check "Bash 理由に anchor 側パス" 'true' "$(jq --arg p "$A/docs/claude/a.md" '.hookSpecificOutput.permissionDecisionReason | contains($p)' <<<"${r#*|}")"

j="$(tool_json Bash "$W" '{"command":"ls sub/docs/claude/"}')"
r="$(run_hook "$j" --dir docs/claude)"
check "Bash 相対パス -> deny" '"deny"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"

j="$(tool_json Bash "$A" "$(jq -nc --arg c "cat $W/docs/claude/a.md" '{command: $c}')")"
check "Bash cwd が anchor -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

j="$(tool_json Bash "$W" '{"command":"ls docs/claude2 docs/design"}')"
check "Bash 対象外 -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

check "不正 JSON -> 出力なし exit 0" "0|" "$(run_hook '{not json' --dir docs/claude)"

j="$(tool_json Read "$W" "$(jq -nc --arg p "$W/docs/claude/a.md" '{file_path: $p}')")"
check "--dir 未指定 -> 出力なし" "0|" "$(run_hook "$j")"

r="$(run_hook "$j" --dir docs/claude --allow)"
check "--allow -> permissionDecision allow" '"allow"' "$(ui '.hookSpecificOutput.permissionDecision' "$r")"

r="$(run_hook "$j" --dir docs/other --dir docs/claude)"
check "--dir 複数" "\"$A/docs/claude/a.md\"" "$(ui '.hookSpecificOutput.updatedInput.file_path' "$r")"

j="$(tool_json WebFetch "$W" "$(jq -nc --arg p "$W/docs/claude/a.md" '{url: $p}')")"
check "他のツール -> 出力なし" "0|" "$(run_hook "$j" --dir docs/claude)"

finish
