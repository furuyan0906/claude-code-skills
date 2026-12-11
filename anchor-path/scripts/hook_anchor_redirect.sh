#!/usr/bin/env bash
# Claude Code の PreToolUse hook。
# 使い方: hook_anchor_redirect.sh --dir <区切り> [--dir <区切り> …] [--allow]
# worktree 内の対象パスを anchor 側へ置き換える(Read/Edit/Write/Glob/Grep)か、Bash を拒否する。
set -Eeuo pipefail

# hook の不具合で作業を止めないため、想定外の失敗はすべて素通し(exit 0、出力なし)に倒す。
trap 'echo "[anchor-path] 内部エラーのため素通しします(行 $LINENO)" >&2; exit 0' ERR

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=resolve_anchor.sh
source "$SCRIPT_DIR/resolve_anchor.sh"

DIRS=()
ALLOW=0

pass() {
  [[ $# -gt 0 ]] && echo "[anchor-path] $*" >&2
  exit 0
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir)
        [[ $# -ge 2 ]] || pass "--dir に値がありません。素通しします"
        local d="${2#/}"
        d="${d%/}"
        [[ -n "$d" ]] && DIRS+=("$d")
        shift 2
        ;;
      --allow) ALLOW=1; shift ;;
      *) pass "不明な引数 $1。素通しします" ;;
    esac
  done
}

# 区切りの文字列を含まないパスでは git を呼ばずに抜けるための粗い判定。
mentions_any_dir() {
  local s="$1" d
  for d in "${DIRS[@]}"; do
    [[ "$s" == *"$d"* ]] && return 0
  done
  return 1
}

# トップレベルからの相対パスが区切りをパスの区切り単位で含むか。トップレベルより上の階層は見ない。
rel_matches_dir() {
  local rel="/$1/" d
  for d in "${DIRS[@]}"; do
    [[ "$rel" == *"/$d/"* ]] && { MATCHED_DIR="$d"; return 0; }
  done
  return 1
}

to_absolute() {
  local p="$1" base="$2"
  [[ "$p" == "~/"* ]] && p="$HOME/${p#\~/}"
  if [[ "$p" == /* ]]; then printf '%s\n' "$p"; else printf '%s\n' "$base/$p"; fi
}

# 規則に当たれば置き換え先を MAPPED に入れて 0、当たらなければ 1。
map_if_target() {
  local abs="$1"
  mentions_any_dir "$abs" || return 1
  ra_locate "$abs" 2>/dev/null || return 1
  ra_is_anchor && return 1
  rel_matches_dir "$RA_REL" || return 1
  MAPPED="$(ra_mapped_path)"
}

emit_updated_input() {
  local key="$1" value="$2"
  jq -c --arg k "$key" --arg v "$value" --argjson allow "$ALLOW" '
    {hookSpecificOutput: (
      {hookEventName: "PreToolUse", updatedInput: (.tool_input | .[$k] = $v)}
      + (if $allow == 1 then {permissionDecision: "allow"} else {} end)
    )}' <<<"$INPUT"
}

emit_deny() {
  jq -nc --arg r "$1" '
    {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
}

handle_path_tool() {
  local key="$1" raw abs
  raw="$(jq -r --arg k "$key" '.tool_input[$k] // empty | strings' <<<"$INPUT")"
  [[ -n "$raw" ]] || exit 0
  abs="$(to_absolute "$raw" "$CWD")"
  map_if_target "$abs" || exit 0
  # 置き換えた先で黙って「ファイルが無い」になると理由が分からないため、worktree 側にだけあるときは deny の理由で伝える。
  # Write は新規作成が本来の用途なので除く。両方に無いときは置き換え、通常のエラーに任せる。
  if [[ "$DENY_IF_ONLY_IN_WORKTREE" == 1 && ! -e "$MAPPED" && -e "$abs" ]]; then
    emit_deny "worktree 側にだけある $MATCHED_DIR のファイルです。anchor 側 $MAPPED に無いので読みません(ブランチに縛られない文書は anchor 側に置く設計)。anchor 側へ置くか、パスを確かめてください。"
    echo "[anchor-path] worktree 側にだけあるため拒否: $raw" >&2
    exit 0
  fi
  emit_updated_input "$key" "$MAPPED"
  echo "[anchor-path] $raw -> $MAPPED" >&2
}

# pattern の中の区切りを、区切り単位で探す。見つかれば区切りまでを GLOB_PREFIX、その後ろを GLOB_REST に入れて 0。
split_pattern_at_dir() {
  local pat="$1" d
  for d in "${DIRS[@]}"; do
    if [[ "$pat" == "$d" || "$pat" == "$d/"* ]]; then
      GLOB_PREFIX="$d"
    elif [[ "$pat" == *"/$d" || "$pat" == *"/$d/"* ]]; then
      local head="${pat%%"/$d"/*}"
      [[ "$head" == "$pat" ]] && head="${pat%"/$d"}"
      GLOB_PREFIX="$head/$d"
    else
      continue
    fi
    GLOB_REST="${pat#"$GLOB_PREFIX"}"
    GLOB_REST="${GLOB_REST#/}"
    [[ -n "$GLOB_REST" ]] || GLOB_REST='*'
    MATCHED_DIR="$d"
    return 0
  done
  return 1
}

handle_glob() {
  local raw pat base
  raw="$(jq -r '.tool_input.path // empty | strings' <<<"$INPUT")"
  # path 自体が対象なら path だけを置き換える(Grep と同じ扱い)。
  if [[ -n "$raw" ]] && map_if_target "$(to_absolute "$raw" "$CWD")"; then
    emit_updated_input path "$MAPPED"
    echo "[anchor-path] $raw -> $MAPPED" >&2
    exit 0
  fi
  pat="$(jq -r '.tool_input.pattern // empty | strings' <<<"$INPUT")"
  [[ -n "$pat" ]] || exit 0
  mentions_any_dir "$pat" || exit 0
  split_pattern_at_dir "$pat" || exit 0
  if [[ -n "$raw" ]]; then base="$(to_absolute "$raw" "$CWD")"; else base="$CWD"; fi
  [[ "$GLOB_PREFIX" == /* ]] && base="$GLOB_PREFIX"
  ra_locate "$base" 2>/dev/null || exit 0
  ra_is_anchor && exit 0
  # 区切りより前にワイルドカードがあると、どの anchor 側ディレクトリに向けるかが一意に決まらないため止める。
  if [[ "$GLOB_PREFIX" == *[\*\?\[\{]* ]]; then
    emit_deny "Glob の pattern に worktree 側の $MATCHED_DIR が含まれています。path に anchor 側のディレクトリを指定し、pattern はその下の相対にしてください。"
    echo "[anchor-path] Glob を拒否: $pat" >&2
    exit 0
  fi
  [[ "$GLOB_PREFIX" == /* ]] || base="$base/$GLOB_PREFIX"
  map_if_target "$base" || exit 0
  jq -c --arg p "$MAPPED" --arg g "$GLOB_REST" --argjson allow "$ALLOW" '
    {hookSpecificOutput: (
      {hookEventName: "PreToolUse", updatedInput: (.tool_input | .path = $p | .pattern = $g)}
      + (if $allow == 1 then {permissionDecision: "allow"} else {} end)
    )}' <<<"$INPUT"
  echo "[anchor-path] Glob ${raw:-$CWD} $pat -> $MAPPED $GLOB_REST" >&2
}

handle_bash() {
  local cmd token abs
  cmd="$(jq -r '.tool_input.command // empty | strings' <<<"$INPUT")"
  [[ -n "$cmd" ]] || exit 0
  # スキルの手順どおり worktree 側パスを resolve_anchor.sh に渡す呼び出しまで止めないための例外。
  # 他のコマンドとの合わせ技で拒否を逃れられるが、この hook は誤操作の防止網であり、意図的な回避までは防がない。
  [[ "$cmd" == *resolve_anchor.sh* ]] && exit 0
  mentions_any_dir "$cmd" || exit 0
  ra_locate "$CWD" 2>/dev/null || exit 0
  ra_is_anchor && exit 0
  # シェルの構文解析はしない。引用符や演算子で区切った語だけを見るので、変数展開などは見逃す(誤検知より見逃しを許す)。
  while IFS= read -r token; do
    [[ -n "$token" ]] || continue
    mentions_any_dir "$token" || continue
    abs="$(to_absolute "$token" "$CWD")"
    if map_if_target "$abs"; then
      emit_deny "worktree 内の $MATCHED_DIR は読み書きしません。anchor 側のパス $MAPPED を使ってください(resolve_anchor.sh で算出できます)。"
      echo "[anchor-path] Bash を拒否: $token -> $MAPPED" >&2
      exit 0
    fi
  done < <(tr -s " \t\n\"'=;|&()<>\`" '\n' <<<"$cmd")
}

main() {
  parse_args "$@"
  [[ ${#DIRS[@]} -gt 0 ]] || exit 0
  command -v jq >/dev/null 2>&1 || pass "jq がありません。素通しします"
  INPUT="$(cat)"
  local tool
  if ! tool="$(jq -er '.tool_name | strings' <<<"$INPUT" 2>/dev/null)"; then
    pass "入力 JSON を読めません。素通しします"
  fi
  CWD="$(jq -r '.cwd // empty | strings' <<<"$INPUT")"
  [[ -n "$CWD" ]] || CWD="$PWD"
  case "$tool" in
    Read|Edit) DENY_IF_ONLY_IN_WORKTREE=1 handle_path_tool file_path ;;
    Write) DENY_IF_ONLY_IN_WORKTREE=0 handle_path_tool file_path ;;
    Glob) handle_glob ;;
    Grep) DENY_IF_ONLY_IN_WORKTREE=0 handle_path_tool path ;;
    Bash) handle_bash ;;
    *) ;;
  esac
  exit 0
}

main "$@"
