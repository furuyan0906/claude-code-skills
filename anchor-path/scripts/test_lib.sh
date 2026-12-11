#!/usr/bin/env bash
# test_resolve_anchor.sh と test_hook.sh が共有する仮リポジトリの作成と判定。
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

# 仮リポジトリ proj と、その worktree proj-wt を BASE の下に作り直す。
make_fixture() {
  local base="$1"
  rm -rf -- "$base/proj" "$base/proj-wt" "$base/outside"
  mkdir -p "$base/proj/docs/claude" "$base/proj/sub/docs/claude" "$base/proj/docs/design" \
           "$base/proj/docs/claude2" "$base/outside"
  echo a > "$base/proj/docs/claude/a.md"
  echo s > "$base/proj/sub/docs/claude/keep.md"
  echo b > "$base/proj/docs/design/b.md"
  echo c > "$base/proj/docs/claude2/c.md"
  git -C "$base/proj" init -q
  git -C "$base/proj" add -A
  git -C "$base/proj" -c user.name=test -c user.email=test@example.invalid commit -qm init
  git -C "$base/proj" worktree add -q "$base/proj-wt" -b wt 2>/dev/null
}
