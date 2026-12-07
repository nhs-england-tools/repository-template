#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2317,SC2329

set -euo pipefail

# Test secret scanning against a real Docker daemon and the pinned image.
# Scratch repositories contain only synthetic findings, never credentials.
#
# Usage:
#   $ ./scripts/quality/tests/scan-secrets-docker.slow.test.sh
#
# Options:
#   VERBOSE=true
#       Show all the executed commands, default is 'false'

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/../../tests/test.lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/quality-test.lib.sh"

# Set up isolated repositories and run the container regression tests.
function main() {

  cd "$(git rev-parse --show-toplevel)"
  QUALITY_FIXTURE_PATHS=(scripts/quality/scan-secrets.sh scripts/quality/git-files.lib.sh scripts/quality/git-base.lib.sh scripts/cicd/github-actions.lib.sh scripts/docker/docker.lib.sh scripts/docker/docker.lib.mk scripts/config/gitleaks.toml)
  QUALITY_FIXTURE_FORMAT='%s\n'
  unset -v check BRANCH_NAME GITHUB_BASE_REF QUALITY_PR_BASE GITHUB_ACTIONS
  export FORCE_USE_DOCKER=true MISE_TOML="$TEST_REPO_ROOT/mise.toml"

  test-run-suite \
    test-scan-secrets-docker-reads-linked-worktree-history \
    test-scan-secrets-docker-rejects-unreadable-history \
    test-scan-secrets-docker-rejects-unreadable-older-history \
    test-scan-secrets-docker-scans-staged-files-before-first-commit \
    test-scan-secrets-pre-commit-scans-history-and-staged-changes \
    test-scan-secrets-docker-gate-scans-only-selected-files \
    test-scan-secrets-docker-respects-history-mode-ranges \
    test-scan-secrets-docker-passes-clean-history

  return 0
}

# Require Docker and prepare the shared scratch repository.
function test-suite-setup() {

  if ! docker info > /dev/null 2>&1; then
    print-diagnostic error "Docker is required. Start the daemon and rerun this suite."
    return 77
  fi
  quality-build-fixture-base || return "$?"

  return 0
}

function test-scan-secrets-docker-reads-linked-worktree-history() {

  # Arrange
  create-scan-repository
  local worktree="$TEST_TMP/linked worktree"
  cd "$TEST_TMP/repo"
  printf 'review-fixture-%s\n' 12345678 > finding.txt
  git add finding.txt
  git commit -q -m 'add synthetic finding'
  git rm -q finding.txt
  git commit -q -m 'remove synthetic finding'
  git worktree add -q --detach "$worktree" HEAD
  cd "$worktree"
  # Act
  test-capture ./scripts/quality/scan-secrets.sh
  # Assert
  assert-equal 1 "$TEST_STATUS" "history finding exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "historical finding"
  assert-matches "$TEST_STDOUT$TEST_STDERR" '[1-9][0-9]* commits? scanned' "history was read"
  # The linked worktree's index must also be visible, not the main index.
  printf 'review-fixture-%s\n' 87654321 > staged-finding.txt
  git add staged-finding.txt
  test-capture env check=staged-changes ./scripts/quality/scan-secrets.sh
  assert-equal 1 "$TEST_STATUS" "staged finding exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "worktree index finding"

  return 0
}

function test-scan-secrets-docker-rejects-unreadable-history() {

  # Arrange
  create-scan-repository
  cd "$TEST_TMP/repo"
  local commit
  commit="$(git rev-parse HEAD)"
  rm ".git/objects/${commit:0:2}/${commit:2}"
  # Act
  test-capture ./scripts/quality/scan-secrets.sh
  # Assert
  assert-matches "$TEST_STATUS" '^[1-9][0-9]*$' "unreadable history exit status"
  assert-contains "$TEST_STDERR" "Cannot read Git history" "explicit failure"
  # A plain-file scan does not need the missing commit.
  test-capture env check=working-tree-changes ./scripts/quality/scan-secrets.sh
  assert-equal 0 "$TEST_STATUS" "plain-file scan exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "no leaks found" "completed file scan"

  return 0
}

function test-scan-secrets-docker-passes-clean-history() {

  # Arrange
  create-scan-repository
  cd "$TEST_TMP/repo"
  # Act
  test-capture ./scripts/quality/scan-secrets.sh
  # Assert
  assert-equal 0 "$TEST_STATUS" "clean history exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "no leaks found" "completed scan"
  assert-matches "$TEST_STDOUT$TEST_STDERR" '[1-9][0-9]* commits? scanned' "history was read"

  return 0
}

function test-scan-secrets-docker-rejects-unreadable-older-history() {

  # Arrange
  create-scan-repository
  cd "$TEST_TMP/repo"
  local old
  old="$(git rev-parse HEAD)"
  printf 'second\n' > clean.txt
  git add clean.txt
  git commit -q -m second
  printf 'third\n' > clean.txt
  git add clean.txt
  git commit -q -m third
  rm ".git/objects/${old:0:2}/${old:2}"
  git log -1 --format=%H > /dev/null
  # Act
  test-capture ./scripts/quality/scan-secrets.sh
  # Assert
  assert-matches "$TEST_STATUS" '^[1-9][0-9]*$' "unreadable ancestor exit status"
  assert-contains "$TEST_STDERR" "Cannot read Git history" "explicit failure"

  return 0
}

function test-scan-secrets-docker-scans-staged-files-before-first-commit() {

  # Arrange
  create-scan-repository
  git init -q -b main "$TEST_TMP/unborn"
  cp -R "$TEST_TMP/repo/scripts" "$TEST_TMP/unborn/"
  cd "$TEST_TMP/unborn"
  printf 'review-fixture-%s\n' 12345678 > finding.txt
  git add finding.txt
  # Act
  test-capture env check=staged-changes ./scripts/quality/scan-secrets.sh
  # Assert
  assert-equal 1 "$TEST_STATUS" "staged finding exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "staged finding"

  return 0
}

function test-scan-secrets-docker-gate-scans-only-selected-files() {

  # Arrange
  create-scan-repository
  cd "$TEST_TMP/repo"
  printf 'review-fixture-%s\n' 12345678 > unselected.txt
  printf 'clean\n' > selected.txt
  printf 'selected.txt\0deleted.txt\0' > "$TEST_TMP/changed"
  # Act
  test-capture env QUALITY_GATE_ACTIVE=1 QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" ./scripts/quality/scan-secrets.sh
  # Assert
  assert-equal 0 "$TEST_STATUS" "unselected finding is ignored"
  printf 'review-fixture-%s\n' 87654321 > selected.txt
  test-capture env QUALITY_GATE_ACTIVE=1 QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" ./scripts/quality/scan-secrets.sh
  assert-equal 1 "$TEST_STATUS" "selected finding fails"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "selected.txt" "relative finding path"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "selected finding"
  printf 'selected.txt:review-fixture-rule:1\n' > scripts/config/.gitleaksignore
  test-capture env QUALITY_GATE_ACTIVE=1 QUALITY_GATE_CHANGED_FILES="$TEST_TMP/changed" ./scripts/quality/scan-secrets.sh
  assert-equal 0 "$TEST_STATUS" "relative fingerprint is ignored"

  return 0
}

function test-scan-secrets-pre-commit-scans-history-and-staged-changes() {

  # Arrange
  test-isolate-path pre-commit python3 docker make
  create-scan-repository
  cd "$TEST_TMP/repo"
  cp "$TEST_REPO_ROOT/scripts/config/pre-commit.yaml" scripts/config/pre-commit.yaml
  # shellcheck disable=SC2016
  printf 'scan-secrets:\n\tcheck=$(check) ./scripts/quality/scan-secrets.sh\n' > Makefile
  printf 'review-fixture-%s\n' 12345678 > finding.txt
  git add finding.txt
  # Act
  test-capture env PRE_COMMIT_HOME="$TEST_TMP/pre-commit" pre-commit run scan-secrets --config scripts/config/pre-commit.yaml
  # Assert
  assert-equal 0 "$TEST_STATUS" "committed history is clean"
  test-capture env PRE_COMMIT_HOME="$TEST_TMP/pre-commit" pre-commit run scan-secrets-staged --config scripts/config/pre-commit.yaml
  assert-equal 1 "$TEST_STATUS" "staged finding blocks commit"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "staged finding"
  git commit -q -m 'commit synthetic finding'
  git rm -q finding.txt
  test-capture env PRE_COMMIT_HOME="$TEST_TMP/pre-commit" pre-commit run scan-secrets --config scripts/config/pre-commit.yaml
  assert-equal 1 "$TEST_STATUS" "history finding blocks a deletion-only commit"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "historical finding"

  return 0
}

function test-scan-secrets-docker-respects-history-mode-ranges() {

  # Arrange
  create-scan-repository
  cd "$TEST_TMP/repo"
  printf 'review-fixture-%s\n' 12345678 > finding.txt
  git add finding.txt
  git commit -q -m 'add synthetic finding'
  git rm -q finding.txt
  git commit -q -m 'remove synthetic finding'
  # Branch history includes the finding, the last commit does not.
  test-capture env check=branch BRANCH_NAME=origin/main ./scripts/quality/scan-secrets.sh
  assert-equal 1 "$TEST_STATUS" "branch finding exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "review-fixture-rule" "branch finding"
  test-capture env check=last-commit ./scripts/quality/scan-secrets.sh
  assert-equal 0 "$TEST_STATUS" "last commit exit status"
  assert-contains "$TEST_STDOUT$TEST_STDERR" "no leaks found" "last commit result"

  return 0
}

# Create a repository with a deterministic rule for a synthetic finding.
function create-scan-repository() {

  quality-create-fixture-repo clean.txt || return "$?"
  cat > "$TEST_TMP/repo/scripts/config/gitleaks.toml" <<'CONFIG'
[[rules]]
id = "review-fixture-rule"
description = "Synthetic regression finding"
regex = '''review-fixture-[0-9]{8}'''
CONFIG
  git -C "$TEST_TMP/repo" add scripts/config/gitleaks.toml || return "$?"
  git -C "$TEST_TMP/repo" commit -q -m 'configure synthetic rule' || return "$?"

  return 0
}

# ==============================================================================

# Check whether the supplied argument represents a true boolean value.
# Arguments:
#   $1=[value to evaluate]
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
