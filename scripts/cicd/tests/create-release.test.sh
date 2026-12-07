#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2317,SC2329

set -euo pipefail

# Test suite for the release script. Each test sets the release list and tag
# served by a stub gh, runs the script and checks its writes and step output.
#
# Usage:
#   $ ./scripts/cicd/tests/create-release.test.sh
#
# Options:
#   VERBOSE=true  # Show all the executed commands, default is 'false'

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/../../tests/test.lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/release-test.lib.sh"

readonly EXIT_STATUS_LABEL='exit status'
readonly STATE_LABEL='state output'
readonly NO_WRITES_LABEL='no release written'

# Run every release script test.
function main() {

  cd "$(git rev-parse --show-toplevel)"

  # The caller's options must not reach the script under test
  unset -v GITHUB_ACTIONS

  test-run-suite \
    test-create-release-rejects-invalid-inputs \
    test-create-release-drafts-a-new-release \
    test-create-release-resumes-a-matching-draft \
    test-create-release-reports-a-published-release \
    test-create-release-stops-on-an-unsafe-state \
    test-create-release-publishes-a-draft \
    test-create-release-publish-is-idempotent \
    test-create-release-publish-fails-when-the-tag-lands-elsewhere

  return 0
}

# ==============================================================================

function test-create-release-rejects-invalid-inputs() {

  local action override expected
  local -a args
  while IFS='|' read -r action override expected; do
    # Arrange
    release-stub-setup
    RELEASE_ENV=("$override")
    args=()
    [[ -z "$action" ]] || args=("$action")
    # Act
    release-run-script "${args[@]}"
    # Assert
    assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL for $override $action"
    assert-contains "$TEST_STDERR" "$expected" "diagnostic for $override $action"
    assert-stub-not-called gh
  done <<'CASES'
draft|MERGE_SHA=|MERGE_SHA must be a full lower-case commit ID
draft|MERGE_SHA=abcdef1|MERGE_SHA must be a full lower-case commit ID
draft|VERSION=bad tag|VERSION must be a valid tag name
draft|GITHUB_REPOSITORY=project|GITHUB_REPOSITORY must be in the owner/repository form
draft|GITHUB_OUTPUT=|GITHUB_OUTPUT must be set for the draft action
publish|MERGE_SHA=|MERGE_SHA must be a full lower-case commit ID
deploy|VERSION=1|Unrecognised action: deploy
|VERSION=1|Usage: create-release.sh draft|publish
CASES

  return 0
}

function test-create-release-drafts-a-new-release() {

  # Arrange
  release-stub-setup
  release-add true "$OTHER_COMMIT"
  # Act
  release-run-script draft
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-equal create "$(release-writes)" "draft created"
  assert-stub-called gh "release create $RELEASE_VERSION --draft --repo $RELEASE_REPOSITORY --target $MERGE_COMMIT --title Release\\ $RELEASE_VERSION --notes Release\\ of\\ $RELEASE_VERSION"
  assert-equal state=draft "$(cat "$TEST_TMP/output")" "$STATE_LABEL"

  return 0
}

function test-create-release-resumes-a-matching-draft() {

  # Arrange
  release-stub-setup
  release-add true "$MERGE_COMMIT"
  # Act
  release-run-script draft
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-equal "" "$(release-writes)" "$NO_WRITES_LABEL"
  assert-equal state=draft "$(cat "$TEST_TMP/output")" "$STATE_LABEL"

  return 0
}

function test-create-release-reports-a-published-release() {

  # Arrange
  release-stub-setup
  release-add true "$OTHER_COMMIT"
  release-add false "$MERGE_COMMIT"
  release-set-tag "$MERGE_COMMIT"
  # Act
  release-run-script draft
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-equal "" "$(release-writes)" "$NO_WRITES_LABEL"
  assert-equal state=published "$(cat "$TEST_TMP/output")" "$STATE_LABEL"

  return 0
}

function test-create-release-stops-on-an-unsafe-state() {

  local action scenario expected
  while IFS='|' read -r action scenario expected; do
    # Arrange
    release-stub-setup
    RELEASE_ENV=()
    case "$scenario" in
      tag-elsewhere) release-set-tag "$OTHER_COMMIT" ;;
      draft-with-tag-elsewhere) release-add true "$MERGE_COMMIT"; release-set-tag "$OTHER_COMMIT" ;;
      published-elsewhere) release-add false "$OTHER_COMMIT"; release-set-tag "$OTHER_COMMIT" ;;
      no-draft) ;;
      list-fails) RELEASE_ENV=("RELEASE_FAIL=api --paginate") ;;
      tag-lookup-fails) RELEASE_ENV=("RELEASE_FAIL=api graphql") ;;
      create-fails) RELEASE_ENV=("RELEASE_FAIL=release create") ;;
      *) echo "Unknown scenario $scenario"; return 1 ;;
    esac
    # Act
    release-run-script "$action"
    # Assert
    assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL for $action $scenario"
    assert-contains "$TEST_STDERR" "$expected" "diagnostic for $action $scenario"
    assert-equal "" "$(release-writes)" "$NO_WRITES_LABEL for $action $scenario"
    assert-equal "" "$(cat "$TEST_TMP/output")" "no $STATE_LABEL for $action $scenario"
  done <<CASES
draft|tag-elsewhere|Tag $RELEASE_VERSION resolves to $OTHER_COMMIT, not merge commit $MERGE_COMMIT
draft|published-elsewhere|Tag $RELEASE_VERSION resolves to $OTHER_COMMIT, not merge commit $MERGE_COMMIT
draft|list-fails|Could not list the releases of $RELEASE_REPOSITORY
draft|tag-lookup-fails|Could not look up tag $RELEASE_VERSION
draft|create-fails|Could not create draft release $RELEASE_VERSION
publish|draft-with-tag-elsewhere|Tag $RELEASE_VERSION resolves to $OTHER_COMMIT, not merge commit $MERGE_COMMIT
publish|no-draft|No draft release $RELEASE_VERSION at $MERGE_COMMIT to publish
CASES

  return 0
}

function test-create-release-publishes-a-draft() {

  # Arrange
  release-stub-setup
  release-add true "$MERGE_COMMIT"
  # Act
  release-run-script publish
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-equal publish "$(release-writes)" "release published"
  assert-stub-called gh "api -X PATCH repos/$RELEASE_REPOSITORY/releases/1 -F draft=false -f make_latest=legacy"

  return 0
}

function test-create-release-publish-is-idempotent() {

  # Arrange
  release-stub-setup
  release-add false "$MERGE_COMMIT"
  release-set-tag "$MERGE_COMMIT"
  # Act
  release-run-script publish
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-equal "" "$(release-writes)" "$NO_WRITES_LABEL"
  assert-contains "$TEST_STDOUT" "Release $RELEASE_VERSION is already published" "progress"

  return 0
}

function test-create-release-publish-fails-when-the-tag-lands-elsewhere() {

  # Arrange
  release-stub-setup
  release-add true "$MERGE_COMMIT"
  RELEASE_ENV=("RELEASE_TAG_ON_PUBLISH=$OTHER_COMMIT")
  # Act
  release-run-script publish
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Tag $RELEASE_VERSION resolves to $OTHER_COMMIT, not merge commit $MERGE_COMMIT" "diagnostic"

  return 0
}

# ==============================================================================

main "$@"

exit 0
