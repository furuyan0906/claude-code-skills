#!/usr/bin/env bash
# pptx を LibreOffice で PDF にし、1 枚 1 PNG(slide-01.png …)を出力先に書き出す。
# 使い方: render_deck.sh <deck.pptx> <出力ディレクトリ> [dpi(既定 110)]
# 注意: 環境に指定フォント(テンプレートプロファイルの font)が無いと代替フォントで描画される。折り返しは PowerPoint で変わる。最終目視はユーザの PowerPoint。
set -euo pipefail
if [[ $# -lt 2 ]]; then
  echo "usage: $0 <deck.pptx> <out_dir> [dpi]" >&2
  exit 2
fi
deck=$1
out=$2
dpi=${3:-110}
command -v soffice >/dev/null || { echo "soffice が PATH にありません" >&2; exit 3; }
command -v pdftoppm >/dev/null || { echo "pdftoppm が PATH にありません" >&2; exit 3; }
mkdir -p "$out"
# 同時に動く LibreOffice と設定を共有しないよう、出力先の下に専用プロファイルを置く
profile="$out/.lo-profile"
mkdir -p "$profile"
soffice -env:UserInstallation="file://$(realpath "$profile")" --headless --convert-to pdf --outdir "$out" "$deck" >/dev/null
pdf="$out/$(basename "${deck%.*}").pdf"
[[ -f "$pdf" ]] || { echo "PDF が生成されませんでした: $pdf" >&2; exit 4; }
pdftoppm -r "$dpi" -png "$pdf" "$out/slide"
ls -1 "$out"/slide-*.png | wc -l | xargs echo "PNG 枚数:"
echo "PDF: $pdf"
