#!/usr/bin/env python3
"""slide-deck の機械検査。pptx を社内テンプレートと突き合わせ、Markdown の表で出力する。

使い方:
    python3 check_deck.py <deck.pptx> <template.pptx> --font <フォント名> \
        [--section-layout <区切りレイアウト名の接頭辞>] [--text-layout <文字中心レイアウト名の接頭辞>] \
        [--lead-pt 20] [--main 3-19] [--author <作成者名>]

テンプレート固有の値(フォント名、レイアウト名、1 文の pt)は引数で渡す。既定値を持つのは --lead-pt(20)だけ。

検査項目(DECK_GUIDELINES.md §7 と対応):
  1. 枚数と各枚のレイアウト・題
  2. 本編各枚: --lead-pt の 1 文の有無、画像・グループ・その他図形の数
     (--section-layout の枚は検査しない。--text-layout の枚は絵なしでよい。未指定なら区別しない)
  3. 自生成文字(スライド+ノート)の全 a:t について、祖先 a:r/a:fld の rPr に latin=ea=指定フォントの明示があるか
  4. 各枚の最小 pt(sz 明示のある run のみ。sz 無しの run 数も出す)
  5. 図形の下端がフッタ帯の上端(レイアウトの ©・ページ番号の top の最小値)を超えていないか
  6. テンプレート由来パート(レイアウト・マスター・notesMaster・handoutMaster・theme2 以降)が原本と C14N 同一か。
     theme1 は差分行数
  7. 表紙に作成者欄の文字があるか

合格・不合格の判定は出すが、終了コードは常に 0(検査は前提条件であり品質の判定ではない)。
依存: python-pptx(同梱の lxml を使う)と標準ライブラリのみ。
"""
import argparse
import difflib
import re
import sys
import zipfile

from lxml import etree
from pptx import Presentation
from pptx.enum.shapes import MSO_SHAPE_TYPE

A = "http://schemas.openxmlformats.org/drawingml/2006/main"
NS = {"a": A}
EMU_PT = 12700


def pt(v):
    return round(v / EMU_PT, 1) if v is not None else None


def parse_range(spec, n):
    if not spec:
        return None
    a, _, b = spec.partition("-")
    return set(range(int(a), int(b or a) + 1)) & set(range(1, n + 1))


def infer_main(prs):
    """表紙(1)の次から、題に Appendix を含む最初の枚の手前まで。End レイアウトは除く。"""
    out = set()
    for i, s in enumerate(prs.slides, 1):
        title = s.shapes.title.text_frame.text if s.shapes.title is not None else ""
        if "Appendix" in title:
            break
        if i == 1 or s.slide_layout.name.startswith("End"):
            continue
        out.add(i)
    return out


def footer_top(layout, slide_h):
    """レイアウト上で下端 15% に置かれた図形(©・ページ番号)の top の最小値。無ければ None。"""
    tops = [sh.top for sh in layout.shapes if sh.top is not None and sh.top >= slide_h * 0.85]
    return min(tops) if tops else None


def run_size_list(shape):
    """(sz または None, text) を図形(グループ・表を含む)から集める。"""
    out = []
    el = shape._element
    for r in el.iter("{%s}r" % A, "{%s}fld" % A):
        t = r.find("a:t", NS)
        if t is None or not (t.text or "").strip():
            continue
        rpr = r.find("a:rPr", NS)
        sz = rpr.get("sz") if rpr is not None else None
        out.append((int(sz) if sz else None, t.text))
    return out


def font_violations(root, font):
    """root 以下の全 a:t について、祖先 a:r/a:fld の rPr に latin=ea=font の明示が無いものを数える。"""
    total = bad = 0
    samples = []
    for t in root.iter("{%s}t" % A):
        parent = t.getparent()
        if parent.tag not in ("{%s}r" % A, "{%s}fld" % A):
            continue
        if not (t.text or "").strip():
            continue
        total += 1
        rpr = parent.find("a:rPr", NS)
        ok = False
        if rpr is not None:
            la, ea = rpr.find("a:latin", NS), rpr.find("a:ea", NS)
            ok = (la is not None and la.get("typeface") == font and ea is not None and ea.get("typeface") == font)
        if not ok:
            bad += 1
            if len(samples) < 2:
                samples.append(t.text[:16])
    return total, bad, samples


def c14n(data):
    root = etree.fromstring(data)
    return etree.tostring(root, method="c14n")


def template_parts(names):
    pat = re.compile(r"^ppt/(slideLayouts/slideLayout\d+\.xml|slideMasters/slideMaster\d+\.xml|"
                     r"notesMasters/notesMaster\d+\.xml|handoutMasters/handoutMaster\d+\.xml|theme/theme\d+\.xml)$")
    return sorted((n for n in names if pat.match(n)), key=lambda s: (re.sub(r"\d+", "", s), int(re.findall(r"\d+", s)[-1])))


def compare_parts(deck_path, tmpl_path):
    rows = []
    with zipfile.ZipFile(deck_path) as zd, zipfile.ZipFile(tmpl_path) as zt:
        dn, tn = set(zd.namelist()), set(zt.namelist())
        for name in template_parts(dn | tn):
            if name not in tn:
                rows.append((name, "テンプレートに無い", "-"))
                continue
            if name not in dn:
                rows.append((name, "資料に無い", "-"))
                continue
            a, b = c14n(zt.read(name)), c14n(zd.read(name))
            if a == b:
                rows.append((name, "同一", "0"))
                continue
            la = a.decode("utf-8").replace("><", ">\n<").splitlines()
            lb = b.decode("utf-8").replace("><", ">\n<").splitlines()
            n = sum(1 for d in difflib.ndiff(la, lb) if d[:1] in "+-")
            rows.append((name, "相違", str(n)))
    return rows


def md_table(header, rows):
    print("| " + " | ".join(header) + " |")
    print("|" + "---|" * len(header))
    for r in rows:
        print("| " + " | ".join(str(c).replace("|", "/").replace("\n", " ") for c in r) + " |")
    print()


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("deck")
    ap.add_argument("template")
    ap.add_argument("--main", help="本編の枚番号範囲(例: 3-19)。省略時は表紙の次から Appendix の手前まで")
    ap.add_argument("--author", default=None, help="表紙で探す作成者名。省略時は作成者欄が空でないかだけを見る")
    ap.add_argument("--font", required=True, help="自生成文字に明示されているべきフォント名(テンプレートプロファイルの font)")
    ap.add_argument("--section-layout", default=None, help="区切りの枚のレイアウト名の接頭辞。未指定なら区切りも本編の形を検査する")
    ap.add_argument("--text-layout", default=None, help="文字中心の枚のレイアウト名の接頭辞。未指定なら絵なしを不合格にする")
    ap.add_argument("--lead-pt", type=float, default=20, help="題直下の 1 文の pt(既定 20)")
    args = ap.parse_args()
    sz_lead = int(round(args.lead_pt * 100))  # a:rPr@sz は 1/100 pt

    prs = Presentation(args.deck)
    n = len(prs.slides)
    W, H = prs.slide_width, prs.slide_height
    main_set = parse_range(args.main, n) if args.main else infer_main(prs)

    print(f"# check_deck: {args.deck}\n")
    print(f"- テンプレート: {args.template}")
    print(f"- 枚数: {n} / スライド寸法: {pt(W)} x {pt(H)} pt / 本編: {sorted(main_set)}\n")

    # 1. 各枚
    print("## 1. 各枚のレイアウトと題\n")
    rows = []
    for i, s in enumerate(prs.slides, 1):
        t = s.shapes.title
        title = t.text_frame.text.replace("\n", " / ") if t is not None else ""
        tsz = sorted({sz for sz, _ in run_size_list(t)} - {None}) if t is not None else []
        rows.append((i, s.slide_layout.name, title[:40], ",".join(str(x / 100) for x in tsz) or "-",
                     "本編" if i in main_set else ""))
    md_table(["#", "レイアウト", "題", "題 pt", "区分"], rows)

    # 2〜5. 本編の形・フォント・最小 pt・フッタ
    print(f"## 2. 本編の形({args.lead_pt:g}pt の 1 文と絵)/ 3. フォント明示 / 4. 最小 pt / 5. フッタ帯\n")
    if not args.section_layout or not args.text_layout:
        print("- 注: --section-layout / --text-layout が未指定のため、区切り・文字中心の枚を本編と区別しない\n")
    rows = []
    tot_t = tot_bad = 0
    footer_bad = []
    min_all = None
    for i, s in enumerate(prs.slides, 1):
        title_el = s.shapes.title._element if s.shapes.title is not None else None
        lead = pics = grps = others = 0
        sizes = []
        nosz = 0
        fy = footer_top(s.slide_layout, H)
        over = []
        for sh in s.shapes:
            rs = run_size_list(sh)
            sizes += [sz for sz, _ in rs if sz]
            nosz += sum(1 for sz, _ in rs if sz is None)
            if sh._element is title_el:
                continue
            if any(sz == sz_lead for sz, _ in rs) and not sh.is_placeholder:
                lead += 1
            elif sh.shape_type == MSO_SHAPE_TYPE.PICTURE:
                pics += 1
            elif sh.shape_type == MSO_SHAPE_TYPE.GROUP:
                grps += 1
            else:
                others += 1
            if fy is not None and sh.top is not None and sh.height is not None and sh.top + sh.height > fy:
                over.append(f"{sh.name}(下端 {pt(sh.top + sh.height)})")
        t1, b1, smp = font_violations(s._element, args.font)
        t2 = b2 = 0
        if s.has_notes_slide:
            t2, b2, smp2 = font_violations(s.notes_slide._element, args.font)
            smp += smp2
        tot_t += t1 + t2
        tot_bad += b1 + b2
        mn = min(sizes) / 100 if sizes else None
        if mn is not None and i in main_set:
            min_all = mn if min_all is None else min(min_all, mn)
        if over:
            footer_bad.append((i, pt(fy), "; ".join(over)))
        shape_ok = ""
        lname = s.slide_layout.name
        is_section = bool(args.section_layout) and lname.startswith(args.section_layout)
        is_text = bool(args.text_layout) and lname.startswith(args.text_layout)
        if i in main_set and not is_section:
            if lead != 1:
                shape_ok = "1 文なし" if lead == 0 else f"1 文が {lead} 個"
            elif pics + grps + others == 0 and not is_text:
                shape_ok = "絵なし"
            else:
                shape_ok = "OK"
        rows.append((i, "本編" if i in main_set else "", lead, pics, grps, others, shape_ok,
                     f"{b1 + b2}/{t1 + t2}" + (f" 例:{smp[0]!r}" if smp else ""),
                     mn if mn is not None else "-", nosz, len(over)))
    md_table(["#", "区分", f"{args.lead_pt:g}pt の文", "画像", "グループ", "その他図形", "本編の形",
              "フォント違反/全 a:t", "最小 pt", "sz 無し run", "フッタ越え"], rows)
    print(f"- フォント明示({args.font}, latin と ea): 違反 {tot_bad} / 全 {tot_t} 個の a:t\n"
          f"- 本編の最小 pt: {min_all}\n")
    if footer_bad:
        print("フッタ帯の上端を越える図形:\n")
        md_table(["#", "フッタ上端 pt", "図形(下端 pt)"], footer_bad)
    else:
        print("- フッタ帯の上端を越える図形: なし\n")

    # 6. テンプレート由来パート
    print("## 6. テンプレート由来パートの C14N 比較\n")
    prow = compare_parts(args.deck, args.template)
    md_table(["パート", "結果", "差分行数"], prow)
    non_theme1 = [r for r in prow if not r[0].endswith("theme/theme1.xml")]
    same = all(r[1] == "同一" for r in non_theme1)
    print(f"- theme1 以外のテンプレート由来パート: {'全て同一' if same else '相違あり'}"
          f"({sum(r[1] == '同一' for r in non_theme1)}/{len(non_theme1)})\n")

    # 7. 表紙の作成者欄
    print("## 7. 表紙の作成者欄\n")
    cover = prs.slides[0]
    body = [sh for sh in cover.placeholders if sh.placeholder_format.idx != 0]
    texts = [sh.text_frame.text for sh in body if sh.has_text_frame]
    first = next((t.splitlines()[0] for t in texts if t.strip()), "")
    if args.author:
        ok = any(args.author in t for t in texts)
        print(f"- 作成者 {args.author!r}: {'あり' if ok else 'なし'}(1 行目: {first!r})\n")
    else:
        print(f"- 作成者欄の 1 行目: {first!r} → {'あり' if first.strip() else 'なし'}"
              "(表紙が表紙レイアウトでない資料では意味を持たない)\n")

    print("## まとめ\n")
    print(f"- テンプレート由来パート同一(theme1 除く): {'はい' if same else 'いいえ'}")
    print(f"- フォント違反: {tot_bad}")
    print(f"- 本編の最小 pt: {min_all}")
    print(f"- フッタ越えのある枚: {[r[0] for r in footer_bad]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
