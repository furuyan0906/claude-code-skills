#!/usr/bin/env bash
# 使い方: resolve_anchor.sh [PATH]
# PATH が git worktree の中なら、anchor(main worktree)側の同じ相対位置の絶対パスを出す。
# anchor の中なら PATH 自身の絶対パスを出す。git の外なら exit 1。
# hook_anchor_redirect.sh から source されるので、関数は ra_ 接頭辞で名前を分ける。
set -euo pipefail

ra_canonical() {
  # 呼び手が新規作成するパスも扱うため、存在しない末尾を許す -m を使う。
  realpath -m -- "$1"
}

ra_nearest_existing_dir() {
  local p="$1"
  while [[ ! -d "$p" ]]; do
    p="$(dirname -- "$p")"
  done
  printf '%s\n' "$p"
}

# 成功時に RA_TARGET / RA_TOP / RA_ANCHOR / RA_REL を設定する。失敗時は理由を標準エラーに出して 1 を返す。
ra_locate() {
  local target dir top first anchor
  target="$(ra_canonical "$1")"
  dir="$(ra_nearest_existing_dir "$target")"
  if ! top="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)"; then
    echo "resolve_anchor: git の作業ツリーの外です: $target" >&2
    return 1
  fi
  # --git-common-dir の親を anchor にしないのは、submodule では superproject の .git/modules/… を指して誤るため。
  # head で切らずに全行を読むのは、pipefail 下で SIGPIPE による失敗を避けるため。
  if ! first="$(git -C "$dir" worktree list --porcelain 2>/dev/null | awk 'NR==1{print} NR==2{print}')"; then
    echo "resolve_anchor: git worktree list に失敗しました: $dir" >&2
    return 1
  fi
  anchor="$(sed -n '1s/^worktree //p' <<<"$first")"
  # 先頭が bare リポジトリのときは置き換え先の作業ツリーが無いので、誤った先へ向けずに失敗とする。
  if [[ -z "$anchor" ]] || grep -qx 'bare' <<<"$first"; then
    echo "resolve_anchor: anchor となる作業ツリーがありません(bare リポジトリ?): $dir" >&2
    return 1
  fi
  RA_TARGET="$target"
  RA_TOP="$(ra_canonical "$top")"
  RA_ANCHOR="$(ra_canonical "$anchor")"
  if [[ "$RA_TARGET" == "$RA_TOP" ]]; then
    RA_REL=""
  else
    RA_REL="${RA_TARGET#"$RA_TOP"/}"
  fi
}

ra_is_anchor() {
  [[ "$RA_TOP" == "$RA_ANCHOR" ]]
}

ra_mapped_path() {
  if ra_is_anchor; then
    printf '%s\n' "$RA_TARGET"
  elif [[ -z "$RA_REL" ]]; then
    printf '%s\n' "$RA_ANCHOR"
  else
    printf '%s\n' "$RA_ANCHOR/$RA_REL"
  fi
}

ra_main() {
  ra_locate "${1:-$PWD}" || exit 1
  ra_mapped_path
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  ra_main "$@"
fi
