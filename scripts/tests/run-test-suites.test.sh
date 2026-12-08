#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2034,SC2317,SC2329

set -euo pipefail

# Test suite for the test suite runner. Each test builds a fixture tree of tiny
# plain bash suites in a scratch directory and runs the runner against it.
#
# Usage:
#   $ ./scripts/tests/run-test-suites.test.sh
#
# Arguments (provided as environment variables):
#   VERBOSE=true  # Show all the executed commands, default is 'false'

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/test.lib.sh"

readonly PASSING_SUITE_BODY='exit 0'
readonly FAILING_SUITE_BODY='exit 1'
readonly UNAVAILABLE_SUITE_BODY='exit 77'
readonly PREREQUISITE_VERDICT='prerequisite'
readonly EXIT_STATUS_LABEL='exit status'
readonly MUST_NOT_RUN_OUTPUT='must-not-run'
readonly MUST_NOT_RUN_SUITE_BODY="echo $MUST_NOT_RUN_OUTPUT"
readonly TEMPLATE_SOURCE='nhs-england-tools/repository-template'
readonly SKIPPED_TEMPLATE_OUTPUT='Template Bash suites skipped'

function main() {

  cd "$(git rev-parse --show-toplevel)"

  # The caller's options must not reach the script under test
  unset -v GITHUB_ACTIONS TEST_OWNER TEST_TEMPLATE TEST_TIER

  test-run-suite \
    test-runner-partitions-owners-and-tiers \
    test-runner-rejects-invalid-inventories \
    test-runner-intersects-owners-with-directory \
    test-runner-rejects-unknown-selections \
    test-runner-skips-template-suites-without-a-source-remote \
    test-runner-runs-template-suites-for-source-remotes \
    test-runner-ignores-lookalike-remotes \
    test-runner-honours-the-template-override \
    test-runner-names-the-tier-command-when-skipping \
    test-runner-preserves-multiple-unusual-template-roots \
    test-runner-validates-template-root-shape \
    test-runner-rejects-invalid-manifest-structure \
    test-runner-rejects-duplicate-yaml-keys \
    test-runner-reports-missing-manifest-before-missing-tools \
    test-runner-excludes-selection-variables-from-suites \
    test-runner-reports-missing-owner-tools \
    test-runner-reports-unusable-owner-tool-diagnostics \
    test-runner-rejects-failed-inventory-extraction \
    test-runner-normalises-directory-selection \
    test-runner-keeps-ownership-for-other-directory-casing \
    test-runner-reuses-harness-in-repository-directories \
    test-runner-rejects-overlapping-roots \
    test-runner-reports-an-empty-tier \
    test-runner-cleanup-failure-overrides-unavailable \
    test-runner-publishes-only-aggregate-prerequisite \
    test-runner-keeps-mixed-failures-genuine \
    test-runner-does-not-classify-log-markers \
    test-runner-isolates-private-result-from-children \
    test-runner-keeps-the-quality-gate-mode-from-suites \
    test-runner-fails-when-result-cannot-be-published \
    test-runner-rejects-relative-result-path \
    test-runner-all-unavailable-remains-nonzero-without-result-file \
    test-runner-final-publication-failure-is-genuine \
    test-docker-suite-reports-missing-cli-as-prerequisite \
    test-docker-suite-reports-unreachable-daemon-as-prerequisite \
    test-docker-suite-keeps-image-build-failure-genuine \
    test-docker-cleanup-failures-override-suite-outcomes \
    test-docker-cleanup-removes-only-owned-tags \
    test-runner-quotes-failed-suite-rerun-commands \
    test-runner-runs-every-suite-and-passes \
    test-runner-preserves-paths-and-filters-suites \
    test-runner-fails-when-any-suite-fails-and-still-runs-the-rest \
    test-runner-reports-failed-suites-locally-without-annotations \
    test-runner-annotates-each-failed-suite-in-github-actions \
    test-runner-does-not-annotate-unavailable-suites-as-failures \
    test-runner-fails-when-no-suite-is-found \
    test-runner-fails-when-directory-is-missing \
    test-runner-fails-when-a-directory-cannot-be-searched \
    test-runner-runs-root-level-suites-with-a-relative-dir \
    test-runner-runs-suites-in-a-nested-repository \
    test-runner-runs-suites-in-parallel \
    test-runner-prints-output-in-discovery-order \
    test-runner-skips-git-ignored-suites \
    test-runner-skips-git-ignored-suites-under-a-relative-dir \
    test-runner-fails-a-suite-that-is-not-executable \
    test-runner-does-not-pass-its-variables-to-suites

  return 0
}

# ==============================================================================

function test-runner-partitions-owners-and-tiers() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo template-fast'
  write-fixture scripts/example/tests/integration.slow.test.sh 'echo template-slow'
  write-fixture scripts/example-other/tests/unit.test.sh 'echo repository-fast'
  write-fixture scripts/release/tests/package.slow.test.sh 'echo repository-slow'
  write-template-manifest
  # Act and assert
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "template-fast"
  assert-not-contains "$TEST_STDOUT" "repository-fast"
  assert-not-contains "$TEST_STDOUT" "template-slow"
  assert-contains "$TEST_STDOUT" "Other tier:"
  run-runner-in-tree TEST_OWNER=repository TEST_TIER=slow
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "repository-slow"
  assert-not-contains "$TEST_STDOUT" "template-slow"
  assert-not-contains "$TEST_STDOUT" "repository-fast"
  run-runner-in-tree TEST_OWNER=all TEST_TIER=all
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Suites: 4, Passed: 4, Failed: 0"

  return 0
}

function test-runner-rejects-invalid-inventories() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-template-manifest
  write-fixture scripts/example/tests/unlisted.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "scripts/example/tests/unlisted.test.sh"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"
  run-runner-in-tree TEST_OWNER=template TEST_TEMPLATE=false
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "scripts/example/tests/unlisted.test.sh"
  rm "$TEST_TMP/tree/scripts/example/tests/unlisted.test.sh"
  rm "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  run-runner-in-tree TEST_OWNER=repository
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "template-tests.yaml"

  return 0
}

function test-runner-intersects-owners-with-directory() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo template-fast'
  write-fixture scripts/example/tests/integration.slow.test.sh 'echo template-slow'
  write-fixture scripts/release/tests/unit.test.sh 'echo repository-fast'
  write-template-manifest
  # Act
  run-runner-in-tree TEST_OWNER=repository dir=scripts/example
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "No repository Bash suites found"
  assert-not-contains "$TEST_STDOUT" "repository-fast"
  assert-not-contains "$TEST_STDOUT" "template-fast"

  return 0
}

function test-runner-rejects-unknown-selections() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$PASSING_SUITE_BODY"
  # Act and assert
  run-runner-in-tree TEST_OWNER=unknown
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "TEST_OWNER"
  run-runner-in-tree TEST_TIER=unknown
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "TEST_TIER"
  run-runner-in-tree TEST_TEMPLATE=maybe
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "TEST_TEMPLATE"

  return 0
}

function test-runner-skips-template-suites-without-a-source-remote() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/release/tests/unit.test.sh 'echo repository-ran'
  write-template-manifest
  # Act
  run-runner-in-tree TEST_OWNER=template TEST_TEMPLATE=auto QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "$SKIPPED_TEMPLATE_OUTPUT"
  assert-contains "$TEST_STDOUT" "TEST_TEMPLATE=true make test"
  assert-contains "$TEST_STDOUT" "Suites: 0, Passed: 0, Failed: 0"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"
  assert-equal pass "$(< "$TEST_TMP/result")" "verdict"
  run-runner-in-tree TEST_OWNER=repository TEST_TEMPLATE=auto
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "repository-ran"

  return 0
}

function test-runner-runs-template-suites-for-source-remotes() {

  # Arrange
  local url
  write-fixture scripts/example/tests/unit.test.sh 'echo template-ran'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  git -C "$TEST_TMP/tree" remote add origin https://example.com/project.git
  for url in \
    "https://github.com/$TEMPLATE_SOURCE" \
    "https://github.com/$TEMPLATE_SOURCE.git" \
    "https://user@github.com/$TEMPLATE_SOURCE.git" \
    "https://github.com/$TEMPLATE_SOURCE/" \
    "git@github.com:$TEMPLATE_SOURCE.git" \
    "ssh://git@github.com/$TEMPLATE_SOURCE" \
    "HTTPS://GitHub.com/NHS-England-Tools/Repository-Template.git"; do
    git -C "$TEST_TMP/tree" remote remove upstream 2> /dev/null || :
    git -C "$TEST_TMP/tree" remote add upstream "$url"
    # Act
    run-runner-in-tree TEST_OWNER=template TEST_TIER=fast TEST_TEMPLATE=auto
    # Assert
    assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL for $url: $TEST_STDERR"
    assert-contains "$TEST_STDOUT" "template-ran"
    assert-not-contains "$TEST_STDOUT" "$SKIPPED_TEMPLATE_OUTPUT"
  done

  return 0
}

function test-runner-ignores-lookalike-remotes() {

  # Arrange
  local url
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-template-manifest
  for url in \
    "https://github.com/$TEMPLATE_SOURCE-fork.git" \
    "https://gitlab.com/$TEMPLATE_SOURCE.git" \
    "https://github.com/other/repository-template.git" \
    "https://github.com.example.com/$TEMPLATE_SOURCE.git"; do
    git -C "$TEST_TMP/tree" remote remove origin 2> /dev/null || :
    git -C "$TEST_TMP/tree" remote add origin "$url"
    # Act
    run-runner-in-tree TEST_OWNER=template TEST_TEMPLATE=auto
    # Assert
    assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL for $url: $TEST_STDERR"
    assert-contains "$TEST_STDOUT" "$SKIPPED_TEMPLATE_OUTPUT"
    assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"
  done

  return 0
}

function test-runner-honours-the-template-override() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo template-ran'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  # Act and assert
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast TEST_TEMPLATE=true
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "template-ran"
  git -C "$TEST_TMP/tree" remote add origin "https://github.com/$TEMPLATE_SOURCE.git"
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast TEST_TEMPLATE=false
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "$SKIPPED_TEMPLATE_OUTPUT"
  assert-not-contains "$TEST_STDOUT" "template-ran"

  return 0
}

function test-runner-names-the-tier-command-when-skipping() {

  # Arrange
  local tier command
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-template-manifest
  for tier in fast:test slow:test-slow all:test-all; do
    command="${tier#*:}"
    # Act
    run-runner-in-tree TEST_OWNER=template TEST_TIER="${tier%%:*}" TEST_TEMPLATE=false
    # Assert
    assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL for ${tier%%:*}: $TEST_STDERR"
    assert-contains "$TEST_STDOUT" "Run them with: TEST_TEMPLATE=true make $command"$'\n'
  done

  return 0
}

function test-runner-preserves-multiple-unusual-template-roots() {

  # Arrange
  local root=$'scripts/odd\nroot' suite
  suite="$root/tests/odd.test.sh"
  write-fixture scripts/example/tests/unit.test.sh 'echo first-root-ran'
  write-fixture "$suite" 'echo second-root-ran'
  write-fixture scripts/example-other/tests/unit.test.sh 'echo repository-ran'
  mkdir -p "$TEST_TMP/tree/scripts/config"
  jq -n --arg root "$root" --arg suite "$suite" \
    --arg source "$TEMPLATE_SOURCE" \
    '{source:$source,roots:[{path:"scripts/example",suites:["scripts/example/tests/unit.test.sh"]},{path:$root,suites:[$suite]}]}' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "first-root-ran"
  assert-contains "$TEST_STDOUT" "second-root-ran"
  assert-not-contains "$TEST_STDOUT" "repository-ran"

  return 0
}

function test-runner-validates-template-root-shape() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-template-manifest
  ln -s example "$TEST_TMP/tree/scripts/link"
  jq -n --arg source "$TEMPLATE_SOURCE" '{source:$source,roots:[{path:"scripts/link",suites:["scripts/link/tests/unit.test.sh"]}]}' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "scripts/link"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"

  return 0
}

function test-runner-rejects-invalid-manifest-structure() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  mkdir -p "$TEST_TMP/tree/scripts/config"
  printf '%s\n' '{"roots":[{"path":"scripts/example","suites":["scripts/example/tests/unit.test.sh","scripts/example/tests/unit.test.sh"]}]}' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Invalid template inventory"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"
  printf '%s\n' '{"roots":[{"path":"scripts/example","suites":["scripts/example/tests/unit.test.sh"]}]}' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  run-runner-in-tree TEST_OWNER=template
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Invalid template inventory"
  printf '%s\n' '{"source":"nope","roots":[{"path":"scripts/example","suites":["scripts/example/tests/unit.test.sh"]}]}' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  run-runner-in-tree TEST_OWNER=template
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Invalid template inventory"

  return 0
}

function test-runner-rejects-duplicate-yaml-keys() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/release/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  mkdir -p "$TEST_TMP/tree/scripts/config"
  printf '%s\n' \
    'roots:' '  - path: scripts/example' \
    '    suites: [scripts/example/tests/unit.test.sh]' \
    'roots:' '  - path: scripts/release' \
    '    suites: [scripts/release/tests/unit.test.sh]' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Invalid template inventory"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"
  printf '%s\n' 'roots:' '  - path: scripts/example' \
    '    path: scripts/release' \
    '    suites: [scripts/release/tests/unit.test.sh]' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  run-runner-in-tree TEST_OWNER=template
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"

  return 0
}

function test-runner-reports-missing-manifest-before-missing-tools() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$PASSING_SUITE_BODY"
  test-isolate-path
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "template-tests.yaml"

  return 0
}

function test-runner-excludes-selection-variables-from-suites() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo "${TEST_OWNER-unset} ${TEST_TIER-unset} ${TEST_TEMPLATE-unset}"'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  # Act
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "unset unset unset"

  return 0
}

function test-runner-reports-missing-owner-tools() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo direct-ran'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  test-isolate-path
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  # Act and assert
  run-runner-in-tree TEST_OWNER=template
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal prerequisite "$(cat "$QUALITY_GATE_RESULT_FILE")" "verdict"
  assert-contains "$TEST_STDERR" "PREREQUISITE:"
  assert-contains "$TEST_STDERR" "yq"
  run-runner-in-tree
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "direct-ran"

  return 0
}

function test-runner-reports-unusable-owner-tool-diagnostics() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$PASSING_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  test-isolate-path
  test-stub yq 'echo "mise version 2026.11.10 is required, but you are using 2026.11.9" >&2; exit 1'
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  # Act and assert
  run-runner-in-tree TEST_OWNER=template
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal prerequisite "$(< "$QUALITY_GATE_RESULT_FILE")" "verdict"
  assert-contains "$TEST_STDERR" "mise version 2026.11.10 is required, but you are using 2026.11.9"
  test-stub yq 'echo "yq available"'
  test-stub jq 'echo "jq startup failed" >&2; exit 1'
  run-runner-in-tree TEST_OWNER=template
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal prerequisite "$(< "$QUALITY_GATE_RESULT_FILE")" "verdict"
  assert-contains "$TEST_STDERR" "jq startup failed"

  return 0
}

function test-runner-rejects-failed-inventory-extraction() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  write-template-manifest
  test-isolate-path jq yq
  export REAL_JQ="$TEST_TMP/.bin/jq"
  test-stub jq 'if [[ "$1" == "-j" ]]; then exit 1; fi; exec "$REAL_JQ" "$@"'
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Invalid template inventory"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"

  return 0
}

function test-runner-normalises-directory-selection() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo template-ran'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-fixture scripts/release/tests/unit.test.sh 'echo repository-ran'
  write-template-manifest
  # Act and assert
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast dir=scripts/../scripts/example
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "template-ran"
  assert-not-contains "$TEST_STDOUT" "repository-ran"
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast "dir=$TEST_TMP/tree/scripts/example"
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "template-ran"
  assert-not-contains "$TEST_STDOUT" "repository-ran"

  return 0
}

function test-runner-keeps-ownership-for-other-directory-casing() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh 'echo template-ran'
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  # Only a case-insensitive file system, such as the macOS default, accepts
  # another spelling of the directory
  [[ -d "$TEST_TMP/tree/SCRIPTS/EXAMPLE" ]] || return 0
  # Act and assert
  run-runner-in-tree TEST_OWNER=repository TEST_TIER=fast dir=SCRIPTS/EXAMPLE
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-not-contains "$TEST_STDOUT" "template-ran"
  assert-contains "$TEST_STDOUT" "No repository Bash suites found"
  run-runner-in-tree TEST_OWNER=template TEST_TIER=fast dir=SCRIPTS/EXAMPLE
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "template-ran"

  return 0
}

function test-runner-reuses-harness-in-repository-directories() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$PASSING_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  mkdir -p "$TEST_TMP/tree/scripts/tests" "$TEST_TMP/tree/scripts/cicd"
  cp "$TEST_REPO_ROOT/scripts/tests/test.lib.sh" "$TEST_TMP/tree/scripts/tests/"
  cp "$TEST_REPO_ROOT/scripts/cicd/github-actions.lib.sh" "$TEST_TMP/tree/scripts/cicd/"
  write-fixture 'scripts/developer tools/tests/check.test.sh' \
    'source "$(dirname "$0")/../../tests/test.lib.sh"
function test-check() { echo harness-ran; return 0; }
test-run-suite test-check'
  write-fixture $'scripts/release/tests/-odd\nname.test.sh' 'echo release-ran'
  # Act
  run-runner-in-tree TEST_OWNER=repository
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL: $TEST_STDERR"
  assert-contains "$TEST_STDOUT" "test-check PASS"
  assert-contains "$TEST_STDOUT" "release-ran"
  assert-not-contains "$TEST_STDOUT" "scripts/example/tests/unit.test.sh"

  return 0
}

function test-runner-rejects-overlapping-roots() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  mkdir -p "$TEST_TMP/tree/scripts/config"
  printf '%s\n' \
    "{\"source\":\"$TEMPLATE_SOURCE\",\"roots\":[{\"path\":\"scripts/example\",\"suites\":[\"scripts/example/tests/unit.test.sh\"]},{\"path\":\"scripts/example/tests\",\"suites\":[]}]}" \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"
  # Act
  run-runner-in-tree TEST_OWNER=template
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "Overlapping template roots"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"

  return 0
}

function test-runner-reports-an-empty-tier() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$PASSING_SUITE_BODY"
  write-fixture scripts/example/tests/integration.slow.test.sh "$PASSING_SUITE_BODY"
  write-template-manifest
  write-fixture scripts/release/tests/only.slow.test.sh "$MUST_NOT_RUN_SUITE_BODY"
  # Act
  run-runner-in-tree TEST_OWNER=repository TEST_TIER=fast
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Other tier: 1 suite(s)"
  assert-contains "$TEST_STDOUT" "Suites: 0, Passed: 0, Failed: 0"
  assert-not-contains "$TEST_STDOUT" "$MUST_NOT_RUN_OUTPUT"

  return 0
}

function test-runner-cleanup-failure-overrides-unavailable() {

  # Arrange
  write-fixture scripts/example/tests/unit.test.sh "$UNAVAILABLE_SUITE_BODY"
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result" TMPDIR="$TEST_TMP"
  export REAL_RM
  REAL_RM="$(command -v rm)"
  test-stub rm 'if [[ -f "${@: -1}/0.log" ]]; then exit 1; fi; exec "$REAL_RM" "$@"'
  # Act
  run-runner-in-tree
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "cleanup failure verdict"
  assert-contains "$TEST_STDERR" "Cleanup failed"

  return 0
}

function test-runner-publishes-only-aggregate-prerequisite() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result" TEST_TIER=fast
  write-fixture a.test.sh "echo 'PREREQUISITE: missing example-tool, verification unknown, run command -v example-tool'; $UNAVAILABLE_SUITE_BODY"
  write-fixture b.test.sh "$UNAVAILABLE_SUITE_BODY"
  write-fixture c.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  printf '%s\n' "$PREREQUISITE_VERDICT" > "$TEST_TMP/expected"
  assert-files-identical "$TEST_TMP/expected" "$QUALITY_GATE_RESULT_FILE"
  assert-contains "$TEST_STDOUT" "Suites: 3, Passed: 1, Failed: 0, Unavailable: 2"
  assert-contains "$TEST_STDOUT" "UNAVAILABLE: $TEST_TMP/tree/a.test.sh (exit code 77)"
  assert-not-contains "$TEST_STDOUT" "FAILED:"
  assert-contains "$TEST_STDOUT" "Suites requiring attention:"
  local rerun
  printf -v rerun 'TEST_OWNER=all TEST_TIER=fast dir=%q bash scripts/tests/run-test-suites.sh' "$TEST_TMP/tree"
  assert-contains "$TEST_STDOUT" "$rerun"
  assert-contains "$TEST_STDOUT" $'\nPREREQUISITE: 2 suite(s)'
  assert-contains "$TEST_STDOUT" "example-tool"
  assert-contains "$TEST_STDOUT" "unknown"

  return 0
}

function test-runner-keeps-mixed-failures-genuine() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  write-fixture a.test.sh "$UNAVAILABLE_SUITE_BODY"
  write-fixture b.test.sh "echo 'ASSERTION FAILED: real failure'; $FAILING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "mixed verdict"
  assert-contains "$TEST_STDOUT" "real failure"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 0, Failed: 1, Unavailable: 1"
  assert-contains "$TEST_STDOUT" "UNAVAILABLE: $TEST_TMP/tree/a.test.sh (exit code 77)"
  assert-contains "$TEST_STDOUT" "FAILED: $TEST_TMP/tree/b.test.sh (exit code 1)"

  return 0
}

function test-runner-does-not-classify-log-markers() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  write-fixture a.test.sh "echo 'PREREQUISITE: expected error'; echo 'ERROR Docker test suite cannot run: legacy'; $FAILING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "markers cannot downgrade failure"

  return 0
}

function test-runner-isolates-private-result-from-children() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  write-fixture a.test.sh "echo \"private: \${QUALITY_GATE_RESULT_FILE-unset}\"; $UNAVAILABLE_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "private: unset"
  assert-equal prerequisite "$(cat "$QUALITY_GATE_RESULT_FILE")" "parent publishes aggregate prerequisite verdict"

  return 0
}

function test-runner-keeps-the-quality-gate-mode-from-suites() {

  # Arrange
  write-fixture a.test.sh "echo \"gate: \${QUALITY_GATE_ACTIVE-unset} \${QUALITY_GATE_CHANGED_FILES-unset}\"; $PASSING_SUITE_BODY"
  # Act
  QUALITY_GATE_ACTIVE=1 QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" run-runner
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "gate: unset unset"

  return 0
}

function test-runner-fails-when-result-cannot-be-published() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/nonexistent/result"
  write-fixture a.test.sh "$UNAVAILABLE_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "ERROR:"
  assert-contains "$TEST_STDERR" "$QUALITY_GATE_RESULT_FILE"
  assert-contains "$TEST_STDERR" "ls -ld"

  return 0
}

function test-runner-rejects-relative-result-path() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE=relative-result
  write-fixture a.test.sh "$UNAVAILABLE_SUITE_BODY"
  # Act
  run-runner-in-tree dir=.
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "absolute"
  assert-file-not-exists "$TEST_TMP/tree/relative-result"

  return 0
}

function test-runner-all-unavailable-remains-nonzero-without-result-file() {

  # Arrange
  unset QUALITY_GATE_RESULT_FILE
  write-fixture a.test.sh "$UNAVAILABLE_SUITE_BODY"
  write-fixture b.test.sh "$UNAVAILABLE_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 0, Failed: 0, Unavailable: 2"
  assert-contains "$TEST_STDOUT" $'\nPREREQUISITE: 2 suite(s)'

  return 0
}

function test-runner-final-publication-failure-is-genuine() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  write-fixture a.test.sh "rm '$QUALITY_GATE_RESULT_FILE'
mkdir '$QUALITY_GATE_RESULT_FILE'
$UNAVAILABLE_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "ERROR: cannot publish"
  assert-contains "$TEST_STDERR" "$QUALITY_GATE_RESULT_FILE"

  return 0
}

function test-docker-suite-reports-missing-cli-as-prerequisite() {

  # Arrange
  test-isolate-path
  # Act
  test-capture "$BASH" "$TEST_REPO_ROOT/scripts/docker/tests/docker.slow.test.sh"
  # Assert
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "PREREQUISITE:"
  assert-contains "$TEST_STDERR" "command -v docker"
  assert-contains "$TEST_STDERR" "unknown"
  assert-not-contains "$TEST_STDOUT" "Total:"
  assert-not-contains "$TEST_STDERR" "cleanup"

  return 0
}

function test-docker-suite-reports-unreachable-daemon-as-prerequisite() {

  # Arrange
  test-isolate-path
  test-stub docker "$FAILING_SUITE_BODY"
  # Act
  test-capture "$BASH" "$TEST_REPO_ROOT/scripts/docker/tests/docker.slow.test.sh"
  # Assert
  assert-equal 77 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "PREREQUISITE:"
  assert-contains "$TEST_STDERR" "docker info"
  assert-contains "$TEST_STDERR" "unknown"
  assert-not-contains "$TEST_STDOUT" "Total:"
  assert-not-contains "$(test-stub-calls docker)" "images"
  assert-not-contains "$(test-stub-calls docker)" "rmi"

  return 0
}

function test-docker-suite-keeps-image-build-failure-genuine() {

  # Arrange
  test-isolate-path
  test-stub docker 'case "${1:-}" in
info) exit 0 ;;
images) printf "%s\n" "$DOCKER_IMAGE:partial"; exit 0 ;;
rmi) exit 0 ;;
esac
echo build-fixture-failed >&2; '"$FAILING_SUITE_BODY"
  # Act
  test-capture "$BASH" "$TEST_REPO_ROOT/scripts/docker/tests/docker.slow.test.sh"
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDERR" "ERROR: docker-build"
  assert-contains "$TEST_STDERR" "build-fixture-failed"
  assert-contains "$(test-stub-calls docker)" "build --progress=plain"
  assert-matches "$(test-stub-calls docker)" 'rmi repository-template/docker-test-[a-z0-9]+:partial'
  assert-not-contains "$TEST_STDERR" "PREREQUISITE:"

  return 0
}

function test-docker-cleanup-failures-override-suite-outcomes() {

  # Arrange
  local failure outcome
  test-isolate-path mkfifo
  for failure in images rmi; do
    test-stub docker "case \"\${1:-}\" in
$failure) echo cleanup-fixture-failed >&2; $FAILING_SUITE_BODY ;;
images) printf '%s\\n' \"\$DOCKER_IMAGE:partial\" ;;
esac"
    for outcome in 0 77; do
      # Act
      run-docker-cleanup-probe "$outcome"
      # Assert
      assert-equal 1 "$TEST_STATUS" "$failure cleanup overrides status $outcome"
      assert-contains "$TEST_STDERR" "ERROR:"
      assert-contains "$TEST_STDERR" "Cleanup is incomplete"
      assert-contains "$TEST_STDERR" "docker $failure"
      assert-contains "$TEST_STDERR" "cleanup-fixture-failed"
      if [[ "$failure" == images ]]; then
        assert-not-contains "$(test-stub-calls docker)" "rmi"
      fi
    done
  done

  return 0
}

function test-docker-cleanup-removes-only-owned-tags() {

  # Arrange
  test-isolate-path mkfifo
  test-stub docker 'if [[ "${1:-}" == images ]]; then
printf "%s\n" "$DOCKER_IMAGE:partial" "$CLEAN_IMAGE:latest" "$DOCKER_IMAGE-other:1" other/image:1
fi'
  # Act
  run-docker-cleanup-probe 0
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "" "$TEST_STDERR" "successful cleanup is silent"
  assert-matches "$(test-stub-calls docker)" 'rmi repository-template/probe-[a-z0-9]+:partial repository-template/probe-clean-[a-z0-9]+:latest'
  assert-not-contains "$(test-stub-calls docker)" "other:1"
  assert-not-contains "$(test-stub-calls docker)" "other/image:1"

  return 0
}

function test-runner-quotes-failed-suite-rerun-commands() {

  # Arrange
  local name command
  for name in 'space suite.test.sh' "quote'\$; suite.test.sh"; do
    write-fixture "$name" "$FAILING_SUITE_BODY"
  done
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Verification failed"
  for name in 'space suite.test.sh' "quote'\$; suite.test.sh"; do
    printf -v command 'VERBOSE=true %q' "$TEST_TMP/tree/$name"
    assert-contains "$TEST_STDOUT" "$command" "shell-quoted command for each failed suite"
  done

  return 0
}

function test-runner-runs-every-suite-and-passes() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  printf '%s\n' "$PREREQUISITE_VERDICT" > "$QUALITY_GATE_RESULT_FILE"
  write-fixture a/tests/one.test.sh 'echo one-ran; echo "PREREQUISITE: expected captured error"; exit 0'
  write-fixture b/tests/two.test.sh 'echo two-ran; exit 0'
  write-fixture b/tests/helper.sh "$FAILING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal pass "$(cat "$QUALITY_GATE_RESULT_FILE")" "passing verdict"
  assert-contains "$TEST_STDOUT" "PREREQUISITE: expected captured error"
  assert-contains "$TEST_STDOUT" "one-ran"
  assert-contains "$TEST_STDOUT" "two-ran"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 2, Failed: 0"
  assert-not-contains "$TEST_STDOUT" "helper.sh"

  return 0
}

function test-runner-fails-when-any-suite-fails-and-still-runs-the-rest() {

  # Arrange
  write-fixture a.test.sh "echo a-ran; $FAILING_SUITE_BODY"
  write-fixture b.test.sh 'echo b-ran; exit 0'
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "a-ran"
  assert-contains "$TEST_STDOUT" "b-ran"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 1, Failed: 1"
  assert-contains "$TEST_STDOUT" "Failed suites:"
  assert-contains "$TEST_STDOUT" "$TEST_TMP/tree/a.test.sh: exit code 1"

  return 0
}

function test-runner-reports-failed-suites-locally-without-annotations() {

  # Arrange
  local tree="$TEST_TMP/tree" diagnostic
  printf -v diagnostic 'ERROR: suite %q exited with status 1. Verification failed. Diagnose with: VERBOSE=true %q' "$tree/a.test.sh" "$tree/a.test.sh"
  write-fixture a.test.sh "echo 'ERROR: a broke'; exit 1"
  write-fixture b.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "$(printf '%s\n' \
    "== $tree/a.test.sh ==" \
    'ERROR: a broke' \
    "FAILED: $tree/a.test.sh (exit code 1)" \
    "$diagnostic" \
    "== $tree/b.test.sh ==" \
    'Suites: 2, Passed: 1, Failed: 1' \
    'Failed suites:' \
    "  - $tree/a.test.sh: ERROR: a broke")" "$TEST_STDOUT" "stdout"
  assert-equal "" "$TEST_STDERR" "no diagnostics on stderr"

  return 0
}

function test-runner-annotates-each-failed-suite-in-github-actions() {

  # Arrange
  local tree="$TEST_TMP/tree" local_stdout
  write-fixture a.test.sh "echo 'ERROR: a broke'; exit 1"
  write-fixture b.test.sh 'exit 2'
  write-fixture c.test.sh "$PASSING_SUITE_BODY"
  run-runner
  local_stdout="$TEST_STDOUT"
  # Act
  test-capture env GITHUB_ACTIONS=true dir="$tree" \
    "$TEST_REPO_ROOT/scripts/tests/run-test-suites.sh"
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal "$local_stdout" "$TEST_STDOUT" "stdout matches a local run"
  assert-equal "$(printf '%s\n' \
    "::error::Test suite failed: $tree/a.test.sh: ERROR: a broke" \
    "::error::Test suite failed: $tree/b.test.sh: exit code 2")" \
    "$TEST_STDERR" "one annotation per failed suite"

  return 0
}

function test-runner-does-not-annotate-unavailable-suites-as-failures() {

  # Arrange
  local tree="$TEST_TMP/tree"
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  write-fixture a.test.sh "$UNAVAILABLE_SUITE_BODY"
  write-fixture b.test.sh "$FAILING_SUITE_BODY"
  # Act
  test-capture env GITHUB_ACTIONS=true dir="$tree" \
    "$TEST_REPO_ROOT/scripts/tests/run-test-suites.sh"
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "mixed verdict"
  assert-contains "$TEST_STDOUT" "UNAVAILABLE: $tree/a.test.sh"
  assert-contains "$TEST_STDERR" "::error::Test suite failed: $tree/b.test.sh: exit code 1"
  assert-not-contains "$TEST_STDERR" "::error::Test suite failed: $tree/a.test.sh"

  return 0
}

function test-runner-fails-when-no-suite-is-found() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  printf '%s\n' "$PREREQUISITE_VERDICT" > "$QUALITY_GATE_RESULT_FILE"
  git init -q "$TEST_TMP/tree"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "empty discovery verdict"
  assert-contains "$TEST_STDERR" "ERROR: No test suites found under '$TEST_TMP/tree'."
  assert-contains "$TEST_STDERR" "Verification did not run"
  # Act
  test-capture env GITHUB_ACTIONS=true dir="$TEST_TMP/tree" \
    "$TEST_REPO_ROOT/scripts/tests/run-test-suites.sh"
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "empty discovery verdict in GitHub Actions"
  assert-contains "$TEST_STDERR" "::error::No test suites found under '$TEST_TMP/tree'."
  assert-contains "$TEST_STDERR" "Verification did not run"

  return 0
}

function test-runner-preserves-paths-and-filters-suites() {

  # Arrange
  local newline_suite=$'line\nbreak.test.sh'
  write-fixture "$newline_suite" 'echo newline-ran'
  write-fixture 'café.test.sh' 'echo cafe-ran'
  git -C "$TEST_TMP/tree" add 'café.test.sh'
  write-fixture deleted.test.sh 'echo deleted-ran'
  git -C "$TEST_TMP/tree" add deleted.test.sh
  rm "$TEST_TMP/tree/deleted.test.sh"
  write-fixture 'space suite.test.sh' 'echo space-ran'
  write-fixture ignored.test.sh 'echo ignored-ran'
  printf 'ignored.test.sh\n' > "$TEST_TMP/tree/.gitignore"
  write-fixture z.test.sh 'echo z-ran'
  # Act
  run-runner
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "newline-ran"
  assert-contains "$TEST_STDOUT" "cafe-ran"
  assert-contains "$TEST_STDOUT" "space-ran"
  assert-contains "$TEST_STDOUT" "z-ran"
  assert-not-contains "$TEST_STDOUT" "ignored-ran"
  assert-not-contains "$TEST_STDOUT" "deleted-ran"
  assert-contains "${TEST_STDOUT%%newline-ran*}" "cafe-ran" "café suite sorts before the newline suite"
  assert-contains "${TEST_STDOUT%%space-ran*}" "newline-ran" "newline suite sorts before the spaced suite"
  assert-contains "${TEST_STDOUT%%z-ran*}" "space-ran" "spaced suite sorts before z.test.sh"

  return 0
}

function test-runner-fails-when-directory-is-missing() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  printf '%s\n' "$PREREQUISITE_VERDICT" > "$QUALITY_GATE_RESULT_FILE"
  write-fixture existing.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner "$TEST_TMP/tree/missing"
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "missing directory verdict"
  assert-contains "$TEST_STDERR" "cannot search $TEST_TMP/tree/missing for test suites"
  assert-not-contains "$TEST_STDOUT" "Suites:" "no suites run after a Git discovery failure"

  return 0
}

function test-runner-fails-when-a-directory-cannot-be-searched() {

  # Arrange
  write-fixture a.test.sh "$PASSING_SUITE_BODY"
  write-fixture locked/b.test.sh "$PASSING_SUITE_BODY"
  git -C "$TEST_TMP/tree" add locked/b.test.sh
  chmod 000 "$TEST_TMP/tree/locked"
  # Act
  run-runner
  # Restore access so the harness can remove the scratch directory
  chmod 755 "$TEST_TMP/tree/locked"
  # Assert
  # Root can read any directory, so the fixture cannot fail discovery there
  if [[ $EUID -ne 0 ]]; then
    assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
    assert-contains "$TEST_STDERR" "ERROR: cannot search $TEST_TMP/tree for test suites"
    assert-not-contains "$TEST_STDOUT" "Suites:" "no suite runs after a failed discovery"
  fi

  return 0
}

function test-runner-runs-root-level-suites-with-a-relative-dir() {

  # Arrange
  write-fixture a.test.sh 'echo root-ran'
  # Act
  run-runner-in-tree dir=.
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "== ./a.test.sh =="
  assert-contains "$TEST_STDOUT" "root-ran"

  return 0
}

function test-runner-runs-suites-in-a-nested-repository() {

  # Arrange
  write-fixture nested/a.test.sh 'echo nested-ran'
  git init -q "$TEST_TMP/tree/nested"
  # Act
  run-runner-in-tree dir=nested
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "== nested/a.test.sh =="
  assert-contains "$TEST_STDOUT" "nested-ran"

  return 0
}

function test-runner-runs-suites-in-parallel() {

  # Arrange
  local marker="$TEST_TMP/b-started"
  # Suite 'a' only passes if suite 'b' starts within 5 seconds, so a runner that
  # runs them one after another fails
  write-fixture a.test.sh "i=0
while [[ \$i -lt 50 ]]; do
  [[ -e '$marker' ]] && exit 0
  sleep 0.1
  i=\$((i + 1))
done
${FAILING_SUITE_BODY}"
  write-fixture b.test.sh "touch '$marker'"
  # Act
  run-runner
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 2, Failed: 0"

  return 0
}

function test-runner-prints-output-in-discovery-order() {

  # Arrange
  write-fixture a.test.sh 'sleep 0.5; echo from-a'
  write-fixture b.test.sh 'echo from-b'
  # Act
  run-runner
  # Assert
  assert-contains "$TEST_STDOUT" "from-b"
  assert-contains "${TEST_STDOUT%%from-b*}" "from-a" "from-a appears before from-b"

  return 0
}

function test-runner-skips-git-ignored-suites() {

  # Arrange
  git init -q "$TEST_TMP/tree"
  echo 'ignored/' > "$TEST_TMP/tree/.gitignore"
  write-fixture ignored/tests/bad.test.sh "$FAILING_SUITE_BODY"
  write-fixture kept.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Suites: 1, Passed: 1, Failed: 0"
  assert-not-contains "$TEST_STDOUT" "bad.test.sh"

  return 0
}

function test-runner-skips-git-ignored-suites-under-a-relative-dir() {

  # Arrange
  git init -q "$TEST_TMP/tree"
  echo '/scripts/a/tests/bad.test.sh' > "$TEST_TMP/tree/.gitignore"
  write-fixture scripts/a/tests/bad.test.sh "$FAILING_SUITE_BODY"
  write-fixture scripts/b/tests/kept.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner-in-tree
  # Assert
  assert-equal 0 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-contains "$TEST_STDOUT" "Suites: 1, Passed: 1, Failed: 0"
  assert-not-contains "$TEST_STDOUT" "bad.test.sh"

  return 0
}

function test-runner-fails-a-suite-that-is-not-executable() {

  # Arrange
  export QUALITY_GATE_RESULT_FILE="$TEST_TMP/result"
  printf '%s\n' "$PREREQUISITE_VERDICT" > "$QUALITY_GATE_RESULT_FILE"
  write-fixture a.test.sh "$PASSING_SUITE_BODY"
  chmod -x "$TEST_TMP/tree/a.test.sh"
  write-fixture b.test.sh "$PASSING_SUITE_BODY"
  # Act
  run-runner
  # Assert
  assert-equal 1 "$TEST_STATUS" "$EXIT_STATUS_LABEL"
  assert-equal fail "$(cat "$QUALITY_GATE_RESULT_FILE")" "non-executable suite verdict"
  assert-contains "$TEST_STDOUT" "FAILED: $TEST_TMP/tree/a.test.sh (exit code 126)"
  assert-contains "$TEST_STDOUT" "Suites: 2, Passed: 1, Failed: 1"
  assert-contains "$TEST_STDOUT" "$TEST_TMP/tree/a.test.sh: exit code 126"

  return 0
}

function test-runner-does-not-pass-its-variables-to-suites() {

  # Arrange
  local default_stdout
  git init -q "$TEST_TMP/tree"
  write-fixture scripts/leak.test.sh "echo \"leak: \${dir-unset} \${suites-unset}\""
  # Act
  run-runner-in-tree
  default_stdout="$TEST_STDOUT"
  run-runner-in-tree dir="$TEST_TMP/tree/scripts"
  # Assert
  assert-contains "$default_stdout" "leak: unset unset" "no variables leak with the default dir"
  assert-contains "$TEST_STDOUT" "leak: unset unset" "no variables leak with the dir option set"

  return 0
}

# ==============================================================================
# Helpers

# Write the template inventory for the ownership fixture.
function write-template-manifest() {

  mkdir -p "$TEST_TMP/tree/scripts/config"
  printf '%s\n' \
    "source: $TEMPLATE_SOURCE" \
    'roots:' \
    '  - path: scripts/example' \
    '    suites:' \
    '      - scripts/example/tests/unit.test.sh' \
    '      - scripts/example/tests/integration.slow.test.sh' \
    > "$TEST_TMP/tree/scripts/config/template-tests.yaml"

  return 0
}

# Exercise the real Docker teardown through the harness without a daemon.
# Arguments:
#   $1=[test outcome before cleanup]
function run-docker-cleanup-probe() {

  local outcome="$1"
  test-capture "$BASH" -c '
source "$1/scripts/tests/test.lib.sh"
source <(sed -e '\''/^source "/d'\'' -e '\''/^is-arg-true "\${VERBOSE/,$d'\'' "$1/scripts/docker/tests/docker.slow.test.sh")
function test-suite-setup() {
  local suffix
  suffix="$(basename "$SUITE_TMP" | tr "[:upper:]" "[:lower:]" | tr -cd a-z0-9)"
  export DOCKER_IMAGE="repository-template/probe-$suffix"
  export CLEAN_IMAGE="repository-template/probe-clean-$suffix"
  DOCKER_TEST_BUILD_ATTEMPTED=true
  return 0
}
function probe() { return "$OUTCOME"; }
OUTCOME="$2"
test-run-suite probe
' _ "$TEST_REPO_ROOT" "$outcome"

  return 0
}

# Write an executable plain bash script into the fixture tree "$TEST_TMP/tree",
# a git repository so the runner can discover its suites.
# Arguments:
#   $1=[path of the script, relative to the fixture tree]
#   $2=[bash code the script runs]
function write-fixture() {

  local file="$TEST_TMP/tree/$1"
  if [[ ! -d "$TEST_TMP/tree/.git" ]]; then
    git init -q "$TEST_TMP/tree"
  fi
  mkdir -p "$(dirname "$file")"
  printf '#!/usr/bin/env bash\n%s\n' "$2" > "$file"
  chmod +x "$file"

  return 0
}

# Run the runner against the fixture tree, capturing its output and exit status.
function run-runner() {

  local target_dir=${1:-$TEST_TMP/tree}
  test-capture env dir="$target_dir" "$TEST_REPO_ROOT/scripts/tests/run-test-suites.sh"

  return 0
}

# Run the runner with the fixture tree as its current directory, so a fixture
# git repository there is its top level, capturing its output and exit status.
# Arguments:
#   $@=[variable assignments for the runner, such as 'dir=path', optional]
function run-runner-in-tree() {

  test-capture _run-runner-from-tree "$@"

  return 0
}

# Change to the fixture tree and run the runner there without an inherited
# 'dir'. Template suites run unless an argument sets 'TEST_TEMPLATE'.
# Arguments:
#   $@=[variable assignments for the runner, optional]
function _run-runner-from-tree() {

  cd "$TEST_TMP/tree"
  env -u dir TEST_TEMPLATE=true "$@" "$TEST_REPO_ROOT/scripts/tests/run-test-suites.sh"

  return $?
}

# ==============================================================================

function is-arg-true() {

  local value="$1"
  if [[ "$value" =~ ^(true|yes|y|on|1|TRUE|YES|Y|ON)$ ]]; then
    return 0
  else
    return 1
  fi
}

# ==============================================================================

is-arg-true "${VERBOSE:-false}" && set -x

main "$@"

exit 0
