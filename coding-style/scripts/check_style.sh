#!/usr/bin/env bash
# coding-style §4 の機械検出。読み取り専用。引数に検査する .hpp/.cpp を渡す。
# 出力: 規則番号 | file:line | 原文。判定(違反/例外)と修正案は検品者が人手で付ける。
# 検出は grep ベースの簡易版であり、誤検出と見逃しがある(§4 の注記を参照)。
# リポジトリ固有の形(ガードの正規表現、禁止する出力関数)はスタイルプロファイルから引数で渡す。
# 渡されなかった規則は "skip | <規則> | <理由>" を 1 行出して飛ばす。
set -u

usage() {
    cat >&2 <<'USAGE'
usage: check_style.sh [options] FILE...
  --guard-regex RE        インクルードガードの形(例 '^#ifndef H__[A-Z0-9_]+__H$')。指定時に 3.1-guard / 3.1-pragma を検出
  --no-print RE           本番で禁止する出力の正規表現(例 'f?printf|std::cout|std::cerr')。指定時に 3.6-print を検出
  --allow-line-comments   本体内の // コメントを許す(2.2-// を検出しない)
  --test-pattern GLOB     テストファイルと見なすパス(既定 '*/test/*')。2.2-// と 3.6-print の対象外になる
USAGE
    exit 2
}

GUARD_RE=""; NOPRINT_RE=""; ALLOW_LINE=0; TEST_PATTERN='*/test/*'
while [ $# -gt 0 ]; do
    case "$1" in
        --guard-regex) [ $# -ge 2 ] || usage; GUARD_RE=$2; shift 2;;
        --no-print) [ $# -ge 2 ] || usage; NOPRINT_RE=$2; shift 2;;
        --allow-line-comments) ALLOW_LINE=1; shift;;
        --test-pattern) [ $# -ge 2 ] || usage; TEST_PATTERN=$2; shift 2;;
        -h|--help) usage;;
        --) shift; break;;
        -*) echo "unknown option: $1" >&2; usage;;
        *) break;;
    esac
done
[ $# -ge 1 ] || usage
command -v gawk >/dev/null 2>&1 || { echo "gawk が無い。GNU awk を入れること" >&2; exit 3; }

[ -n "$GUARD_RE" ] || echo "skip | 3.1-guard,3.1-pragma | --guard-regex 未指定"
[ -n "$NOPRINT_RE" ] || echo "skip | 3.6-print | --no-print 未指定"
[ $ALLOW_LINE -eq 0 ] || echo "skip | 2.2-// | --allow-line-comments"

emit() { # $1=rule, stdin = "file:line:text"
    while IFS= read -r l; do
        f=${l%%:*}; rest=${l#*:}; n=${rest%%:*}; t=${rest#*:}
        t=$(printf '%s' "$t" | sed -E 's/^[[:space:]]+//' | gawk '{print substr($0,1,100)}')
        printf '%s | %s:%s | %s\n' "$1" "$f" "$n" "$t"
    done
}

for f in "$@"; do
    [ -f "$f" ] || { echo "skip(not found): $f" >&2; continue; }
    is_test=0; case "$f" in $TEST_PATTERN) is_test=1;; esac

    # 2.2 本体内の // コメント(test は除く。URL の :// と #endif // は除く)
    if [ $is_test -eq 0 ] && [ $ALLOW_LINE -eq 0 ]; then
        grep -nE '(^|[^:"])//' "$f" | grep -vE '"[^"]*//[^"]*"|^[0-9]+:#endif //' | sed "s|^|$f:|" | emit "2.2-//"
    fi

    # 2.2 本体内 /** @note */ の列挙(.cpp で 8 スペース以上字下げされたブロック)。a/b は人手判定
    case "$f" in *.cpp)
        gawk -v F="$f" '
            /^ {8,}\/\*\*/ { inb=1; start=NR; buf=""; next }
            inb && /\*\// { inb=0; if (buf ~ /@note/) { gsub(/[[:space:]]+/, " ", buf); sub(/^ /, "", buf); printf "2.2-note | %s:%d | %s\n", F, start, substr(buf,1,100) } next }
            inb { l=$0; sub(/^[[:space:]]*\*[[:space:]]?/, "", l); buf = buf " " l }
        ' "$f";;
    esac

    # 2.1 @brief に括弧、または句点が 2 つ以上
    grep -nE '@brief' "$f" | awk -F: '{
        t=$0; sub(/^[0-9]+:/, "", t);
        b=t; sub(/.*@brief[[:space:]]*/, "", b);
        n=gsub(/。|\. /, "&", b); if (b ~ /\.$/) n++;
        if (b ~ /[()（）]/ || n >= 2) print $1 ":" t }' | sed "s|^|$f:|" | emit "2.1-brief"

    # 2.1 @param の方向表記の誤り
    grep -nE '\[in/out\]|\[int\]|@paramp|@param [^\[]' "$f" | sed "s|^|$f:|" | emit "2.1-param"

    # 3.1 インクルードガードと #pragma once(--guard-regex 指定時)
    if [ -n "$GUARD_RE" ]; then
        case "$f" in *.hpp|*.h)
            if ! grep -qE "$GUARD_RE" "$f"; then
                printf '3.1-guard | %s:1 | ガードが %s に合わない\n' "$f" "$GUARD_RE"; fi
            grep -nE '^#pragma once' "$f" | sed "s|^|$f:|" | emit "3.1-pragma";;
        esac
    fi

    # 3.5 using namespace / NULL / C 形式キャスト(簡易。誤検出あり)
    grep -nE '^\s*using namespace' "$f" | sed "s|^|$f:|" | emit "3.5-using"
    grep -nE '\bNULL\b' "$f" | sed "s|^|$f:|" | emit "3.5-NULL"
    grep -nE '\((const )?(unsigned |signed )?(void|char|int|long|short|float|double|bool|size_t|std::u?int[0-9]+_t|u?int[0-9]+_t)( ?\*+)?\)\s*[A-Za-z0-9_(]' "$f" \
        | grep -vE '\(void\)\s*$|\w\s*\((void|const)' | sed "s|^|$f:|" | emit "3.5-ccast"

    # 3.6 禁止する出力(本番のみ。--no-print 指定時)
    if [ $is_test -eq 0 ] && [ -n "$NOPRINT_RE" ]; then
        grep -nE "(^|[^A-Za-z_])(${NOPRINT_RE})\b" "$f" | sed "s|^|$f:|" | emit "3.6-print"
    fi

    # 2.1 本体内 TODO(// TODO)
    grep -nE '//.*TODO' "$f" | sed "s|^|$f:|" | emit "2.1-todo"
done
