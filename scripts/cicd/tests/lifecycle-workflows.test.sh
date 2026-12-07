#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2317,SC2329

set -euo pipefail

# Run the CI/CD lifecycle command blocks against a project Makefile fixture.
# Check that each target runs and that its failure fails the workflow step.
#
# Usage:
#   $ ./scripts/cicd/tests/lifecycle-workflows.test.sh
#
# Options:
#   VERBOSE=true  # Show all the executed commands, default is 'false'

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/../../tests/test.lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/release-test.lib.sh"

# Run every lifecycle workflow test.
function main() {

  cd "$(git rev-parse --show-toplevel)"

  test-run-suite \
    test-build-workflow-runs-project-build \
    test-publish-workflow-runs-project-publish \
    test-deploy-workflow-runs-project-deploy \
    test-lifecycle-workflows-propagate-target-failures \
    test-test-workflow-runs-type-checks-and-every-test-tier \
    test-publish-metadata-sets-a-stable-unique-version \
    test-publish-metadata-fails-without-a-version-file \
    test-publish-metadata-rejects-invalid-merge-inputs \
    test-release-workflow-publishes-after-project-publish \
    test-release-workflow-rerun-skips-a-published-release \
    test-release-workflow-resumes-after-a-failed-project-publish \
    test-release-workflow-stops-before-project-publish-on-an-unsafe-tag

  return 0
}

# ==============================================================================

function test-build-workflow-runs-project-build() {

  # Act
  lifecycle-run stage-3-build.yaml artefact-1 build
  # Assert
  assert-equal 0 "$TEST_STATUS" "build exit status: $TEST_STDERR"
  assert-equal build "$(cat "$TEST_TMP/result")" "project build ran"

  return 0
}

function test-publish-workflow-runs-project-publish() {

  # Act
  lifecycle-run cicd-2-publish.yaml publish publish
  # Assert
  assert-equal 0 "$TEST_STATUS" "publish exit status: $TEST_STDERR"
  assert-equal publish "$(cat "$TEST_TMP/result")" "project publish ran"

  return 0
}

function test-deploy-workflow-runs-project-deploy() {

  # Act
  lifecycle-run cicd-3-deploy.yaml deploy deploy
  # Assert
  assert-equal 0 "$TEST_STATUS" "deploy exit status: $TEST_STDERR"
  assert-equal deploy "$(cat "$TEST_TMP/result")" "project deploy ran"

  return 0
}

function test-lifecycle-workflows-propagate-target-failures() {

  local workflow job target
  while read -r workflow job target; do
    # Act
    lifecycle-run "$workflow" "$job" "$target" "$target"
    # Assert
    assert-equal 2 "$TEST_STATUS" "$target failure exit status: $TEST_STDERR"
    assert-equal "" "$(cat "$TEST_TMP/result")" "$target did not complete"
  done <<'CASES'
stage-3-build.yaml artefact-1 build
cicd-2-publish.yaml publish publish
cicd-3-deploy.yaml deploy deploy
CASES

  return 0
}

function test-test-workflow-runs-type-checks-and-every-test-tier() {

  # Act and assert
  lifecycle-run stage-2-test.yaml test-unit test
  assert-equal 0 "$TEST_STATUS" "test exit status: $TEST_STDERR"
  assert-equal $'toolchain-verify-gnu\ntypecheck\ntest-all' "$(cat "$TEST_TMP/result")" "test stage targets"
  lifecycle-run stage-2-test.yaml test-unit test test-all
  assert-equal 2 "$TEST_STATUS" "test failure exit status: $TEST_STDERR"
  assert-equal $'toolchain-verify-gnu\ntypecheck' "$(cat "$TEST_TMP/result")" "test-all did not complete"

  return 0
}

function test-publish-metadata-sets-a-stable-unique-version() {

  # Arrange
  local before after actual
  metadata-prepare
  cp "$TEST_REPO_ROOT/VERSION" VERSION
  # Act
  before="$(date -u +'%Y-%m-%dT%H:%M:%S%z')"
  metadata-run cicd-2-publish.yaml
  after="$(date -u +'%Y-%m-%dT%H:%M:%S%z')"
  # Assert
  assert-equal 0 "$TEST_STATUS" "publish metadata: $TEST_STDERR"
  assert-equal 'version=20261207175857-205' "$(grep '^version=' "$TEST_TMP/output")" "merge version"
  actual="$(grep '^build_datetime=' "$TEST_TMP/output")"
  actual="${actual#build_datetime=}"
  [[ ! "$actual" < "$before" && ! "$actual" > "$after" ]] \
    || { printf 'Expected current build time, got %s\n' "$actual"; return 1; }
  metadata-run cicd-2-publish.yaml
  assert-equal 0 "$TEST_STATUS" "repeated publish metadata: $TEST_STDERR"
  assert-equal 'version=20261207175857-205' "$(grep '^version=' "$TEST_TMP/output")" "repeated merge version"
  PR_NUMBER=206 metadata-run cicd-2-publish.yaml
  assert-equal 0 "$TEST_STATUS" "another PR's publish metadata: $TEST_STDERR"
  assert-equal 'version=20261207175857-206' "$(grep '^version=' "$TEST_TMP/output")" "same-second merge version"

  return 0
}

function test-publish-metadata-fails-without-a-version-file() {

  # Arrange
  metadata-prepare
  rm -f VERSION
  # Act
  metadata-run cicd-2-publish.yaml
  # Assert
  assert-equal 1 "$TEST_STATUS" "publish metadata without VERSION"
  assert-equal "" "$(awk '/^version=/' "$TEST_TMP/output")" "version output"

  return 0
}

function test-publish-metadata-rejects-invalid-merge-inputs() {

  # Arrange
  metadata-prepare
  cp "$TEST_REPO_ROOT/VERSION" VERSION
  # Act and assert
  MERGED_AT=invalid metadata-run cicd-2-publish.yaml
  [[ "$TEST_STATUS" -ne 0 ]] || { echo "Invalid merge time was accepted"; return 1; }
  assert-contains "$TEST_STDERR" "Invalid pull request merge time" "merge time diagnostic"
  PR_NUMBER=0 metadata-run cicd-2-publish.yaml
  [[ "$TEST_STATUS" -ne 0 ]] || { echo "Invalid pull request number was accepted"; return 1; }
  assert-contains "$TEST_STDERR" "Invalid pull request number" "pull request number diagnostic"
  printf '%s\n' 'invalid tag' > VERSION
  metadata-run cicd-2-publish.yaml
  [[ "$TEST_STATUS" -ne 0 ]] || { echo "Invalid release version was accepted"; return 1; }
  assert-contains "$TEST_STDERR" "Invalid release version" "release version diagnostic"

  return 0
}

function test-release-workflow-publishes-after-project-publish() {

  # Arrange
  release-job-prepare
  # Act
  release-job-run
  # Assert
  assert-equal 0 "$TEST_STATUS" "$PUBLISH_JOB_LABEL: $TEST_STDERR"
  assert-equal $'create\nmake publish\npublish' "$(release-writes)" "draft, then project publish, then release publish"
  assert-equal false "$(release-job-draft)" "release is public"

  return 0
}

function test-release-workflow-rerun-skips-a-published-release() {

  # Arrange
  release-job-prepare
  release-job-run
  # Act
  release-job-run
  # Assert
  assert-equal 0 "$TEST_STATUS" "rerun: $TEST_STDERR"
  assert-equal state=published "$(cat "$TEST_TMP/output")" "rerun state"
  assert-equal $'create\nmake publish\npublish' "$(release-writes)" "rerun wrote nothing"

  return 0
}

function test-release-workflow-resumes-after-a-failed-project-publish() {

  # Arrange
  release-job-prepare
  release-job-run publish
  assert-equal 2 "$TEST_STATUS" "failed project publish"
  assert-equal true "$(release-job-draft)" "release stays a draft"
  # Act
  release-job-run
  # Assert
  assert-equal 0 "$TEST_STATUS" "rerun: $TEST_STDERR"
  assert-equal $'create\nmake publish\npublish' "$(release-writes)" "one draft, resumed and published"
  assert-equal false "$(release-job-draft)" "release is public"

  return 0
}

function test-release-workflow-stops-before-project-publish-on-an-unsafe-tag() {

  # Arrange
  release-job-prepare
  release-set-tag "$OTHER_COMMIT"
  # Act
  release-job-run
  # Assert
  assert-equal 1 "$TEST_STATUS" "$PUBLISH_JOB_LABEL"
  assert-contains "$TEST_STDERR" "Tag $RELEASE_VERSION resolves to $OTHER_COMMIT" "diagnostic"
  assert-equal "" "$(release-writes)" "nothing created or published"

  return 0
}

# ==============================================================================

readonly PUBLISH_JOB_LABEL='publish job'
readonly DRAFT_CONDITION="steps.create_release.outputs.state == 'draft'"

# Prepare the stub gh and a project whose publish target records its run with
# the release writes.
function release-job-prepare() {

  release-stub-setup yq make
  mkdir -p "$TEST_TMP/project"
  ln -sfn "$TEST_REPO_ROOT/scripts" "$TEST_TMP/project/scripts"
  printf '%s\n' '.PHONY: publish' 'publish:' \
    $'\t@test "$(FAIL_TARGET)" != "$@"' \
    $'\t@echo "make publish" >> "$(RELEASE_FIXTURE)/writes"' > "$TEST_TMP/project/Makefile"
  cd "$TEST_TMP/project"

  return 0
}

# Print whether the release is still a draft.
function release-job-draft() {

  jq -r '.[0][-1].draft' "$TEST_TMP/release/releases.json"

  return 0
}

# Run the release steps of the publish job in order, as GitHub Actions would.
# A step runs when it has no condition or when the draft step reported a
# draft, and a failed step stops the job with its status in TEST_STATUS.
# Arguments:
#   $1=[Make target to fail, default is none]
function release-job-run() {

  local fail_target="${1:-}" step condition commands state=""
  local workflow="$TEST_REPO_ROOT/.github/workflows/cicd-2-publish.yaml"
  : > "$TEST_TMP/output"
  for step in create_release publish publish_release; do
    condition="$(STEP="$step" yq -r '.jobs.publish.steps[] | select(.id == strenv(STEP)) | .if // ""' "$workflow")"
    commands="$(STEP="$step" yq -r '.jobs.publish.steps[] | select(.id == strenv(STEP)) | .run' "$workflow")"
    case "$condition" in
      "") ;;
      "$DRAFT_CONDITION") [[ "$state" == draft ]] || continue ;;
      *) echo "Unsupported condition on step $step: $condition"; return 1 ;;
    esac
    test-capture env -i PATH="$PATH" RELEASE_FIXTURE="$TEST_TMP/release" GITHUB_OUTPUT="$TEST_TMP/output" \
      GITHUB_REPOSITORY="$RELEASE_REPOSITORY" VERSION="$RELEASE_VERSION" MERGE_SHA="$MERGE_COMMIT" \
      GITHUB_TOKEN=test FAIL_TARGET="$fail_target" \
      bash --noprofile --norc -eo pipefail -c "$commands"
    [[ "$TEST_STATUS" -eq 0 ]] || return 0
    [[ "$step" != create_release ]] || state="$(sed -n 's/^state=//p' "$TEST_TMP/output")"
  done

  return 0
}

function metadata-prepare() {

  test-isolate-path yq make
  test-create-repo "$TEST_TMP/project" Makefile mise.toml
  ln -s "$TEST_REPO_ROOT/scripts" "$TEST_TMP/project/scripts"
  cd "$TEST_TMP/project"

  return 0
}

# Run the metadata variables step without inheriting the caller's environment.
# Arguments:
#   $1=[workflow file name]
function metadata-run() {

  local workflow="$1" commands
  commands="$(yq -r '.jobs.metadata.steps[] | select(.id == "variables") | .run' \
    "$TEST_REPO_ROOT/.github/workflows/$workflow")"
  : > "$TEST_TMP/output"
  test-capture env -i PATH="$PATH" GITHUB_OUTPUT="$TEST_TMP/output" \
    MERGED_AT="${MERGED_AT:-2026-12-07T17:58:57Z}" PR_NUMBER="${PR_NUMBER:-205}" \
    bash --noprofile --norc -eo pipefail -c "$commands"

  return 0
}

# Run a workflow step with real Make and isolated project targets.
# Arguments:
#   $1=[workflow file name]
#   $2=[job ID]
#   $3=[step ID and target name]
#   $4=[target to fail, default is empty]
function lifecycle-run() {

  local workflow="$1" job="$2" target="$3" fail_target="${4:-}" commands
  test-isolate-path yq make
  commands="$(JOB="$job" STEP="$target" yq -r \
    '.jobs[strenv(JOB)].steps[] | select(.id == strenv(STEP)) | .run' \
    "$TEST_REPO_ROOT/.github/workflows/$workflow")"
  mkdir -p "$TEST_TMP/project"
  printf '%s\n' \
    '.PHONY: build publish deploy toolchain-verify-gnu typecheck test-all' \
    'build publish deploy toolchain-verify-gnu typecheck test-all:' \
    $'\t@test "$(FAIL_TARGET)" != "$@"' \
    $'\t@printf "%s\\n" "$@" >> "$(RESULT)"' \
    > "$TEST_TMP/project/Makefile"
  : > "$TEST_TMP/result"
  cd "$TEST_TMP/project"
  test-capture env -i PATH="$PATH" RESULT="$TEST_TMP/result" \
    FAIL_TARGET="$fail_target" bash --noprofile --norc -eo pipefail -c "$commands"

  return 0
}

# ==============================================================================

main "$@"

exit 0
