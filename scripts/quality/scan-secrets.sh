#!/usr/bin/env bash

set -euo pipefail

# Scan the codebase and its Git history for hard-coded secrets. It runs in
# Docker by default, or natively when FORCE_USE_DOCKER=false and Gitleaks
# is installed.
#
# Usage:
#   $ [options] ./scripts/quality/scan-secrets.sh
#
# Options:
#   check={all,staged-changes,working-tree-changes,branch,whole-history,
#          last-commit}
#                                       # Check mode, default is 'whole-history'
#   BRANCH_NAME=base-branch             # Local base for the branch mode,
#                                       # chosen automatically when unset, as
#                                       # './scripts/quality/git-base.lib.sh'
#                                       # describes
#   FORCE_USE_DOCKER=false              # Opt out of Docker when Gitleaks is
#                                       # installed
#   QUALITY_GATE_ACTIVE=1               # Scan only the files in
#                                       # QUALITY_GATE_CHANGED_FILES instead
#                                       # of check
#   QUALITY_GATE_CHANGED_FILES=path     # Readable NUL-separated list,
#                                       # required when the gate is active, as
#                                       # './scripts/quality/git-files.lib.sh'
#                                       # describes
#   VERBOSE=true                        # Show all the executed commands,
#                                       # default is 'false'
#
# Exit codes:
#   0 - No leaks present
#   1 - Leaks encountered, or the gate file list or one of its paths is invalid
#   126 - The check mode is not recognised
#   Other - Git, Gitleaks, Docker or image pull failures
#
# Check modes:
#   all                   # staged-changes, working-tree-changes and branch
#                         # together
#   staged-changes        # Changes staged for commit
#   working-tree-changes  # Working tree files, including untracked ones
#   branch                # Commits on this branch since the resolved base ref
#   whole-history         # Every commit on every branch
#   last-commit           # The most recent commit only
#
# Notes:
#   1) The quality gate's files are copied to a private folder in the
#      repository's quality gate state folder, as Gitleaks cannot take a file
#      list. That folder is inside the repository, so a container runtime
#      that shares the repository shares it too. The copy is removed when the
#      scan ends or is stopped.
#   2) Natively, the Gitleaks binary is resolved with 'mise which' from the
#      repository root when mise manages it, as a mise shim run from the
#      private folder could not find the pinned version.

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/git-files.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../docker/docker.lib.sh"

# The private copy of the quality gate's files while they are scanned
GATE_SCAN_DIR=""

# Run secret scanning in the requested check mode(s).
function main() {

  cd "$(git rev-parse --show-toplevel)"

  if [[ ${QUALITY_GATE_ACTIVE:-} == 1 ]]; then
    run-gate-check || return "$?"
    return 0
  fi

  local check=${check:-whole-history}
  case $check in
    "all")
      # 'all' aggregates the three local-change checks. Every sub-check runs
      # and the overall result fails if any of them find a leak. The real
      # exit code is preserved instead of being collapsed, so a genuine
      # tool failure (e.g. an unrecognised mode or a Docker error) isn't
      # mistaken for "leaks found".
      local rc=0
      run-check staged-changes || rc=$?
      run-check working-tree-changes || rc=$?
      run-check branch || rc=$?
      return "$rc"
      ;;
    "staged-changes" | "working-tree-changes" | "branch" | "whole-history" | "last-commit")
      run-check "$check"
      ;;
    *)
      print-diagnostic error "Unrecognised check mode: '$check'. Use check=all, check=staged-changes, check=working-tree-changes, check=branch, check=whole-history, check=last-commit"
      return 126
      ;;
  esac

  return 0
}

# Scan the existing files selected by the quality gate in a single run. They
# are copied to a private folder, as Gitleaks cannot take a file list. The copy
# is removed when the scan ends or is stopped.
function run-gate-check() {

  local file state rc=0
  local -a files=()
  quality-collect-gate-files files || return "$?"
  [[ ${#files[@]} -gt 0 ]] || return 0
  state="$(git rev-parse --git-path quality-gate)" || return "$?"
  [[ $state == /* ]] || state="$PWD/$state"
  mkdir -p -- "$state" || return "$?"
  GATE_SCAN_DIR="$(mktemp -d "$state/scan.XXXXXX")" || return "$?"
  trap remove-gate-scan-dir EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  for file in "${files[@]}"; do
    # A plain copy gets a fresh modification time, so the quality gate's
    # pruning of week-old state files never removes it during the scan
    mkdir -p -- "$GATE_SCAN_DIR/$(dirname -- "$file")" && cp -- "$file" "$GATE_SCAN_DIR/$file" || rc=$?
  done
  if [[ $rc -eq 0 ]]; then
    run-check gate-files "$GATE_SCAN_DIR" || rc=$?
  fi
  remove-gate-scan-dir
  trap - EXIT HUP INT TERM
  return "$rc"
}

# Remove the private copy of the quality gate's files, if there is one.
function remove-gate-scan-dir() {

  if [[ -n $GATE_SCAN_DIR ]]; then
    rm -rf -- "$GATE_SCAN_DIR"
    GATE_SCAN_DIR=""
  fi

  return 0
}

# Print the Gitleaks binary to run natively. A mise shim picks its version from
# the current folder, so mise resolves it here, from the repository root.
function gitleaks-binary() {

  local binary
  if command -v mise > /dev/null 2>&1 && binary="$(mise which gitleaks 2> /dev/null)" && [[ -x $binary ]]; then
    printf '%s\n' "$binary"
  else
    command -v gitleaks
  fi

  return 0
}

# Run a single secret-scanning check, natively or in Docker.
# Arguments:
#   $1=[check mode]
#   $2=[directory holding the files to scan for gate-files, optional]
function run-check() {

  local check="$1" scan="${2:-}" binary
  local -a args=()
  if command -v gitleaks > /dev/null 2>&1 && ! is-arg-true "${FORCE_USE_DOCKER:-true}"; then
    binary="$(gitleaks-binary)" || return "$?"
    get-gitleaks-args args "$check" "$PWD" || return "$?"
    # Running inside the scan directory keeps finding paths relative
    (cd "${scan:-.}" && run-gitleaks-natively "$binary" "${args[@]}") || return "$?"
  else
    get-gitleaks-args args "$check" /workdir || return "$?"
    run-gitleaks-in-docker /workdir "$check" "$scan" "${args[@]}" || return "$?"
  fi

  return 0
}

# Build the Gitleaks arguments and configuration for the current check.
# Arguments:
#   $1=[name of the caller's result array]
#   $2=[check mode]
#   $3=[project's top-level directory]
function get-gitleaks-args() {

  # shellcheck disable=SC2178
  local -n result="$1"
  local check="$2" dir="$3"
  result=()
  case $check in
    "staged-changes")
      result=(protect --source "$dir" --verbose --redact --staged)
      ;;
    "working-tree-changes")
      # `protect` only diffs tracked files against the index, so untracked
      # files are invisible to it. `detect --no-git` scans the working
      # directory as plain files instead, which also picks up untracked
      # files.
      result=(detect --no-git --source "$dir" --verbose --redact)
      ;;
    "gate-files")
      result=(detect --no-git --source . --verbose --redact)
      ;;
    "branch")
      # Scan only the commits unique to this branch, i.e. those reachable from
      # HEAD but not from the base branch. This keeps the scan scoped to the
      # work in progress and does not fail on secrets that live only on
      # unrelated branches another developer may have pushed.
      local base_ref
      # shellcheck disable=SC2034 # Filled by quality-resolve-base by name.
      local fork_point # NOSONAR
      quality-resolve-base base_ref fork_point || return "$?"
      result=(detect --source "$dir" --verbose --redact --log-opts "${base_ref}..HEAD")
      ;;
    "whole-history")
      # Scan every commit on every branch (Gitleaks' default `git log --all`
      # traversal). This is the most thorough mode and the default.
      result=(detect --source "$dir" --verbose --redact)
      ;;
    "last-commit")
      result=(detect --source "$dir" --verbose --redact --log-opts -1)
      ;;
    *)
      print-diagnostic error "Unrecognised check mode: '$check'. Use check=staged-changes, check=working-tree-changes, check=branch, check=whole-history, check=last-commit"
      return 126
      ;;
  esac
  # Include base line file if it exists
  if [[ -f "$PWD/scripts/config/.gitleaks-baseline.json" ]]; then
    result+=(--baseline-path "$dir/scripts/config/.gitleaks-baseline.json")
  fi
  # Include the config file
  result+=(--config "$dir/scripts/config/gitleaks.toml")
  # Include ignore file if it exists
  if [[ -f "$PWD/scripts/config/.gitleaksignore" ]]; then
    result+=(--gitleaks-ignore-path "$dir/scripts/config/.gitleaksignore")
  fi

  return 0
}

# Run Gitleaks natively.
# Arguments:
#   $1=[Gitleaks binary]
#   $@=[Gitleaks arguments]
function run-gitleaks-natively() {

  local binary="$1"
  shift
  # Isolate from the caller's global/system git config (e.g. a customised
  # `log.date` format breaks gitleaks' git-log parsing and silently drops the
  # commit hash from findings), so results match the Docker image's git
  # defaults regardless of the developer machine's configuration.
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null "$binary" "$@" || return "$?"

  return 0
}

# Run Gitleaks in a Docker container.
# Arguments:
#   $1=[directory to mount as a volume]
#   $2=[check mode]
#   $3=[directory of files to scan for gate-files, empty otherwise]
#   $@=[Gitleaks arguments]
function run-gitleaks-in-docker() {

  local dir="$1" check="$2" scan="$3" git_dir common_dir rc=0 i
  shift 3
  local -a scan_args=("$@") git_args=()
  local -a docker_args=(run --rm --platform "$DOCKER_PLATFORM"
    --network none --volume "$PWD:$dir:ro" --workdir "$dir")
  if [[ "$check" == gate-files ]]; then
    docker_args+=(--volume "$scan:/scan:ro" --workdir /scan)
  fi
  if [[ "$check" != working-tree-changes && "$check" != gate-files ]]; then
    git_dir="$(git rev-parse --absolute-git-dir)" || return "$?"
    common_dir="$(git rev-parse --path-format=absolute --git-common-dir)" || return "$?"
    # Linked worktrees keep their index and shared history outside the checkout.
    docker_args+=(--volume "$git_dir:/gitdir:ro"
      --volume "$common_dir:/gitcommon:ro"
      --env GIT_DIR=/gitdir --env GIT_COMMON_DIR=/gitcommon
      --env "GIT_WORK_TREE=$dir")
    # Match the Git command used by Gitleaks, including the requested range.
    case "$check" in
      staged-changes) git_args=(diff -U0 --no-ext-diff --staged .) ;;
      whole-history) git_args=(log -p -U0 --full-history --all --diff-filter=tuxdb) ;;
      last-commit) git_args=(log -p -U0 -1) ;;
      branch)
        for ((i = 0; i < ${#scan_args[@]}; i++)); do
          if [[ "${scan_args[i]}" == --log-opts && $((i + 1)) -lt ${#scan_args[@]} ]]; then
            git_args=(log -p -U0 "${scan_args[i+1]}")
            break
          fi
        done
        if [[ ${#git_args[@]} -eq 0 ]]; then
          print-diagnostic error "Missing Git history range for secret scanning"
          return 1
        fi
        ;;
      *)
        print-diagnostic error "Unrecognised check mode: '$check'"
        return 126
        ;;
    esac
  fi

  local image
  image=$(name=ghcr.io/gitleaks/gitleaks docker-get-image-version-and-pull) || return "$?"
  if [[ "$check" != working-tree-changes && "$check" != gate-files ]]; then
    docker "${docker_args[@]}" --entrypoint git "$image" \
      "${git_args[@]}" > /dev/null || rc=$?
    if [[ $rc -ne 0 ]]; then
      print-diagnostic error "Cannot read Git history in the secret-scanning container"
      return "$rc"
    fi
  fi
  docker "${docker_args[@]}" "$image" "$@" || return "$?"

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
