#!/usr/bin/env bash

set -euo pipefail

# Run the fast test aggregate for the agent quality gate and publish one
# verdict for all of it. Targets attached to 'test' run through Make, with the
# fast Bash leaves held back. Each Bash leaf then runs with its own private
# verdict. Only Bash leaves can report missing prerequisites, so any other
# failure is a genuine failure.
#
# Usage:
#   $ [options] ./run-gate-tests.sh make-command...
#
# Arguments:
#   make-command  # Make invocation that reaches the root Makefile, for example
#                 # 'make -C . -f Makefile'
#
# Options:
#   QUALITY_GATE_RESULT_FILE=path
#                 # Optional absolute private verdict path supplied by the hook
#   VERBOSE=true  # Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - Every part of the fast test aggregate passed
#   1 - At least one part failed, or the script could not run
#   77 - Verification is incomplete solely because prerequisites are unavailable

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"

function main() {

  publish-result fail || return 1
  cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." || return 1
  if [[ $# -eq 0 ]]; then
    print-diagnostic error "run-gate-tests.sh needs the Make command to run. Use: make test-quality-gate"
    return 1
  fi

  local owner outcome scratch failed=0 unavailable=0
  scratch="$(mktemp -d)" || {
    print-diagnostic error "cannot create a verdict directory. Verification did not run. Diagnose with: mktemp -d"
    return 1
  }
  # shellcheck disable=SC2064
  trap "rm -rf '$scratch'" EXIT
  # The fast Bash leaves are assumed done here, and run below with verdicts
  env -u QUALITY_GATE_RESULT_FILE "$@" \
    --assume-old=test-template-fast --assume-old=test-bash-fast test || failed=1
  for owner in template repository; do
    run-fast-leaf outcome "$owner" "$scratch/$owner"
    case "$outcome" in
      pass) ;;
      prerequisite) unavailable=1 ;;
      *) failed=1 ;;
    esac
  done
  rm -rf "$scratch" || {
    print-diagnostic error "cannot remove verdict directory '$scratch'. Cleanup failed. Inspect with: ls -ld '$scratch'"
    return 1
  }
  trap - EXIT

  if [[ $failed -ne 0 ]]; then
    echo "Fast tests failed. Review the failures above, then rerun: make test-quality-gate"
    return 1
  fi
  if [[ $unavailable -ne 0 ]]; then
    echo "PREREQUISITE: fast Bash suites could not run because prerequisites are unavailable. Review the diagnostics above, then rerun: make test-quality-gate"
    publish-result prerequisite || return 1
    return 77
  fi
  publish-result pass || return 1

  return 0
}

# Run the fast Bash suites of one owner and classify the outcome from the exit
# status and the runner's private verdict together.
# Arguments:
#   $1=[name reference of the outcome: 'pass', 'prerequisite' or 'fail']
#   $2=[owner, 'template' or 'repository']
#   $3=[private verdict file path]
function run-fast-leaf() {

  local -n leaf_outcome="$1"
  local owner="$2" file="$3" verdict="" rc=0
  TEST_OWNER="$owner" TEST_TIER=fast QUALITY_GATE_RESULT_FILE="$file" \
    ./scripts/tests/run-test-suites.sh || rc=$?
  if [[ -f "$file" ]]; then
    verdict="$(< "$file")"
  fi
  # shellcheck disable=SC2034 # Writes the caller's outcome through a nameref.
  if [[ $rc -eq 0 && $verdict == pass ]]; then
    leaf_outcome=pass
  elif [[ $rc -eq 77 && $verdict == prerequisite ]]; then
    leaf_outcome=prerequisite
  else
    leaf_outcome=fail
  fi

  return 0
}

# Write the aggregate verdict when the hook supplies an absolute path.
# Arguments:
#   $1=[protocol value to write]
function publish-result() {

  local value="$1" file="${QUALITY_GATE_RESULT_FILE-}"
  [[ ${QUALITY_GATE_RESULT_FILE+x} ]] || return 0
  if [[ "$file" != /* ]]; then
    print-diagnostic error "QUALITY_GATE_RESULT_FILE must be an absolute path, got '$file'. No trustworthy verdict can be published. Check with: declare -p QUALITY_GATE_RESULT_FILE"
    return 1
  fi
  if ! printf '%s\n' "$value" > "$file"; then
    print-diagnostic error "cannot publish the fast test verdict to '$file'. Verification cannot be classified. Inspect the destination with: ls -ld '${file%/*}' '$file'"
    return 1
  fi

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
