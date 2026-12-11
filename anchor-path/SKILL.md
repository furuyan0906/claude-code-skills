---
name: anchor-path
description: git worktree で作業中に、ブランチに縛られない文書やそれに類するファイル(例: docs/claude 配下)を読み書き・検索・委譲するとき、置き場の絶対パスを anchor(オリジナルの checkout)側で算出し、それを強制する PreToolUse hook の挙動を知るために使う。
---

# anchor-path

worktree はブランチごとに作業ツリーを分ける。ブランチに縛られない文書まで worktree 側に書くと、置き場が worktree の数だけ散らばる。
本スキルは、その種の文書の読み書きを常にオリジナルの checkout 側へ向けるためのパスの算出スクリプトと hook を持つ。

## 1. 規則

- **対象パスが worktree の中にあるときだけ、anchor 側の同じ相対位置に置き換える。anchor の中、git の外、対象外のパスは何もしない。**
- anchor = `git worktree list --porcelain` の先頭の作業ツリー(オリジナルの checkout)。worktree の中で引いても先頭は常にオリジナル。
- 対象パス = リポジトリのトップレベルからの相対パスが、指定した区切り(例: `docs/claude`)を**パスの区切り単位で**含むもの。
  - 対象: `docs/claude/x.md`、`a/b/docs/claude/x.md`
  - 対象外: `docs/claude2/x.md`、`mydocs/claude/x.md`
- **Edit/Write は hook に頼らず、先に `resolve_anchor.sh` で anchor 側の絶対パスを出してそれを渡す。** anchor 側にだけあるファイルは、Edit の存在確認が hook より先に走るため hook では救えない。Edit が `File does not exist` で落ちたら、別のパスを当てずに `resolve_anchor.sh` を引く(develop/feature の運用では、anchor 側にだけある場面は少ない)。

## 2. パスの算出: `scripts/resolve_anchor.sh`

- 呼び方: `bash ~/.claude/skills/anchor-path/scripts/resolve_anchor.sh [PATH]`(PATH 省略時は cwd。相対でも絶対でもよい)
- 出力: 標準出力に絶対パス 1 行
  - worktree の中 → anchor 側の同じ相対位置
  - anchor の中 → PATH 自身の絶対パス
  - git の外、bare リポジトリ → 標準エラーに理由、exit 1
- 存在しないパスも算出できる(新規作成の置き場を決める用途)。実在する最も近い祖先で git を引く。
- 例(worktree が `/w/proj-feature`、anchor が `/w/proj` のとき):
  - `resolve_anchor.sh /w/proj-feature/docs/claude/memo.md` → `/w/proj/docs/claude/memo.md`
  - `cd /w/proj-feature/sub && resolve_anchor.sh docs/claude` → `/w/proj/sub/docs/claude`
- 副作用は無い。対象パスかどうか(区切りを含むか)は判定しない。判定は hook が行う。

## 3. 委譲するとき

- 指示書には**算出した anchor 側の絶対パス**を書く。worktree 側のパスや相対パスは書かない。
- サブエージェントにも同じ hook が効く。ただし Grep で `path` を省略すると cwd(worktree 側)を探すので、hook は効かない。Glob は `path` を省略しても、`pattern` に区切りがあれば効く(§4)。**探索の起点も絶対パスで渡す**。
- Bash でのファイル操作は hook が拒否する(§4)ので、指示書で Read/Edit/Write/Glob/Grep を使わせるか、Bash には anchor 側の絶対パスを渡す。

## 4. hook: `scripts/hook_anchor_redirect.sh`

- 呼び方: `hook_anchor_redirect.sh --dir <区切り> [--dir <区切り> …] [--allow]`。stdin の JSON(`tool_name`、`tool_input`、`cwd`)を読む。jq が要る。
- 置き換え(Read/Edit/Write は `file_path`、Glob/Grep は `path`):
  - 規則に当たれば、そのキーだけを anchor 側に置き換えた `tool_input` 全体を `updatedInput` で返す。他のキーはそのまま。
  - `permissionDecision` は既定では付けない(付けると承認の確認を飛ばすため)。`--allow` のときだけ `"allow"` を付ける。
  - Read/Edit で、置き換え先の anchor 側に無く worktree 側にだけあるときは、置き換えずに `deny` を返す(理由に anchor 側パスと「anchor 側に置く設計」を入れる)。Write と Glob/Grep は対象外。両方に無いときは置き換える。
  - 置き換えたときは標準エラーに `[anchor-path] <元> -> <先>` を 1 行出す。
- Glob の `pattern`(`path` が対象でないとき):
  - `pattern` に区切りがあり、`path`(無ければ cwd)が worktree の中なら、`pattern` を区切りの直後で分ける。区切りまでを `path` に連結して anchor 側に解決し `path` に、残りを `pattern` にする(残りが空なら `*`)。例: `pattern=docs/claude/*.md` → `path=<anchor>/docs/claude`、`pattern=*.md`。
  - 区切りより前に `*`、`?`、`[`、`{` があれば `deny` する(置き換え先が一意に決まらないため)。
  - `path` が anchor の中なら何もしない。Grep は `path` の置き換えだけ。
- Bash の拒否:
  - cwd が worktree の中で、コマンド文字列に worktree 内の対象パス(絶対、または cwd 起点の相対)を含むとき、`deny` を返す。理由に anchor 側のパスを入れる。
  - 語を引用符や演算子で区切って見るだけで、シェルの構文は解析しない。変数展開や、区切りを含まない語(例: `cd docs && cat claude/a.md` の `claude/a.md`)は見逃す(誤検知より見逃しを許す)。
  - コマンド文字列に `resolve_anchor.sh` を含むものは素通し(§2 の手順で worktree 側パスを渡すため)。合わせ技で拒否を逃れられるが、hook は誤操作の防止網として扱い、意図的な回避までは防がない。
  - cwd が anchor の中なら常に素通し。
  - cwd がリポジトリの外のときは Bash は素通し(Read/Edit/Write/Glob/Grep は対象パス自身で判定するので効く)。
- 素通し(何も出力せず exit 0)になる条件:
  - 規則に当たらない、`--dir` 未指定、対象外のツール、Glob/Grep で `path` が無い
  - 内部エラー(git の失敗、JSON 不正、jq が無い)。標準エラーに 1 行だけ出す。hook の不具合で作業を止めないため
- 区切りの文字列を含まないパスでは git を呼ばずに終わる。
- 登録は `~/.claude/settings.json` の `hooks.PreToolUse` に**ユーザが手で入れる**。例:

  ```json
  {"matcher":"Read|Edit|Write|Glob|Grep|Bash","hooks":[{"type":"command","command":"bash \"$HOME/.claude/skills/anchor-path/scripts/hook_anchor_redirect.sh\" --dir docs/claude","timeout":10}]}
  ```

## 5. 注意

- 置き換え先は cwd(worktree)の外になる。公式の権限仕様(cwd の外への書き込みは既定モードで確認を求める)によれば、既定の権限モードでは書き込みのたびに承認が出るはずである。ただし実測は auto モードだけで、既定モードは未測。自動承認にしたいときは `acceptEdits` と、anchor を `additionalDirectories` に足す設定を使う。
- 書いた文書は anchor 側の作業ツリーに残る。コミットは anchor 側でユーザが行う。
- 設定は起動時に読まれる。hook を登録・変更したら Claude Code を再起動する。
- 実測済み(2026-12-11、worktree 側で起動したセッションで、`--dir docs/claude` を登録して確認。`--allow` なし):
  - Read: worktree 側パスが anchor 側へ置き換わる(anchor 側にだけあるファイルも読める)。worktree 側にだけあるファイルは `deny` され、理由文がモデルに届く。
  - Edit: 両側にあるファイルは anchor 側へ置き換わる。anchor 側にだけあるファイルは、Edit の入力検証(存在確認)が hook より先に走り、hook が呼ばれないまま `File does not exist` で失敗する(§1 の規則の理由)。
  - Write: 新規ファイルが anchor 側にできる。
  - Glob: `path` に区切りを含む呼び方は置き換わる。`pattern` にだけ区切りを含む呼び方は、当時の hook では素通しだった(§4 の `pattern` 対応はその後の追加で、実セッションでは未測)。
  - Bash: `cat docs/claude/x.md` は `deny` され、理由文に anchor 側パスが入る。当時は `resolve_anchor.sh` の呼び出しも `deny` された(§4 の例外はその後の追加)。
  - auto モードでは承認の確認は出なかった。
- 未実測: 既定の権限モードでの承認の確認、サブエージェント内での発火(公式 hooks.md の記載のみ)。
- hook の標準エラー(exit 0 のとき)はモデルに届かないと見込む。モデルに伝える必要がある場合は deny の理由で伝える。

## 6. 検査

- `bash ~/.claude/skills/anchor-path/scripts/test_resolve_anchor.sh [作業ディレクトリ]`
- `bash ~/.claude/skills/anchor-path/scripts/test_hook.sh [作業ディレクトリ]`
- 作業ディレクトリ省略時は `mktemp -d` の下に仮リポジトリ(`proj` と worktree `proj-wt`)を作る。指定した場合はその下の `proj`、`proj-wt`、`outside` を作り直す。
- 各検査を `PASS/FAIL` で印字し、1 つでも FAIL なら exit 1。
