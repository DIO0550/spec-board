#!/usr/bin/env bash
#
# `select-reviewers.sh` の判定表。呼ぶ条件が `implementation-flow` の SKILL.md の表と一致するかを照合し、
# 手元に一時リポジトリ(ケースによっては実物の `.gitignore` を置く)を作って差分の形ごとに走らせ、第 1 段・第 2 段の一覧と終了コードを確かめる。
#
# 使い方: bash .github/scripts/select-reviewers-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 配線は層 2(`pre-push`)と CI(`frontend.yml` の `rules-check`)。bash と git だけで走る。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$scripts_dir/../.." && pwd)"
cli="$scripts_dir/select-reviewers.sh"
skill="$repo_root/.claude/skills/implementation-flow/SKILL.md"

source "$repo_root/.claude/hooks/lib/cases-report.sh"

# git フックの中から呼ばれても、一時リポジトリではなく呼び出し元のリポジトリを読まないようにする。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# 利用者の git 設定（insteadOf 等）が判定に混ざらないよう切り離す。
# GIT_CONFIG_GLOBAL=/dev/null でも global ignore は $XDG_CONFIG_HOME/git/ignore（未設定なら
# $HOME/.config/git/ignore）から読まれ、未追跡ファイルのケースが環境で変わるため、存在しない場所へ向ける。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 XDG_CONFIG_HOME="$work/xdg"
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

# 文字列の中の backtick で囲んだ語を、1 行 1 つ出す。
#
# $1 文字列
backtick_words() {
  grep -oE '`[^`]+`' <<<"$1" | tr -d '`'
}

# SKILL.md フェーズ 6 の表の呼ぶ条件を、`エージェント|段|パス|語` の 1 行 1 エージェントで表の順に出す。
# 段は「2 段目」を含めば 2、それ以外は 1。パスは「、または」より前の backtick 語を空白でつなぎ、backtick 語が
# 無ければ「常に」「実行されるコード」を綴りのまま置く。語は「、または」より後の backtick 語を `/` でつなぐ。
skill_conditions() {
  local agent condition stage before after paths words
  while IFS='|' read -r _ agent _ condition _; do
    agent="$(backtick_words "$agent")"
    stage=1
    [[ "$condition" == *"2 段目"* ]] && stage=2
    before="${condition%%、または*}"
    after=""
    [[ "$condition" == *"、または"* ]] && after="${condition#*、または}"
    paths="$(backtick_words "$before" | paste -sd ' ' -)"
    if [ -z "$paths" ]; then
      paths="${before%%（*}"
      paths="$(squeeze_spaces "${paths%%。*}")"
    fi
    words="$(backtick_words "$after" | paste -sd '/' -)"
    printf '%s|%s|%s|%s\n' "$agent" "$stage" "$paths" "$words"
  done < <(grep -E '^\| `[a-z-]+-reviewer` \|' "$skill")
}

# SKILL.md の「実行されるコード」が指すパスを、空白でつないだ 1 行で出す。
skill_executed_paths() {
  local line
  line="$(grep -m 1 '^「実行されるコード」は' "$skill")"
  backtick_words "${line%%を指す*}" | paste -sd ' ' -
}

# CLI のヒアドキュメント `REVIEWER_CONDITIONS` の中身を、行頭の空白を除いて 1 行ずつ出す。
cli_conditions() {
  sed -n '/<<.*REVIEWER_CONDITIONS/,/^[[:space:]]*REVIEWER_CONDITIONS$/p' "$cli" | sed '1d;$d' |
    sed -E 's/^[[:space:]]+//' | grep -v '^$'
}

# CLI の `executed_code_paths='…'` の中身を出す。
cli_executed_paths() {
  sed -nE "s/^[[:space:]]*executed_code_paths='([^']*)'\$/\1/p" "$cli" | head -n 1
}

# 空白の連なりを 1 つにし、前後の空白を落とす（`*` を展開しない）。
#
# $1 文字列
squeeze_spaces() {
  awk '{ $1 = $1; print }' <<<"$1"
}

# 空白区切りの語の数を出す。
#
# $1 文字列
word_count() {
  awk '{ n += NF } END { print n + 0 }' <<<"$1"
}

# 条件の一覧から、エージェントの `段|パス|語` を出す。無ければ `無し`。
#
# $1 条件の一覧（`エージェント|段|パス|語` の 1 行 1 エージェント）
# $2 エージェント
condition_of() {
  local found
  found="$(awk -F '|' -v agent="$2" '$1 == agent { sub(/^[^|]*\|/, ""); print; exit }' <<<"$1")"
  printf '%s' "${found:-無し}"
}

skill_table="$(skill_conditions)"
cli_table="$(cli_conditions)"
skill_paths="$(squeeze_spaces "$(skill_executed_paths)")"
cli_paths="$(squeeze_spaces "$(cli_executed_paths)")"

report 11 "$(grep -c . <<<"$skill_table")" 'SKILL.md の表から 11 エージェントの呼ぶ条件を取り出せる'
report 11 "$(grep -c . <<<"$cli_table")" 'CLI の表から 11 エージェントの呼ぶ条件を取り出せる'
report 6 "$(word_count "$skill_paths")" 'SKILL.md から実行されるコードのパスを 6 件取り出せる'
report 6 "$(word_count "$cli_paths")" 'CLI から実行されるコードのパスを 6 件取り出せる'

agents="$(printf '%s\n%s\n' "$skill_table" "$cli_table" | cut -d '|' -f 1 | awk 'NF && !seen[$0]++')"
cases_before=$cases_reported
while IFS= read -r agent; do
  [ -n "$agent" ] || continue
  report "$(condition_of "$skill_table" "$agent")" "$(condition_of "$cli_table" "$agent")" \
    "$agent の呼ぶ条件が SKILL.md の表と CLI の表で一致する"
done <<<"$agents"
report_cases_ran agents "$cases_before"

report "${skill_paths:-無し}" "${cli_paths:-無し}" '実行されるコードのパスが SKILL.md と CLI で一致する'

# ファイルを書く（コミットしない）。
#
# $1 リポジトリ
# $2 リポジトリからのパス
# $3 中身
put_file() {
  mkdir -p "$(dirname "$1/$2")"
  printf '%s\n' "$3" >"$1/$2"
}

# ファイルを書いてコミットする。
#
# $1 リポジトリ
# $2 リポジトリからのパス
# $3 中身
commit_file() {
  put_file "$1" "$2" "$3"
  git -C "$1" add -- "$2"
  git -C "$1" commit -q -m "$2"
}

# main に既定のファイルと渡したファイルをコミットし、`origin/main` をそこへ向けて、`feat` をチェックアウトした
# 一時リポジトリを作り、そのパスを標準出力へ返す。既定のファイルは語を含まない `src/base.ts`・`docs/base.md` と、
# `src/generated/` を無視する `.gitignore`。渡したパスが既定のファイルと同じなら、渡した中身で置き換える。
#
# $@ `<パス> <中身>` の組（0 組以上）
new_repo() {
  local dir
  dir="$(mktemp -d "$work/repo-XXXXXX")"
  git init -q -b main "$dir"
  put_file "$dir" src/base.ts 'export const base = 1;'
  put_file "$dir" docs/base.md '# base'
  put_file "$dir" .gitignore 'src/generated/'
  while [ "$#" -ge 2 ]; do
    put_file "$dir" "$1" "$2"
    shift 2
  done
  git -C "$dir" add -A
  git -C "$dir" commit -q -m base
  git -C "$dir" update-ref refs/remotes/origin/main HEAD
  git -C "$dir" checkout -q -b feat
  printf '%s' "$dir"
}

# CLI を一時リポジトリの中で走らせ、標準出力を `selection_output`、終了コードを `selection_status` に控える。
#
# $1 リポジトリ
# $2 走らせるサブディレクトリ（省けばリポジトリのルート）
run_selection() {
  selection_output="$(cd "$1/${2:-.}" && bash "$cli" 2>/dev/null)"
  selection_status=$?
}

# 控えた CLI の結果から、第 1 段でエージェントを呼ぶか（call / skip / broken）を出す。
#
# $1 エージェント
stage_one_verdict() {
  if [ "$selection_status" -ne 0 ]; then
    echo broken
    return 0
  fi
  if grep -qxF -- "第 1 段: $1" <<<"$selection_output"; then
    echo call
    return 0
  fi
  echo skip
}

# 控えた CLI の結果から、第 2 段の値を出す。exit 0 以外は broken、`第 2 段: ` の行が無ければ missing、
# 2 行以上なら several、1 行ならその値。
stage_two_verdict() {
  local lines count
  if [ "$selection_status" -ne 0 ]; then
    echo broken
    return 0
  fi
  lines="$(grep '^第 2 段: ' <<<"$selection_output")"
  count="$(grep -c . <<<"$lines")"
  case "$count" in
    0) echo missing ;;
    1) printf '%s\n' "${lines#第 2 段: }" ;;
    *) echo several ;;
  esac
}

# 控えた CLI の結果から、一覧を出さずに止まったか（stop / list / broken）を出す。
run_verdict() {
  if [ "$selection_status" -ne 0 ] && [ -z "$selection_output" ]; then
    echo stop
    return 0
  fi
  if [ "$selection_status" -eq 0 ]; then
    echo list
    return 0
  fi
  echo broken
}

repo="$(new_repo)"
run_selection "$repo"
for agent in solution-reviewer duplication-reviewer comment-reviewer naming-reviewer; do
  report call "$(stage_one_verdict "$agent")" "差分が空でも $agent を呼ぶ"
done
report 無し "$(stage_two_verdict)" '差分が空なら第 2 段は 無し'
report skip "$(stage_one_verdict structure-reviewer)" '差分が空なら structure-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report call "$(stage_one_verdict structure-reviewer)" 'src/ のファイルを変えると structure-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" src-tauri/main.rs 'fn main() {}'
run_selection "$repo"
report skip "$(stage_one_verdict structure-reviewer)" 'src-tauri/ だけの変更では structure-reviewer を呼ばない'
report call "$(stage_one_verdict performance-reviewer)" 'src-tauri/ を変えると performance-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" AGENTS.md '# agents'
run_selection "$repo"
report call "$(stage_one_verdict harness-reviewer)" 'AGENTS.md を変えると harness-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" .claude/skills/x/SKILL.md '# skill'
run_selection "$repo"
report call "$(stage_one_verdict harness-reviewer)" '.claude/skills/ を変えると harness-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report skip "$(stage_one_verdict harness-reviewer)" 'src/ だけの変更では harness-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" package.json '{}'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" 'package.json を変えると security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" .claude/settings.json '{}'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '.claude/settings.json を変えると security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" .claude/skills/x/SKILL.md '# skill'
run_selection "$repo"
report skip "$(stage_one_verdict security-reviewer)" '.claude/skills/ だけの変更では security-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/.claude/settings.json '{}'
run_selection "$repo"
report skip "$(stage_one_verdict security-reviewer)" 'src/.claude/settings.json だけの変更では security-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/App.tsx 'export const App = 1;'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" '.tsx を変えると ui-reviewer を呼ぶ'

repo="$(new_repo docs/spec-board/board-view-spec.md '# ui')"
commit_file "$repo" docs/spec-board/board-view-spec.md '# ui 2'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" 'docs/spec-board/board-view-spec.md を変えると ui-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report skip "$(stage_one_verdict ui-reviewer)" '語の無い .ts だけの変更では ui-reviewer を呼ばない'

repo="$(new_repo src/moved.ts 'export const moved = 1;')"
git -C "$repo" mv src/moved.ts docs/moved.ts
git -C "$repo" commit -q -m move
run_selection "$repo"
report call "$(stage_one_verdict structure-reviewer)" 'src/ から docs/ へ移したファイルでも structure-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" .github/scripts/x.sh 'echo x'
run_selection "$repo"
report call "$(stage_one_verdict over-guard-reviewer)" '.github/scripts/ を変えると over-guard-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" harness/records/x.sh 'echo x'
run_selection "$repo"
report call "$(stage_one_verdict over-guard-reviewer)" 'harness/records/ 直下の .sh を変えると over-guard-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" harness/records/a/b.sh 'echo x'
run_selection "$repo"
report skip "$(stage_one_verdict over-guard-reviewer)" 'harness/records/a/b.sh だけの変更では over-guard-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" .github/workflows/x.yml 'name: x'
run_selection "$repo"
report skip "$(stage_one_verdict over-guard-reviewer)" '.github/workflows/ だけの変更では over-guard-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" harness/records/x.md '# x'
run_selection "$repo"
report skip "$(stage_one_verdict over-guard-reviewer)" 'harness/records/ の .md だけの変更では over-guard-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report test-reviewer "$(stage_two_verdict)" 'src/ を変えると第 2 段は test-reviewer'

repo="$(new_repo)"
commit_file "$repo" .claude/hooks/x.sh 'echo x'
run_selection "$repo"
report test-reviewer "$(stage_two_verdict)" '.claude/hooks/ を変えると第 2 段は test-reviewer'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report skip "$(stage_one_verdict test-reviewer)" 'src/ を変えても test-reviewer を第 1 段に出さない'

repo="$(new_repo)"
commit_file "$repo" docs/base.md '# base 2'
run_selection "$repo"
report 無し "$(stage_two_verdict)" 'docs/ だけの変更なら第 2 段は 無し'

repo="$(new_repo)"
commit_file "$repo" vite.config.ts 'export default {};'
run_selection "$repo"
report 無し "$(stage_two_verdict)" 'vite.config.ts だけの変更なら第 2 段は 無し'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nel.innerHTML = x'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '足した行の innerHTML で security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\ndangerouslySetInnerHTML'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" 'dangerouslySetInnerHTML で security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nbackground: URL(a.png)'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '大文字の URL( で security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nthe url is here'
run_selection "$repo"
report skip "$(stage_one_verdict security-reviewer)" '括弧の無い url だけでは security-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nUI 案のとおり'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" '語 UI 案 で ui-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nsee spec-board.html'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" '小文字の spec-board.html で ui-reviewer を呼ぶ'

repo="$(new_repo docs/w7.md $'# w7\nel.innerHTML = x')"
commit_file "$repo" docs/w7.md '# w7'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '消した行の innerHTML でも security-reviewer を呼ぶ'

repo="$(new_repo docs/w8.md $'1\n2\n3\n4\n5\n6\nel.innerHTML = x\n8\n9')"
commit_file "$repo" docs/w8.md $'1\n2\n3\n4\nfive\n6\nel.innerHTML = x\n8\n9'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '変えた行の文脈行にだけ innerHTML があっても security-reviewer を呼ぶ'

repo="$(new_repo src/w9.ts 'el.innerHTML = x;')"
git -C "$repo" mv src/w9.ts docs/w9.ts
git -C "$repo" commit -q -m move
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '中身を変えずに docs/ へ移したファイルにある innerHTML でも security-reviewer を呼ぶ'

repo="$(new_repo)"
put_file "$repo" src/new.ts 'export const added = 1;'
run_selection "$repo"
report call "$(stage_one_verdict structure-reviewer)" '未追跡の src/ のファイルで structure-reviewer を呼ぶ'

repo="$(new_repo)"
put_file "$repo" docs/new.md 'el.innerHTML = x'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '未追跡ファイルの中の innerHTML で security-reviewer を呼ぶ'

repo="$(new_repo)"
put_file "$repo" src/generated/x.ts 'export const generated = 1;'
run_selection "$repo"
report skip "$(stage_one_verdict structure-reviewer)" '.gitignore で無視した src/generated/ のファイルでは structure-reviewer を呼ばない'

# 実物の .gitignore を置くのは、プラグインがセッションごとに書く会話ログを無視する行を消したときに落とすため。
repo="$(new_repo .gitignore "$(cat "$repo_root/.gitignore")")"
put_file "$repo" .claude/plugin-workspace/sessions/x/user-prompts.jsonl '{"prompt":"UI 案のとおりに直して"}'
run_selection "$repo"
report skip "$(stage_one_verdict harness-reviewer)" 'プラグインが .claude/plugin-workspace/ に書いた会話ログでは harness-reviewer を呼ばない'
report skip "$(stage_one_verdict ui-reviewer)" 'プラグインが .claude/plugin-workspace/ に書いた会話ログの中の語では ui-reviewer を呼ばない'

# sessions/ の外(旧版の配置)と別名のログも置くのは、無視する行を sessions/ やファイル名へ狭めたときに落とすため。
repo="$(new_repo .gitignore "$(cat "$repo_root/.gitignore")")"
put_file "$repo" .claude/plugin-workspace/sessions/x/skill-invocations.jsonl '{"skill":"x"}'
put_file "$repo" .claude/plugin-workspace/session-logs/x.md '# x'
put_file "$repo" .claude/plugin-workspace/approved-commands/x.jsonl '{"command":"x"}'
run_selection "$repo"
report skip "$(stage_one_verdict harness-reviewer)" 'プラグインが .claude/plugin-workspace/ の sessions/ の外や別名で書いたファイルでも harness-reviewer を呼ばない'

# 無視されない側を上と別のリポジトリで見るのは、無視する行を .claude/ 全体やルートに固定しない形へ広げたときに落とすため。
repo="$(new_repo .gitignore "$(cat "$repo_root/.gitignore")")"
put_file "$repo" .claude/hooks/new.sh 'echo new'
put_file "$repo" src/plugin-workspace/x.ts 'export const x = 1;'
run_selection "$repo"
report call "$(stage_one_verdict harness-reviewer)" '実物の .gitignore の下でも、未追跡の .claude/hooks/ のファイルでは harness-reviewer を呼ぶ'
report call "$(stage_one_verdict structure-reviewer)" '実物の .gitignore の下でも、未追跡の src/plugin-workspace/ のファイルでは structure-reviewer を呼ぶ'

repo="$(new_repo)"
put_file "$repo" src/base.ts 'export const base = 2;'
run_selection "$repo"
report call "$(stage_one_verdict structure-reviewer)" 'コミットしていない src/ の変更で structure-reviewer を呼ぶ'

repo="$(new_repo)"
git -C "$repo" rm -q src/base.ts
git -C "$repo" commit -q -m remove
run_selection "$repo"
report call "$(stage_one_verdict structure-reviewer)" 'src/ のファイルを消しただけでも structure-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" 'src/画面.tsx' 'export const Screen = 1;'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" '非 ASCII の名前の .tsx をコミットしても ui-reviewer を呼ぶ'

repo="$(new_repo)"
put_file "$repo" docs/new.md '# new'
run_selection "$repo" src
report call "$(stage_one_verdict harness-reviewer)" 'src/ から走らせても、ルートの docs/ の未追跡ファイルで harness-reviewer を呼ぶ'

# main 側の変更を origin/main へ進め、feat 側にも別のコミットを置いて分岐させる。
repo="$(new_repo)"
git -C "$repo" checkout -q main
commit_file "$repo" src/base.ts 'export const base = 2;'
git -C "$repo" update-ref refs/remotes/origin/main HEAD
git -C "$repo" checkout -q feat
commit_file "$repo" docs/base.md '# base 2'
run_selection "$repo"
report skip "$(stage_one_verdict structure-reviewer)" '分岐の後で main 側だけが変えた src/ では structure-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
git -C "$repo" update-ref -d refs/remotes/origin/main
run_selection "$repo"
report stop "$(run_verdict)" 'origin/main が無いと一覧を出さず 0 以外で終わる'

# `git diff` を失敗させるスタブを置いたディレクトリを作り、そのパスを標準出力へ返す。それ以外の git は本物へ渡す。
#
# $1 失敗させる git の形（`all` なら `git diff` すべて、`body` なら `--name-only` を含まない `git diff` だけ、
#    `name-only` なら `--name-only` を含む `git diff` だけ、`ls-files` なら `git ls-files` だけ）
new_failing_git_dir() {
  local dir real_git
  dir="$(mktemp -d "$work/stub-XXXXXX")"
  real_git="$(command -v git)"
  cat >"$dir/git" <<STUB
#!/usr/bin/env bash
args=" \$* "
case "$1:\$1" in
  all:diff) exit 128 ;;
  body:diff) [[ "\$args" == *' --name-only '* ]] || exit 128 ;;
  name-only:diff) [[ "\$args" == *' --name-only '* ]] && exit 128 ;;
  ls-files:ls-files) exit 128 ;;
esac
exec "$real_git" "\$@"
STUB
  chmod +x "$dir/git"
  printf '%s' "$dir"
}

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
PATH="$(new_failing_git_dir all):$PATH" run_selection "$repo"
report stop "$(run_verdict)" '差分の取得に失敗したら一覧を出さず 0 以外で終わる'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nel.innerHTML = x'
PATH="$(new_failing_git_dir body):$PATH" run_selection "$repo"
report stop "$(run_verdict)" '差分の本文の取得だけに失敗しても一覧を出さず 0 以外で終わる'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nel.innerHTML = x'
put_file "$work" external-diff.sh 'exit 0'
chmod +x "$work/external-diff.sh"
git -C "$repo" config diff.external "$work/external-diff.sh"
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" 'ローカル設定に diff.external を入れても、足した行の innerHTML で security-reviewer を呼ぶ'

repo="$(new_repo)"
commit_file "$repo" docs/base.md $'# base\nel.innerHTML = x'
printf '%s\n' '*.md diff=strip' >"$repo/.git/info/attributes"
git -C "$repo" config diff.strip.textconv 'sed s/innerHTML//g'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" '.git/info/attributes と diff.<driver>.textconv で語を消す設定を入れても、足した行の innerHTML で security-reviewer を呼ぶ'

repo="$(new_repo)"
git init -q "$repo/nested"
commit_file "$repo/nested" inner.md '# inner'
run_selection "$repo"
report list "$(run_verdict)" '未追跡の入れ子リポジトリがあっても一覧を出す'

repo="$(new_repo)"
ln -s missing-target "$repo/docs/dangling"
run_selection "$repo"
report list "$(run_verdict)" 'リンク切れの未追跡シンボリックリンクがあっても一覧を出す'

repo="$(new_repo)"
commit_file "$repo" src-tauri/src/main.rs 'fn main() {}'
run_selection "$repo"
report skip "$(stage_one_verdict structure-reviewer)" 'src-tauri/src/main.rs だけの変更では structure-reviewer を呼ばない'

repo="$(new_repo)"
put_file "$repo" docs/base.md $'# base\nel.innerHTML = x'
run_selection "$repo"
report call "$(stage_one_verdict security-reviewer)" 'コミットしていない追跡ファイルの innerHTML で security-reviewer を呼ぶ'

# リンク先のパス文字列には語を含めず、リンク先の中身にだけ語を置く。
repo="$(new_repo)"
outside="$(mktemp -d "$work/outside-XXXXXX")"
put_file "$outside" target.txt 'el.innerHTML = x'
ln -s "$outside/target.txt" "$repo/docs/linked"
run_selection "$repo"
report skip "$(stage_one_verdict security-reviewer)" 'リポジトリ外の innerHTML を含むファイルを指す未追跡シンボリックリンクだけでは security-reviewer を呼ばない'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
PATH="$(new_failing_git_dir name-only):$PATH" run_selection "$repo"
report stop "$(run_verdict)" '変更パスの一覧の取得だけに失敗しても一覧を出さず 0 以外で終わる'

repo="$(new_repo)"
commit_file "$repo" src/base.ts 'export const base = 2;'
PATH="$(new_failing_git_dir ls-files):$PATH" run_selection "$repo"
report stop "$(run_verdict)" '未追跡ファイルの一覧の取得に失敗したら一覧を出さず 0 以外で終わる'

repo="$(new_repo)"
put_file "$repo" - 'x'
put_file "$repo" docs/new.md 'UI 案のとおり'
run_selection "$repo"
report call "$(stage_one_verdict ui-reviewer)" '`-` という名前の未追跡ファイルがあっても、後続の未追跡ファイルの UI 案で ui-reviewer を呼ぶ'

repo="$(new_repo)"
printf '%s' 'UI' >"$repo/docs/a.md"
put_file "$repo" docs/b.md ' 案のとおり'
run_selection "$repo"
report skip "$(stage_one_verdict ui-reviewer)" '改行で終わらない未追跡ファイルの末尾と次のファイルの先頭で語がつながっても ui-reviewer を呼ばない'

# 控えた CLI の結果が、語もパスも当たらない差分の一覧（第 1 段に常に呼ぶ solution-reviewer、第 2 段に 無し）を
# 出しているかを報告する。exit 0 だけでは、一覧を出し忘れても list と読むため。
#
# $1 ケースの前提（「〜があっても、」まで）
report_default_list() {
  report call "$(stage_one_verdict solution-reviewer)" "${1}第 1 段に solution-reviewer を出す"
  report 無し "$(stage_two_verdict)" "${1}第 2 段は 無し"
}

repo="$(new_repo)"
git init -q "$repo/nested"
commit_file "$repo/nested" inner.md '# inner'
run_selection "$repo"
report_default_list '未追跡の入れ子リポジトリがあっても、'

repo="$(new_repo)"
ln -s missing-target "$repo/docs/dangling"
run_selection "$repo"
report_default_list 'リンク切れの未追跡シンボリックリンクがあっても、'

exit "$cases_failed"
