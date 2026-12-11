---
name: session-handoff
description: 引継ぎ資料(引継ぎ md)を書く・更新するとき、「〜を継承するセッションです」で始まったセッションで前の議論を把握するとき、過去セッションの会話記録 jsonl を名前や session-id から探すときに使う。
---

# session-handoff

引継ぎ md はリポジトリ単位の auto memory(`~/.claude/projects/<リポジトリ由来名>/memory/`)にあり、同じリポジトリの worktree からも読める。
一方、会話記録 jsonl は起動 cwd 由来のフォルダ(`~/.claude/projects/<cwd 由来名>/<session-id>.jsonl`)に分かれ、セッション名は jsonl の中の `custom-title` 行にしか無い。
本スキルは、引継ぎ md から元の記録へ確実に戻れるようにする決まりと、自分の id を知る hook と、記録を探すスクリプトを持つ。

## 1. 決まり

- **引継ぎ md の冒頭 1 行に、元セッションを必ず書く。** 型:
  `元セッション: <名前> / <session-id> / <jsonl 絶対パス> / 起動 cwd <絶対パス>`
  - 名前が無いときは `(名前なし)` と書く。id とパスは省かない。
  - 同じ md を別のセッションで更新したら、行を書き換えずに `元セッション:` 行を足す(新しい順)。
- 自分の id・パス・cwd は、SessionStart hook が文脈に入れた `[session-handoff] …` 行(§3)から取る。推測で書かない。
- hook が無いときの代わり:
  - compaction 後の案内に出る transcript のパスから取る(ファイル名が `<session-id>.jsonl`)。
  - 名前が付いていれば `find_session.sh <自分の名前>` で引く(§4)。印 `*` が付いた行が現在その名前のセッション。
  - どれでも決まらなければ、md に「未確定」と書いてユーザに名前か id を尋ねる。

## 2. 継承で始まったときの順

1. memory 索引(`MEMORY.md`)を読み、名前の挙がった引継ぎ md を探す。
2. 引継ぎ md を読む。冒頭の `元セッション:` 行で元の記録の場所を知る。
3. 元の記録は必要なときだけ見る。記録は数 MB〜数十 MB あるので全文は読まず、語で `grep -n` して前後だけを読む。パスが古い・無いときは `find_session.sh <名前|id>` で引き直す。
- 別のディレクトリ(worktree を含む)で始まっても、memory はリポジトリ単位なので引継ぎ md は届く。届かないのは会話記録の方で、これは起動 cwd ごとに分かれる。
- 会話の続きそのものが要るときは `claude --resume <id|名前>`。名前での解決は同じリポジトリとその worktree にまたがる。id はどのディレクトリからでも引ける(公式 sessions.md)。
- 同じセッションを 2 箇所で同時に再開しない。両方が 1 つの記録に書き、後で再開したときに片方のメッセージが欠けうる(公式 sessions.md)。並行させたいなら `--fork-session`。

## 3. hook: `scripts/hook_session_info.sh`

- SessionStart hook。stdin の JSON から `session_id`、`transcript_path`、`cwd`、`source`(あれば `session_title`)を取り、1 行を標準出力に出す:
  `[session-handoff] session_id=<id> cwd=<cwd> transcript=<path> source=<source> [title=<名前>]`
- SessionStart の標準出力(exit 0)はそのまま文脈に入る(公式 hooks.md、実測は §5)ので、JSON は組まない。
- jq が無い、JSON でない、`session_id` か `transcript_path` が無いときは何も出さず exit 0(起動を止めない)。`cwd`・`source` が無ければ `?` と出す。
- `title=` は名前を付けたセッションだけ。名前を付けていない、または起動後に `/rename` したときは古いか無いので、名前は `find_session.sh <id>` で引き直す。
- `source` は `startup`、`resume`、`clear`、`compact`、`fork`。`/clear` と `fork` では id が変わるので、matcher は付けずに全部で発火させる(省略は全件一致、公式 hooks.md)。
- 登録は `~/.claude/settings.json` の `hooks.SessionStart` に**ユーザが手で入れる**。例:

  ```json
  {"hooks":[{"type":"command","command":"bash \"$HOME/.claude/skills/session-handoff/scripts/hook_session_info.sh\"","timeout":10}]}
  ```

  (上は `hooks.SessionStart` 配列の 1 要素。既存の `hooks` があれば `SessionStart` キーだけ足す。)
- 設定は起動時に読まれる。登録・変更したら Claude Code を再起動する。

## 4. スクリプト: `scripts/find_session.sh`

- 呼び方: `bash ~/.claude/skills/session-handoff/scripts/find_session.sh <名前|session-id>`
- 引数が UUID の形なら id として `<id>.jsonl` を、それ以外は名前として `"customTitle":"<名前>"` を含む jsonl を探す。名前は完全一致。
- 探す先は `$SESSION_HANDOFF_PROJECTS_DIR`、無ければ `${CLAUDE_CONFIG_DIR:-~/.claude}/projects`。`subagents` 配下は除く。
- 出力は 1 件 1 行、タブ区切り: `<印> <jsonl 絶対パス>	name=<現在の名前>	id=<id>	cwd=<起動 cwd>	mtime=<更新時刻>	size=<バイト>`
  - 印 `*` は、id で引いたとき、または最後の `custom-title` 行(現在の名前)が引いた名前と一致するとき。`-` は古い名前で当たったもの。
  - 起動 cwd は記録の最初の `"cwd"` の値。名前が無ければ `name=?`。
- 見つからなければ標準エラーに理由を出して exit 1。引数の誤りと jq が無いときは exit 2。
- 全文は読まず `grep -F` で必要な行だけを取る。副作用は無い。

## 5. 注意

- `/cd` でセッションを移すと、記録は移った先のディレクトリの保存先へ移る(公式 sessions.md)。引継ぎ md のパスが古くなるので、`find_session.sh <id>` で引き直す。
- 名前を付け直すと `custom-title` 行が追記され、古い名前の行も残る。古い名前で引いても当たる(印 `-`)。最後の行が現在の名前。
- jsonl の形式は Claude Code の内部形式で、版で変わりうる(公式 sessions.md)。`custom-title` 行と `cwd` の取り出しは 2026-12-11 時点の現物で確かめた形に依る。
- 記録は既定で 30 日を過ぎると消える(`cleanupPeriodDays`、公式 sessions.md)。古い引継ぎ md のパスは消えている前提で扱う。
- 実測済み(2026-12-11、worktree 側で起動したセッションで確認、v2.1.345): hook の 1 行が実セッションで文脈に入り、ツールを使わずに session_id・transcript・cwd・source を答えられた。
- 未検証: `claude --resume <名前>` が古い名前でも解決するか、hook が出した transcript のパスにファイルが実在するか(パスの形は公式どおり)。

## 6. 検査

- `bash ~/.claude/skills/session-handoff/scripts/test_session_handoff.sh [作業ディレクトリ]`
- 作業ディレクトリ省略時は `mktemp -d` の下に偽の projects ツリーを作る。指定した場合はその下の `projects` を作り直す。
- 各検査を `PASS/FAIL` で印字し、1 つでも FAIL なら exit 1。
