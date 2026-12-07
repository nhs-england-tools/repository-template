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
#   QUALITY_GATE_ACTIVE=1               # Scan only QUALITY_GATE_CHANGED_FILES
#   QUALITY_GATE_CHANGED_FILES=path     # NUL-separated paths for the gate
#   VERBOSE=true                        # Show all the executed commands,
#                                       # default is 'false'
#
# Exit codes:
#   0 - No leaks present
#   1 - Leaks encountered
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

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/git-base.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../docker/docker.lib.sh"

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

# Scan the existing files selected by the quality gate.
function run-gate-check() {

  local list="${QUALITY_GATE_CHANGED_FILES:-}" file='' rc=0
  local -a files=()
  if [[ -z $list || ! -f $list || -L $list || ! -r $list ]]; then
    print-diagnostic error "QUALITY_GATE_CHANGED_FILES must name a readable NUL-separated changed-file list. Run make scan-secrets check=working-tree-changes to check manually."
    return 1
  fi
  while IFS= read -r -d '' file; do
    if [[ -z $file || $file == /* || $file == .. || $file == ../* || $file == */../* || $file == */.. ]]; then
      print-diagnostic error "QUALITY_GATE_CHANGED_FILES contains an invalid path"
      return 1
    fi
    if [[ -d $file && ! -L $file ]]; then
      print-diagnostic error "Cannot identify changed files inside directory '$file'. Scan it separately before finishing."
      return 1
    fi
    [[ -f $file && ! -L $file ]] || continue
    if [[ ! -r $file ]]; then
      print-diagnostic error "Cannot read changed file '$file' for secret scanning."
      return 1
    fi
    [[ $file != -* ]] || file="./$file"
    files+=("$file")
  done < "$list"
  if [[ -n $file ]]; then
    print-diagnostic error "QUALITY_GATE_CHANGED_FILES must contain NUL-separated paths"
    return 1
  fi
  for file in "${files[@]}"; do
    run-check gate-file "$file" || rc=$?
  done
  return "$rc"
}

# Run a single secret-scanning check, natively or in Docker.
# Arguments:
#   $1=[check mode]
#   $2=[file path for gate-file, optional]
function run-check() {

  local check="$1" file="${2:-}"
  local -a args=()
  if command -v gitleaks > /dev/null 2>&1 && ! is-arg-true "${FORCE_USE_DOCKER:-true}"; then
    get-gitleaks-args args "$check" "$PWD" "$file" || return "$?"
    run-gitleaks-natively "${args[@]}" || return "$?"
  else
    get-gitleaks-args args "$check" /workdir "$file" || return "$?"
    run-gitleaks-in-docker /workdir "$check" "${args[@]}" || return "$?"
  fi

  return 0
}

# Build the Gitleaks arguments and configuration for the current check.
# Arguments:
#   $1=[name of the caller's result array]
#   $2=[check mode]
#   $3=[project's top-level directory]
#   $4=[file path for gate-file, optional]
function get-gitleaks-args() {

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
    "gate-file")
      result=(detect --no-git --source "$4" --verbose --redact)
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
#   $@=[Gitleaks arguments]
function run-gitleaks-natively() {

  # Isolate from the caller's global/system git config (e.g. a customised
  # `log.date` format breaks gitleaks' git-log parsing and silently drops the
  # commit hash from findings), so results match the Docker image's git
  # defaults regardless of the developer machine's configuration.
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null gitleaks "$@" || return "$?"

  return 0
}

# Run Gitleaks in a Docker container.
# Arguments:
#   $1=[directory to mount as a volume]
#   $2=[check mode]
#   $@=[Gitleaks arguments]
function run-gitleaks-in-docker() {

  local dir="$1" check="$2" git_dir common_dir rc=0 i
  shift 2
  local -a scan_args=("$@") git_args=()
  local -a docker_args=(run --rm --platform "$DOCKER_PLATFORM"
    --network none --volume "$PWD:$dir:ro" --workdir "$dir")
  if [[ "$check" != working-tree-changes && "$check" != gate-file ]]; then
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
  if [[ "$check" != working-tree-changes && "$check" != gate-file ]]; then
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
