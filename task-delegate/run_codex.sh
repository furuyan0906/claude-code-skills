#!/usr/bin/env bash
# run_codex.sh - OpenAI Codex CLI を非対話で実行し、生ログをファイルに保存する。
#
# task-delegate スキルの実行部。Opus サブエージェントがこれを叩き、
# 標準出力に出る「ログパス / 終了コード / ログ末尾40行」だけを見て要約を作る。
# 生ログ全文はログファイルに残り、呼び出し側の文脈には入らない。
#
# 実行中の様子は codex_status.sh(同ディレクトリ)で見る。生ログは読まない。
set -euo pipefail

CODEX_BIN="${CODEX_BIN:-$(command -v codex || true)}"

OUT_DIR=""
SUBJECT=""
CWD="$PWD"
SANDBOX="workspace-write"
RESUME=0
MODEL=""
EFFORT="medium"
PROMPT_FILE=""
TAIL_LINES=40

usage() {
  cat <<'USAGE_EOF'
run_codex.sh - OpenAI Codex CLI (codex exec) を非対話で実行し、生ログを保存する

使い方:
  run_codex.sh --out-dir DIR --subject NAME [オプション] < prompt.txt
  run_codex.sh --out-dir DIR --subject NAME --prompt-file FILE [オプション]

必須:
  --out-dir DIR      生ログの保存先ディレクトリ。無ければ作成する。
                     既定値は持たない。呼び出し側のタスク仕様が指定した値を渡すこと。
  --subject NAME     件名。ログファイル名に使う(英小文字とハイフン推奨)。

任意:
  --cwd DIR          Codex の作業ディレクトリ (既定: カレントディレクトリ)
  --sandbox MODE     read-only | workspace-write | danger-full-access
                     (既定: workspace-write)
                     danger-full-access は kubectl 等のクラスタ操作やネットワークが
                     要るときだけ、メインセッションが明示したときに使う。
  --effort LEVEL     推論強度 low | medium | high (既定: medium)
                     codex exec に -c model_reasoning_effort="LEVEL" で渡す。
                     ~/.codex/config.toml の model_reasoning_effort を上書きする。
                     使い分け:
                       medium … 文書起草、集計、ログ解析、決まった手順の実行。既定。
                       high   … 設計を伴う実装(方式を選ぶ、既存構造を組み替える)だけ。
                       low    … 単純な置換、機械的な整形。
                     high は所要時間と費用が跳ね上がるので、理由なく上げない。
  --resume           新規セッションではなく `codex exec resume --last` で
                     直前の Codex セッションに追加指示する。
  --model MODEL      Codex に使わせるモデル (codex exec -m 相当)
  --prompt-file FILE プロンプトをこのファイルから読む (省略時は標準入力)
  --tail-lines N     標準出力に出すログ末尾の行数 (既定: 40)
  --check            codex が使えるかだけを調べる。他の引数は無視する。
                     見つかれば絶対パスを標準出力に出して終了コード 0、
                     無ければ "codex not found" を標準エラーに出して終了コード 127。
  --help             このヘルプ

ログ:
  OUT_DIR/codex_<UTC時刻>_<subject>.log に codex の標準出力+標準エラーを全文保存する。
  形式は JSONL ではない (--json は使わない)。

実行状態ファイル (.meta):
  OUT_DIR/codex_<UTC時刻>_<subject>.meta を起動時に書く。key=value 形式。
    subject= start_utc= cwd= sandbox= effort= model= resume= log= pid=
  終了時に end_utc= と exit_code= を追記する。
  pid= は codex 本体の PID (tee のパイプ内で exec した子の PID)。
  進捗の確認は、生ログを読まずに:
    ~/.claude/skills/task-delegate/codex_status.sh OUT_DIR

codex exec に渡すオプション (codex-cli 0.154.0 で実在を確認済み):
  新規: codex exec -c approval_policy="never" -c model_reasoning_effort="LEVEL" \
          -s MODE -C CWD --skip-git-repo-check [-m MODEL] -
  再開: codex exec resume --last -c approval_policy="never" \
          -c model_reasoning_effort="LEVEL" -c sandbox_mode="MODE" \
          --skip-git-repo-check [-m MODEL] -
  注意: `codex exec` には -a / --ask-for-approval は存在しない (トップレベルの codex のみ)。
        非対話で承認待ちにしないためには -c approval_policy="never" を使う。
        `codex exec resume` には -s/--sandbox と -C/--cd が存在しないため、
        サンドボックスは -c sandbox_mode= で渡し、作業ディレクトリは cd で合わせる。

プロンプト:
  本文はそのまま Codex に渡す(ヘッダは付けない)。SKILL.md の「タスク仕様の型」に従い、
  呼び出し側が先頭に「# 実行条件(委譲元からの共通指示)」の節を含めること。

終了コード:
  codex の終了コードをそのまま返す。
  codex が見つからなければ (通常・--resume とも) 127。引数の誤りは 2。
USAGE_EOF
}

die() { echo "run_codex.sh: エラー: $*" >&2; exit 2; }

# 127 は「codex が無い」専用。呼び出し側はこれを見て Opus 経路へ切り替える。
codex_missing() {
  echo "codex not found: ${CODEX_BIN:-(PATH 上に無し)} (環境変数 CODEX_BIN で上書き可)" >&2
  exit 127
}
codex_usable() { [ -n "$CODEX_BIN" ] && [ -x "$CODEX_BIN" ]; }

# --check は他の引数より先に見る (他の引数は無視する)
for _arg in "$@"; do
  if [ "$_arg" = "--check" ]; then
    codex_usable || codex_missing
    printf '%s\n' "$CODEX_BIN"
    exit 0
  fi
done

while [ $# -gt 0 ]; do
  case "$1" in
    --out-dir)      [ $# -ge 2 ] || die "--out-dir に値がない"; OUT_DIR="$2"; shift 2 ;;
    --subject)      [ $# -ge 2 ] || die "--subject に値がない"; SUBJECT="$2"; shift 2 ;;
    --cwd)          [ $# -ge 2 ] || die "--cwd に値がない"; CWD="$2"; shift 2 ;;
    --sandbox)      [ $# -ge 2 ] || die "--sandbox に値がない"; SANDBOX="$2"; shift 2 ;;
    --effort)       [ $# -ge 2 ] || die "--effort に値がない"; EFFORT="$2"; shift 2 ;;
    --model)        [ $# -ge 2 ] || die "--model に値がない"; MODEL="$2"; shift 2 ;;
    --prompt-file)  [ $# -ge 2 ] || die "--prompt-file が無い"; PROMPT_FILE="$2"; shift 2 ;;
    --tail-lines)   [ $# -ge 2 ] || die "--tail-lines に値がない"; TAIL_LINES="$2"; shift 2 ;;
    --resume)       RESUME=1; shift ;;
    --help|-h)      usage; exit 0 ;;
    *)              die "不明な引数: $1 (--help を参照)" ;;
  esac
done

if [ -z "$OUT_DIR" ]; then
  die "--out-dir が指定されていない。既定値は持たない。出力先は呼び出し側のタスク仕様で指定せよ。"
fi
if [ -z "$SUBJECT" ]; then
  die "--subject が指定されていない (ログファイル名に使う)。"
fi
case "$SANDBOX" in
  read-only|workspace-write|danger-full-access) ;;
  *) die "--sandbox の値が不正: $SANDBOX (read-only|workspace-write|danger-full-access)" ;;
esac
case "$EFFORT" in
  low|medium|high) ;;
  *) die "--effort の値が不正: $EFFORT (low|medium|high)" ;;
esac
[ -d "$CWD" ] || die "--cwd のディレクトリが無い: $CWD"
codex_usable || codex_missing

# プロンプト本文を読む
RAW_PROMPT=""
if [ -n "$PROMPT_FILE" ]; then
  [ -f "$PROMPT_FILE" ] || die "--prompt-file が無い: $PROMPT_FILE"
  RAW_PROMPT="$(cat -- "$PROMPT_FILE")"
else
  if [ -t 0 ]; then
    die "プロンプトがない。--prompt-file FILE を渡すか、標準入力から流し込むこと。"
  fi
  RAW_PROMPT="$(cat)"
fi
[ -n "${RAW_PROMPT//[[:space:]]/}" ] || die "プロンプトが空。"

mkdir -p -- "$OUT_DIR"
OUT_DIR_ABS="$(cd -- "$OUT_DIR" && pwd)"
CWD_ABS="$(cd -- "$CWD" && pwd)"

SAFE_SUBJECT="$(printf '%s' "$SUBJECT" | tr -c 'A-Za-z0-9._-' '-')"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOG="$OUT_DIR_ABS/codex_${STAMP}_${SAFE_SUBJECT}.log"
META="$OUT_DIR_ABS/codex_${STAMP}_${SAFE_SUBJECT}.meta"

# タスク本文。共通ヘッダは付けない(SKILL.md の「タスク仕様の型」に従い、呼び出し側が含める)
PROMPT_TMP="$(mktemp)"
trap 'rm -f -- "$PROMPT_TMP"' EXIT
printf '%s\n' "$RAW_PROMPT" > "$PROMPT_TMP"

# codex exec のコマンドを組み立てる
CMD=("$CODEX_BIN" exec)
if [ "$RESUME" -eq 1 ]; then
  # resume には -s/--sandbox も -C/--cd も無いため、config 上書きと cd で合わせる
  CMD+=(resume --last)
  CMD+=(-c "approval_policy=\"never\"")
  CMD+=(-c "model_reasoning_effort=\"$EFFORT\"")
  CMD+=(-c "sandbox_mode=\"$SANDBOX\"")
else
  CMD+=(-c "approval_policy=\"never\"")
  CMD+=(-c "model_reasoning_effort=\"$EFFORT\"")
  CMD+=(-s "$SANDBOX")
  CMD+=(-C "$CWD_ABS")
fi
CMD+=(--skip-git-repo-check)
[ -n "$MODEL" ] && CMD+=(-m "$MODEL")
CMD+=(-)   # プロンプトは標準入力から読ませる

{
  echo "=== run_codex.sh ==="
  echo "日時(UTC)      : $STAMP"
  echo "件名           : $SUBJECT"
  echo "作業ディレクトリ: $CWD_ABS"
  echo "サンドボックス  : $SANDBOX"
  echo "推論強度        : $EFFORT"
  echo "再開(resume)   : $([ "$RESUME" -eq 1 ] && echo yes || echo no)"
  echo "モデル         : ${MODEL:-(既定)}"
  echo "コマンド       : ${CMD[*]}"
  echo "=== プロンプト ==="
  cat -- "$PROMPT_TMP"
  echo "=== codex 出力 ==="
} > "$LOG"

# 実行状態ファイル。codex_status.sh がこれを読む。
{
  echo "subject=$SUBJECT"
  echo "start_utc=$STAMP"
  echo "cwd=$CWD_ABS"
  echo "sandbox=$SANDBOX"
  echo "effort=$EFFORT"
  echo "model=${MODEL:-(既定)}"
  echo "resume=$([ "$RESUME" -eq 1 ] && echo yes || echo no)"
  echo "log=$LOG"
} > "$META"

set +e
# pid= は codex 本体の PID。tee のパイプ内なので $! では取れない。
# サブシェル自身の PID ($BASHPID) を meta に書いてから exec で codex に置き換え、
# サブシェルのプロセスをそのまま codex にすることで一致させる。
(
  printf 'pid=%s\n' "$BASHPID" >> "$META"
  cd "$CWD_ABS" || exit 127
  exec "${CMD[@]}" < "$PROMPT_TMP" 2>&1
) | tee -a "$LOG"
RC="${PIPESTATUS[0]}"
set -e

END_STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
{
  echo "end_utc=$END_STAMP"
  echo "exit_code=$RC"
} >> "$META"

{
  echo "=== 終了 ==="
  echo "終了コード: $RC"
} >> "$LOG"

echo
echo "================================================================"
echo "ログパス  : $LOG"
echo "状態ファイル: $META"
echo "終了コード: $RC"
echo "ログ末尾 ${TAIL_LINES} 行:"
echo "----------------------------------------------------------------"
tail -n "$TAIL_LINES" -- "$LOG"
echo "================================================================"

exit "$RC"
