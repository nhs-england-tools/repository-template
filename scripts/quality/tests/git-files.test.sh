#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317,SC2329

set -euo pipefail

# Test suite for the shared Git path collector that the quality checks use.
# Each test uses a scratch Git repository and real Git.
#
# Usage:
#   $ ./scripts/quality/tests/git-files.test.sh
#
# Options:
#   VERBOSE=true  # Show all the executed commands, default is 'false'

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/../../tests/test.lib.sh"

readonly EXIT_STATUS_LABEL='exit status'
readonly SELECTION_LABEL='selected and deleted paths'
readonly CHANGED_CONTENT='changed'

# Run the collector tests.
function main() {

  cd "$(git rev-parse --show-toplevel)"

  # The caller's options must not reach the code under test
  unset -v GITHUB_BASE_REF BRANCH_NAME QUALITY_PR_BASE GITHUB_ACTIONS QUALITY_GATE_CHANGED_FILES

  test-run-suite \
    test-quality-collect-git-files-all-selects-existing-tracked-files \
    test-quality-collect-git-files-empty-pathspec-selects-every-path \
    test-quality-collect-git-files-keeps-awkward-names-intact \
    test-quality-collect-git-files-staged-changes-lists-a-rename-as-deleted-and-added \
    test-quality-collect-git-files-staged-changes-skips-a-file-deleted-only-from-the-index \
    test-quality-collect-git-files-working-tree-changes-lists-a-deleted-file \
    test-quality-collect-git-files-branch-lists-a-deleted-file \
    test-quality-collect-git-files-ignores-deletions-without-a-deleted-array \
    test-quality-collect-git-files-rejects-an-unknown-mode \
    test-quality-collect-git-files-annotates-an-unknown-mode-in-github-actions \
    test-quality-remove-ignored-paths-uses-git-ignore-rules-from-the-root \
    test-quality-remove-ignored-paths-keeps-every-path-without-an-ignore-file \
    test-quality-remove-ignored-paths-fails-when-git-fails \
    test-quality-collect-gate-files-selects-existing-regular-files \
    test-quality-collect-gate-files-skips-paths-through-symlinked-directories \
    test-quality-collect-git-files-quality-gate-mode-reads-the-list \
    test-quality-check-mode-prefers-the-gate-while-active \
    test-quality-remove-symbolic-links-drops-every-linked-path \
    test-quality-collect-gate-files-rejects-invalid-lists \
    test-quality-collect-gate-files-rejects-paths-outside-the-repository \
    test-quality-collect-gate-files-rejects-changed-directories \
    test-quality-collect-gate-files-rejects-unreadable-files

  return 0
}

# Create "$TEST_TMP/repo" with the collector libraries and the given files,
# each containing its own name, committed on main with origin/main at it.
# Arguments:
#   $@=[content files to create, relative to the repository]
function git-files-test-create-repo() {

  local repo="$TEST_TMP/repo" file
  test-create-repo "$repo" scripts/quality/git-files.lib.sh scripts/quality/git-base.lib.sh \
    scripts/cicd/github-actions.lib.sh
  for file in "$@"; do
    test-mkdir-parent "$repo/$file"
    printf '%s\n' "$file" > "$repo/$file"
  done
  git -C "$repo" add -A
  git -C "$repo" commit -q -m fixture
  git -C "$repo" update-ref refs/remotes/origin/main HEAD

  return 0
}

# Collect paths in the current repository and print each selected and deleted
# path on its own line, quoted with printf %q.
# Arguments:
#   $1=[check mode]
#   $2=[Git pathspec, empty for every path]
#   $3=[optional 'deleted' to also collect deleted paths]
function git-files-test-collect() {

  local mode="$1" path_filter="$2" collect_deleted="${3:-}"
  local -a selected=() deleted=()
  local path
  source ./scripts/quality/git-files.lib.sh
  if [[ "$collect_deleted" == deleted ]]; then
    quality-collect-git-files selected "$mode" "$path_filter" deleted || return "$?"
  else
    quality-collect-git-files selected "$mode" "$path_filter" || return "$?"
  fi
  for path in "${selected[@]}"; do
    printf 'selected %q\n' "$path"
  done
  for path in "${deleted[@]}"; do
    printf 'deleted %q\n' "$path"
  done

  return 0
}

# Write the given paths as a NUL-separated changed-file list to
# "$TEST_TMP/changed".
# Arguments:
#   $@=[paths to list]
function git-files-test-write-gate-list() {

  printf '%s\0' "$@" > "$TEST_TMP/changed"

  return 0
}

# Collect the quality gate's changed files in the current repository and print
# each selected and deleted path on its own line, quoted with printf %q.
# Arguments:
#   $1=[Bash pattern, empty for every path]
function git-files-test-collect-gate() {

  local -a selected=() deleted=()
  local path
  source ./scripts/quality/git-files.lib.sh
  quality-collect-gate-files selected "$1" deleted || return "$?"
  for path in "${selected[@]}"; do
    printf 'selected %q\n' "$path"
  done
  for path in "${deleted[@]}"; do
    printf 'deleted %q\n' "$path"
  done

  return 0
}

# ==============================================================================

function test-quality-collect-git-files-all-selects-existing-tracked-files() {

  # Arrange
  git-files-test-create-repo docs/a.md docs/gone.md b.txt
  cd "$TEST_TMP/repo"
  printf 'generated/\n' > .gitignore
  mkdir -p generated
  printf 'ignored\n' > generated/ignored.md
  printf 'untracked\n' > docs/untracked.md
  rm docs/gone.md
  # Act
  test-capture git-files-test-collect all '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "selected docs/a.md" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-empty-pathspec-selects-every-path() {

  # Arrange
  git-files-test-create-repo a.md b.txt
  cd "$TEST_TMP/repo"
  printf '%s\n' "$CHANGED_CONTENT" > a.md
  printf '%s\n' "$CHANGED_CONTENT" > b.txt
  # Act
  test-capture git-files-test-collect working-tree-changes ''
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal $'selected a.md\nselected b.txt' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-keeps-awkward-names-intact() {

  # Arrange
  local -a names=(-dash.md 'space name.md' 'notes[draft].md' café.md $'new\nline.md')
  local name expected=''
  git-files-test-create-repo "${names[@]}"
  cd "$TEST_TMP/repo"
  for name in "${names[@]}"; do
    printf '%s\n' "$CHANGED_CONTENT" > "./$name"
  done
  # Act
  test-capture git-files-test-collect working-tree-changes '*.md' deleted
  # Assert
  for name in ./-dash.md café.md $'new\nline.md' 'notes[draft].md' 'space name.md'; do
    expected+="$(printf 'selected %q' "$name")"$'\n'
  done
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "${expected%$'\n'}" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-staged-changes-lists-a-rename-as-deleted-and-added() {

  # Arrange
  git-files-test-create-repo docs/old.md
  cd "$TEST_TMP/repo"
  git mv docs/old.md docs/new.md
  # Act
  test-capture git-files-test-collect staged-changes '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal $'selected docs/new.md\ndeleted docs/old.md' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-staged-changes-skips-a-file-deleted-only-from-the-index() {

  # Arrange
  git-files-test-create-repo docs/a.md docs/b.md
  cd "$TEST_TMP/repo"
  git rm -q --cached docs/a.md
  printf '%s\n' "$CHANGED_CONTENT" > docs/b.md
  git add docs/b.md
  # Act
  test-capture git-files-test-collect staged-changes '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-file-exists docs/a.md
  assert-equal $'selected docs/b.md\ndeleted docs/a.md' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-working-tree-changes-lists-a-deleted-file() {

  # Arrange
  git-files-test-create-repo docs/a.md docs/b.md
  cd "$TEST_TMP/repo"
  rm docs/a.md
  printf '%s\n' "$CHANGED_CONTENT" > docs/b.md
  # Act
  test-capture git-files-test-collect working-tree-changes '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal $'selected docs/b.md\ndeleted docs/a.md' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-branch-lists-a-deleted-file() {

  # Arrange
  git-files-test-create-repo docs/a.md docs/b.md docs/c.md
  cd "$TEST_TMP/repo"
  git switch -q -c feature
  git rm -q docs/a.md
  printf '%s\n' "$CHANGED_CONTENT" > docs/b.md
  git commit -q -am change
  # Act
  BRANCH_NAME=main test-capture git-files-test-collect branch '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal $'selected docs/b.md\ndeleted docs/a.md' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-ignores-deletions-without-a-deleted-array() {

  # Arrange
  local mode
  git-files-test-create-repo docs/a.md docs/b.md
  cd "$TEST_TMP/repo"
  git rm -q --cached docs/a.md
  rm docs/b.md
  # Act and assert
  for mode in staged-changes working-tree-changes; do
    test-capture git-files-test-collect "$mode" '*.md'
    assert-equal 0 "$TEST_STATUS" "$mode $EXIT_STATUS_LABEL"
    assert-equal "" "$TEST_STDOUT" "$mode $SELECTION_LABEL"
  done

  return 0
}

function test-quality-collect-git-files-rejects-an-unknown-mode() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  # Act
  test-capture git-files-test-collect bogus ''
  # Assert
  assert-equal 126 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Use check=all, check=staged-changes, check=working-tree-changes, check=branch" "accepted modes"
  assert-equal "" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-annotates-an-unknown-mode-in-github-actions() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  # Act
  GITHUB_ACTIONS=true test-capture git-files-test-collect bogus ''
  # Assert
  assert-equal 126 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "::error::Unrecognised check mode: 'bogus'. Use check=all, check=staged-changes, check=working-tree-changes, check=branch" "$TEST_STDERR" "annotation"
  assert-equal "" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-remove-ignored-paths-uses-git-ignore-rules-from-the-root() {

  # Arrange
  git-files-test-create-repo vendor/a.md docs/x.gen.md docs/keep.gen.md \
    "docs/my doc.md" "docs/[draft].md" -dash/d.md config/vendor/b.md
  cd "$TEST_TMP/repo"
  printf '%s\r\n' '# Generated' '/vendor/' '*.gen.md' '!keep.gen.md' \
    'docs/\[draft\].md' '-dash/' > config/.ignore
  local -a paths=(vendor/a.md docs/x.gen.md docs/keep.gen.md "docs/my doc.md"
    "docs/[draft].md" ./-dash/d.md config/vendor/b.md)
  source ./scripts/quality/git-files.lib.sh
  # Act
  quality-remove-ignored-paths paths config/.ignore
  # Assert
  assert-equal $'docs/keep.gen.md\ndocs/my doc.md\nconfig/vendor/b.md' \
    "$(printf '%s\n' "${paths[@]}")" "kept paths"

  return 0
}

function test-quality-remove-ignored-paths-keeps-every-path-without-an-ignore-file() {

  # Arrange
  git-files-test-create-repo a.md b.md
  cd "$TEST_TMP/repo"
  local -a paths=(a.md b.md) empty=()
  source ./scripts/quality/git-files.lib.sh
  # Act
  quality-remove-ignored-paths paths missing/.ignore
  printf 'a.md\n' > .ignore
  quality-remove-ignored-paths empty .ignore
  # Assert
  assert-equal $'a.md\nb.md' "$(printf '%s\n' "${paths[@]}")" "kept paths"
  assert-equal 0 "${#empty[@]}" "empty array"

  return 0
}

function test-quality-remove-ignored-paths-fails-when-git-fails() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  printf 'a.md\n' > .ignore
  local -a paths=(a.md)
  local rc=0
  source ./scripts/quality/git-files.lib.sh
  test-isolate-path
  test-stub git 'exit 7'
  # Act, without a subshell, so the assertions see the caller's array
  quality-remove-ignored-paths paths .ignore || rc=$?
  # Assert
  assert-equal 7 "$rc" "$EXIT_STATUS_LABEL"
  assert-equal a.md "${paths[*]}" "paths are unchanged"

  return 0
}

function test-quality-collect-gate-files-selects-existing-regular-files() {

  # Arrange
  local newline_file=$'new\nline.md' expected='' path
  git-files-test-create-repo a.md -dash.md "$newline_file" b.txt
  cd "$TEST_TMP/repo"
  printf 'untracked\n' > untracked.md
  ln -s a.md link.md
  git-files-test-write-gate-list a.md -dash.md "$newline_file" b.txt untracked.md link.md gone.md
  # Act
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
  # Assert
  for path in a.md ./-dash.md "$newline_file" untracked.md; do
    expected+="$(printf 'selected %q' "$path")"$'\n'
  done
  expected+='deleted gone.md'
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "$expected" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-gate-files-skips-paths-through-symlinked-directories() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  mkdir "$TEST_TMP/outside"
  printf 'outside\n' > "$TEST_TMP/outside/b.md"
  ln -s "$TEST_TMP/outside" linked
  git-files-test-write-gate-list linked/b.md a.md
  # Act
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "selected a.md" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-git-files-quality-gate-mode-reads-the-list() {

  # Arrange
  git-files-test-create-repo a.md b.txt
  cd "$TEST_TMP/repo"
  printf 'new\n' > new.md
  git-files-test-write-gate-list b.txt new.md gone.md
  # Act
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect quality-gate '*.md' deleted
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal $'selected new.md\ndeleted gone.md' "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

function test-quality-check-mode-prefers-the-gate-while-active() {

  # Arrange
  source ./scripts/quality/git-files.lib.sh
  # Act
  local active inactive
  active="$(QUALITY_GATE_ACTIVE=1 quality-check-mode all)"
  inactive="$(QUALITY_GATE_ACTIVE='' quality-check-mode all)"
  # Assert
  assert-equal quality-gate "$active" "active gate"
  assert-equal all "$inactive" "no gate"

  return 0
}

function test-quality-remove-symbolic-links-drops-every-linked-path() {

  # Arrange
  git-files-test-create-repo a.md dir/b.md
  cd "$TEST_TMP/repo"
  ln -s a.md link.md
  ln -s dir linked
  source ./scripts/quality/git-files.lib.sh
  local -a paths=(a.md link.md linked/b.md dir/b.md)
  # Act
  quality-remove-symbolic-links paths
  # Assert
  assert-equal "a.md dir/b.md" "${paths[*]}" "$SELECTION_LABEL"

  return 0
}

function test-quality-collect-gate-files-rejects-invalid-lists() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  printf 'a.md' > "$TEST_TMP/unterminated"
  git-files-test-write-gate-list a.md
  ln -s "$TEST_TMP/changed" "$TEST_TMP/linked"
  local list
  # Act and assert
  test-capture git-files-test-collect-gate '*.md'
  assert-equal 1 "$TEST_STATUS" "unset list $EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "QUALITY_GATE_CHANGED_FILES" "unset list diagnostic"
  for list in "$TEST_TMP/missing" "$TEST_TMP/linked" "$TEST_TMP/unterminated"; do
    QUALITY_GATE_CHANGED_FILES="$list" test-capture git-files-test-collect-gate '*.md'
    assert-equal 1 "$TEST_STATUS" "$list $EXIT_STATUS_LABEL"
    assert-contains "$TEST_STDERR" "QUALITY_GATE_CHANGED_FILES" "$list diagnostic"
    assert-equal "" "$TEST_STDOUT" "$list $SELECTION_LABEL"
  done

  return 0
}

function test-quality-collect-gate-files-rejects-paths-outside-the-repository() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  printf 'outside\n' > "$TEST_TMP/outside.md"
  local path
  # Act and assert, including paths that the pattern would not select
  for path in '' "$TEST_TMP/outside.md" .. ../outside.md docs/../../outside.md docs/.. ../outside.txt; do
    git-files-test-write-gate-list a.md "$path"
    QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
    assert-equal 1 "$TEST_STATUS" "'$path' $EXIT_STATUS_LABEL"
    assert-contains "$TEST_STDERR" "invalid path" "'$path' diagnostic"
    assert-equal "" "$TEST_STDOUT" "'$path' $SELECTION_LABEL"
  done

  return 0
}

function test-quality-collect-gate-files-rejects-changed-directories() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  mkdir nested.md nested
  git-files-test-write-gate-list a.md nested
  # Act
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
  local unmatched_status="$TEST_STATUS" unmatched_stdout="$TEST_STDOUT"
  git-files-test-write-gate-list a.md nested.md
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
  # Assert
  assert-equal 0 "$unmatched_status" "unmatched directory $EXIT_STATUS_LABEL"
  assert-equal "selected a.md" "$unmatched_stdout" "unmatched directory $SELECTION_LABEL"
  assert-equal 1 "$TEST_STATUS" "matched directory $EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "nested.md" "matched directory diagnostic"

  return 0
}

function test-quality-collect-gate-files-rejects-unreadable-files() {

  # Arrange
  git-files-test-create-repo a.md
  cd "$TEST_TMP/repo"
  chmod 000 a.md
  git-files-test-write-gate-list a.md
  # Act
  QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" test-capture git-files-test-collect-gate '*.md'
  chmod 600 a.md
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "a.md" "diagnostic"
  assert-equal "" "$TEST_STDOUT" "$SELECTION_LABEL"

  return 0
}

# ==============================================================================

main "$@"
