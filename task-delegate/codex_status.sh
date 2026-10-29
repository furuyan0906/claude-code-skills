#!/usr/bin/env bash
# codex_status.sh - run_codex.sh で走らせた Codex の実行状態を 1 画面で見る。
#
# Codex は起動しない。既存のログと .meta を読むだけ。
# 進捗確認でメインの文脈に生ログを入れないための道具。
set -uo pipefail

MAXCMD=3
MAXMSG=5
MAXFILE=5
STALL_SEC=300   # この秒数だけログが伸びていなければ「停滞の疑い」

usage() {
  cat <<'USAGE_EOF'
codex_status.sh - Codex の実行状態を 1 画面(30行以内)で表示する

使い方:
  codex_status.sh [OUT_DIR | LOGFILE | METAFILE]

  引数なし … カレントディレクトリ配下でいちばん新しい codex_*.meta
             (無ければ codex_*.log) を探す。
  OUT_DIR  … そのディレクトリ配下でいちばん新しい codex_*.meta / codex_*.log。
  LOGFILE  … その .log。同名の .meta があれば併せて読む。
  METAFILE … その .meta と、そこに書かれた log= のログ。

出すもの:
  件名 / 状態(RUNNING: pid 生存、FINISHED: exit_code、状態不明) /
  開始からの経過分 / 最終更新(ログ mtime)からの経過秒 /
  実行したコマンド数と直近3件 / 直近の Codex メッセージ 5行 /
  書いた・変更したファイル(diff の b 側、重複除去で最新5件) / 注意

注意欄の判定:
  停滞の疑い       … 終了していないのにログが 300 秒以上伸びていない。
                     (codex の平文ログには行ごとの時刻が無いため、ログの mtime で代用する)
  書き直しループの疑い … 同じファイルへの diff が 3 回以上ある。

Codex は起動しない。書き込みも一切しない。
USAGE_EOF
}

case "${1:-}" in
  --help|-h) usage; exit 0 ;;
esac

ARG="${1:-}"
META=""
LOG=""

newest() {  # newest <dir> <glob-name>
  find "$1" -type f -name "$2" -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -n 1 | cut -d' ' -f2-
}

if [ -z "$ARG" ] || [ -d "$ARG" ]; then
  DIR="${ARG:-.}"
  META="$(newest "$DIR" 'codex_*.meta')"
  [ -n "$META" ] || LOG="$(newest "$DIR" 'codex_*.log')"
elif [ -f "$ARG" ]; then
  case "$ARG" in
    *.meta) META="$ARG" ;;
    *)      LOG="$ARG"; [ -f "${ARG%.log}.meta" ] && META="${ARG%.log}.meta" ;;
  esac
else
  echo "codex_status.sh: エラー: 見つからない: $ARG" >&2; exit 2
fi

meta_val() { [ -n "$META" ] && sed -n "s/^$1=//p" "$META" | tail -n 1; }

if [ -n "$META" ] && [ -z "$LOG" ]; then
  LOG="$(meta_val log)"
fi

if [ -z "$LOG" ] || [ ! -f "$LOG" ]; then
  echo "codex_status.sh: エラー: ログが見つからない (引数: ${ARG:-なし})。" >&2
  echo "  OUT_DIR かログファイルを引数で渡すこと。" >&2
  exit 2
fi

# --- 件名・開始時刻・状態 -------------------------------------------------
SUBJECT="$(meta_val subject)"
START="$(meta_val start_utc)"
EFFORT="$(meta_val effort)"
SANDBOX="$(meta_val sandbox)"
PID="$(meta_val pid)"
EXITCODE="$(meta_val exit_code)"

# .meta が無い(旧版の run_codex.sh で採ったログ)場合はログのヘッダから拾う
[ -n "$SUBJECT" ] || SUBJECT="$(sed -n 's/^件名 *: //p' "$LOG" | head -n 1)"
[ -n "$START" ]   || START="$(sed -n 's/^日時(UTC) *: //p' "$LOG" | head -n 1)"
[ -n "$SANDBOX" ] || SANDBOX="$(sed -n 's/^サンドボックス *: //p' "$LOG" | head -n 1)"
[ -n "$EFFORT" ]  || EFFORT="$(sed -n 's/^推論強度 *: //p' "$LOG" | head -n 1)"
if [ -z "$EXITCODE" ] && grep -q '^=== 終了 ===$' "$LOG"; then
  EXITCODE="$(sed -n 's/^終了コード: //p' "$LOG" | tail -n 1)"
fi

NOTE_META=""
[ -n "$META" ] || NOTE_META="  (.meta 無し: ログのヘッダから読んだ)"

STATE=""
if [ -n "$EXITCODE" ]; then
  STATE="FINISHED (exit_code=$EXITCODE)"
elif [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null \
     && tr '\0' ' ' < "/proc/$PID/cmdline" 2>/dev/null | grep -q codex; then
  STATE="RUNNING (pid=$PID)"
elif [ -n "$PID" ]; then
  STATE="状態不明 (pid=$PID は不在、exit_code 未記録 = 異常終了の疑い)"
else
  STATE="状態不明 (pid も exit_code も無い)"
fi

NOW="$(date +%s)"
stamp_epoch() {  # 20260916T034440Z -> epoch
  local s="$1"
  [ ${#s} -ge 16 ] || return 1
  date -u -d "${s:0:4}-${s:4:2}-${s:6:2} ${s:9:2}:${s:11:2}:${s:13:2}" +%s 2>/dev/null
}
ELAPSED_MIN="不明"
if S_EPOCH="$(stamp_epoch "$START")" && [ -n "$S_EPOCH" ]; then
  ELAPSED_MIN="$(( (NOW - S_EPOCH) / 60 ))"
fi
MTIME="$(stat -c %Y "$LOG")"
IDLE="$(( NOW - MTIME ))"
LOGLINES="$(wc -l < "$LOG")"

# --- ログ本文の解析(ANSI を除去してから) --------------------------------
PARSED="$(
  awk -v maxcmd="$MAXCMD" -v maxmsg="$MAXMSG" -v maxfile="$MAXFILE" '
  {
    gsub(/\033\[[0-9;?]*[a-zA-Z]/, "")     # CSI (色・カーソル)
    gsub(/\033\][^\007]*\007/, "")         # OSC
    gsub(/\033[()][A-Z0-9]/, "")           # 文字集合切替
    gsub(/\r/, "")
    line = $0
    # コマンドは「exec だけの行」の次にくる絶対パス始まりの行
    if (prev == "exec" && substr(line, 1, 1) == "/") {
      nc++; cmd[nc] = line; in_msg = 0
    }
    if (line == "codex") { in_msg = 1; nmsg = 0; delete msg }
    else if (in_msg) {
      if (line == "exec" || line == "user" || line == "tokens used" || substr(line, 1, 4) == "=== ")
        in_msg = 0
      else if (line != "") { nmsg++; if (nmsg <= maxmsg) msg[nmsg] = line }
    }
    if (substr(line, 1, 11) == "diff --git ") {
      start = 1; last = 0
      while ((p = index(substr(line, start), " b/")) > 0) { last = start + p - 1; start = last + 3 }
      if (last > 0) { pth = substr(line, last + 3); nf++; forder[nf] = pth; fcount[pth]++ }
    }
    prev = line
  }
  END {
    print "CMDCOUNT " nc + 0
    s = nc - maxcmd + 1; if (s < 1) s = 1
    for (i = s; i <= nc; i++) print "CMD " cmd[i]
    for (i = 1; i <= nmsg && i <= maxmsg; i++) print "MSG " msg[i]
    shown = 0
    for (i = nf; i >= 1 && shown < maxfile; i--) {
      p = forder[i]
      if (!(p in seen)) { seen[p] = 1; shown++; print "FILE " fcount[p] " " p }
    }
    for (p in fcount) if (fcount[p] >= 3) print "LOOP " fcount[p] " " p
  }' "$LOG"
)"

sec() { printf '%s\n' "$PARSED" | sed -n "s/^$1 //p"; }
CMDCOUNT="$(sec CMDCOUNT | head -n 1)"

# 先頭を表示幅 N 桁で切る(全角は 2 桁として数える。日本語を途中で割らない)
clip() {
  awk -v n="${1:-120}" '{
    w = 0; out = ""
    for (i = 1; i <= length($0); i++) {
      c = substr($0, i, 1)
      cw = (c ~ /[\x20-\x7e]/) ? 1 : 2
      if (w + cw > n - 1) { print out "…"; next }
      out = out c; w += cw
    }
    print $0
  }'
}
# 長いパスは末尾を残す(ファイル名側のほうが情報量が多い)
cliptail() {
  awk -v n="${1:-90}" '{
    if (length($0) <= n) { print; next }
    print "…" substr($0, length($0) - n + 2)
  }'
}

# --- 表示 ----------------------------------------------------------------
{
echo "件名     : ${SUBJECT:-(不明)}   [sandbox=${SANDBOX:-?} effort=${EFFORT:-?}]"
echo "状態     : ${STATE}${NOTE_META}"
echo "開始     : ${START:-(不明)}  (経過 ${ELAPSED_MIN} 分)"
echo "最終更新 : ${IDLE} 秒前  (ログ ${LOGLINES} 行)"
echo "ログ     : ${LOG}"
echo "コマンド : ${CMDCOUNT:-0} 件 / 直近 ${MAXCMD} 件:"
sec CMD | clip 120 | sed 's/^/  - /'
echo "直近の Codex メッセージ (${MAXMSG}行まで):"
MSGS="$(sec MSG | clip 120 | sed 's/^/  | /')"
[ -n "$MSGS" ] && printf '%s\n' "$MSGS" || echo "  | (なし)"
echo "書いた/変更したファイル (最新 ${MAXFILE} 件、diff 回数):"
FILES="$(sec FILE | awk '{n=$1; $1=""; sub(/^ /,"")} {print n"\t"$0}' \
          | while IFS=$'\t' read -r n f; do printf '  - %s  (diff %s 回)\n' "$(printf '%s' "$f" | cliptail 90)" "$n"; done)"
[ -n "$FILES" ] && printf '%s\n' "$FILES" || echo "  - (なし)"
echo "注意:"
WARN=0
if [ -z "$EXITCODE" ] && [ "$IDLE" -ge "$STALL_SEC" ]; then
  echo "  ! 停滞の疑い: ログが ${IDLE} 秒(${STALL_SEC}秒超)伸びていない。直近のコマンドを確認する。"
  WARN=1
fi
LOOPS="$(sec LOOP | sort -rn | head -n 2)"
if [ -n "$LOOPS" ]; then
  printf '%s\n' "$LOOPS" | while read -r n f; do
    printf '  ! 書き直しループの疑い: %s に diff %s 回\n' "$(printf '%s' "$f" | cliptail 70)" "$n"
  done
  WARN=1
fi
[ "$WARN" -eq 0 ] && echo "  (なし)"
} | head -n 30

exit 0
