#!/usr/bin/env bash

set -euo pipefail

# Shared fixture functions for the release test suites. They run
# './scripts/cicd/create-release.sh' against a stub gh that serves the release
# list and tag lookup from files and records drafts and publications. Source it
# after the test harness, scripts/tests/test.lib.sh.
#
# Usage:
#   $ source ./scripts/cicd/tests/release-test.lib.sh
#
# Notes:
#   1) The fixture files are in "$TEST_TMP/release": releases.json holds the
#      release list as gh prints it with --paginate --slurp, tag.json the tag
#      lookup response and writes one line per 'create', 'publish' and, in
#      the lifecycle suite, 'make publish'.
#   2) RELEASE_FAIL='<first two gh arguments>' fails that call, and
#      RELEASE_TAG_ON_PUBLISH=<commit> puts the tag on that commit when the
#      draft is published. Pass them through RELEASE_ENV.

# ==============================================================================

readonly RELEASE_REPOSITORY='example/project'
readonly RELEASE_VERSION='20261207175857-205'
readonly MERGE_COMMIT='abcdef1234567890abcdef1234567890abcdef12'
# shellcheck disable=SC2034 # Used by the suites that source this file
readonly OTHER_COMMIT='1111111111111111111111111111111111111111'

# The stub runs in the gh process, with the script's environment
# shellcheck disable=SC2016
readonly RELEASE_GH_STUB='
[[ "${RELEASE_FAIL:-}" != "$1 $2" ]] || { echo "gh: $1 $2 failed" >&2; exit 1; }
release_json="[[{\"id\":1,\"tag_name\":\"$VERSION\",\"draft\":%s,\"target_commitish\":\"$MERGE_SHA\"}]]\n"
case "$1 $2" in
  "api --paginate") cat "$RELEASE_FIXTURE/releases.json" ;;
  "api graphql") cat "$RELEASE_FIXTURE/tag.json" ;;
  "release create")
    printf "$release_json" true > "$RELEASE_FIXTURE/releases.json"
    echo create >> "$RELEASE_FIXTURE/writes"
    ;;
  "api -X")
    printf "$release_json" false > "$RELEASE_FIXTURE/releases.json"
    printf "{\"data\":{\"repository\":{\"ref\":{\"name\":\"%s\"},\"object\":{\"__typename\":\"Commit\",\"oid\":\"%s\"}}}}\n" \
      "$VERSION" "${RELEASE_TAG_ON_PUBLISH:-$MERGE_SHA}" > "$RELEASE_FIXTURE/tag.json"
    echo publish >> "$RELEASE_FIXTURE/writes"
    ;;
  *) echo "gh: unexpected call: $*" >&2; exit 1 ;;
esac'

# Isolate PATH and stub gh, with no releases and no tag.
# Arguments:
#   $@=[extra tools to keep reachable]
# shellcheck disable=SC2120
function release-stub-setup() {

  local dir="$TEST_TMP/release"
  test-isolate-path jq "$@"
  rm -rf "$dir" "$STUB_DIR/gh.calls"
  mkdir -p "$dir"
  echo '[[]]' > "$dir/releases.json"
  release-set-tag ""
  : > "$dir/writes"
  test-stub gh "$RELEASE_GH_STUB"

  return 0
}

# Add a release with the test version tag to the release list.
# Arguments:
#   $1=[true for a draft, false for a published release]
#   $2=[target commit]
function release-add() {

  local draft="$1" target="$2" updated
  updated="$(jq -c --arg tag "$RELEASE_VERSION" --argjson draft "$draft" --arg target "$target" \
    '.[0] += [{id: (.[0] | length + 1), tag_name: $tag, draft: $draft, target_commitish: $target}]' \
    "$TEST_TMP/release/releases.json")"
  printf '%s\n' "$updated" > "$TEST_TMP/release/releases.json"

  return 0
}

# Set the tag lookup response.
# Arguments:
#   $1=[commit the tag resolves to, empty for no tag]
function release-set-tag() {

  local commit="$1"
  jq -nc --arg tag "$RELEASE_VERSION" --arg commit "$commit" \
    '{data: {repository: (if $commit == "" then {ref: null, object: null}
      else {ref: {name: $tag}, object: {__typename: "Commit", oid: $commit}} end)}}' \
    > "$TEST_TMP/release/tag.json"

  return 0
}

# Print the drafts and publications the stub recorded, one per line.
function release-writes() {

  cat "$TEST_TMP/release/writes"

  return 0
}

# Run the release script with the test inputs and an empty step output file.
# Entries of RELEASE_ENV, as name=value, override or add variables.
# Arguments:
#   $@=[script arguments]
function release-run-script() {

  : > "$TEST_TMP/output"
  test-capture env -i PATH="$PATH" RELEASE_FIXTURE="$TEST_TMP/release" \
    GITHUB_OUTPUT="$TEST_TMP/output" GITHUB_REPOSITORY="$RELEASE_REPOSITORY" \
    VERSION="$RELEASE_VERSION" MERGE_SHA="$MERGE_COMMIT" GITHUB_TOKEN=test \
    "${RELEASE_ENV[@]}" "$TEST_REPO_ROOT/scripts/cicd/create-release.sh" "$@"

  return 0
}
