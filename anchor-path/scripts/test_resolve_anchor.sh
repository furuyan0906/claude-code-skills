#!/usr/bin/env bash
# 使い方: test_resolve_anchor.sh [作業ディレクトリ]  (既定は mktemp -d)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/test_lib.sh"
RESOLVE="$SCRIPT_DIR/resolve_anchor.sh"

BASE="$(realpath -m -- "${1:-$(mktemp -d)}")"
mkdir -p "$BASE"
make_fixture "$BASE"
A="$BASE/proj"
W="$BASE/proj-wt"

check "anchor 内のファイル -> 自身" "$A/docs/claude/a.md" "$("$RESOLVE" "$A/docs/claude/a.md")"
check "worktree 内のファイル -> anchor 側" "$A/docs/claude/a.md" "$("$RESOLVE" "$W/docs/claude/a.md")"
check "worktree 内の未存在パス -> anchor 側" "$A/sub/docs/claude/new/x.md" "$("$RESOLVE" "$W/sub/docs/claude/new/x.md")"
check "worktree のトップ -> anchor のトップ" "$A" "$("$RESOLVE" "$W")"
check "相対パス(cwd 起点)" "$A/docs/design/b.md" "$(cd "$W/docs" && "$RESOLVE" design/b.md)"
check "引数省略は cwd" "$A/sub" "$(cd "$W/sub" && "$RESOLVE")"

set +e
out="$("$RESOLVE" "$BASE/outside/x.md" 2>/dev/null)"
rc=$?
set -e
check "git の外 -> exit 1" "1:" "$rc:$out"

finish
