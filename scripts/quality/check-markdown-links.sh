#!/usr/bin/env bash

set -euo pipefail

# Check that links in Markdown files resolve. It runs in Docker by default, or
# natively when FORCE_USE_DOCKER=false and lychee is installed.
#
# Usage:
#   $ [options] ./scripts/quality/check-markdown-links.sh
#
# Options:
#   check={all,staged-changes,working-tree-changes,branch}
#       Check mode, default is 'working-tree-changes'
#   BRANCH_NAME=base-branch
#       Local base for the branch mode, chosen automatically when unset, as
#       './scripts/quality/git-base.lib.sh' describes
#   FORCE_USE_DOCKER=false
#       Opt out of Docker when lychee is installed
#   VERBOSE=true
#       Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - All links are valid
#   1 - Lychee failed to run, or the branch to compare with is not found
#   2 - Broken links found
#   126 - The check mode is not recognised
#   Other - Non-zero statuses from Git, lychee, Docker or image pulls
#
# Notes:
#   1) Check modes select existing Markdown files known to Git, as described in
#      './scripts/quality/git-files.lib.sh'. With QUALITY_GATE_ACTIVE=1, the
#      quality gate's changed-file list replaces check and can include
#      untracked files.
#   2) The lychee configuration is in './scripts/config/lychee.toml'. For more
#      information, see https://github.com/lycheeverse/lychee

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/git-files.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../docker/docker.lib.sh"

# Run markdown links checks in native or Docker mode.
function main() {

  cd "$(git rev-parse --show-toplevel)"

  local -a files=()
  quality-collect-git-files files "$(quality-check-mode "${check:-working-tree-changes}")" '*.md' || return "$?"

  if [[ ${#files[@]} -gt 0 ]]; then
    if command -v lychee > /dev/null 2>&1 && ! is-arg-true "${FORCE_USE_DOCKER:-true}"; then
      run-lychee-natively "${files[@]}" || return "$?"
    else
      run-lychee-in-docker "${files[@]}" || return "$?"
    fi
  fi

  return 0
}

# Escape glob metacharacters in paths for Lychee's input expansion.
# Arguments:
#   $1=[name reference of the output array]
#   $@=[file paths]
function escape-lychee-path-globs() {

  local -n escaped_paths="$1" || return "$?"
  shift
  local file escaped character i
  for file in "$@"; do
    escaped=''
    for ((i = 0; i < ${#file}; i++)); do
      character="${file:i:1}"
      case "$character" in
        '[') escaped+='[[]' ;;
        ']') escaped+='[]]' ;;
        '*') escaped+='[*]' ;;
        '?') escaped+='[?]' ;;
        *) escaped+="$character" ;;
      esac
    done
    escaped_paths+=("$escaped")
  done

  return 0
}

# Run lychee natively.
# Arguments:
#   $@=[files to check]
function run-lychee-natively() {

  local -a escaped_files=()
  escape-lychee-path-globs escaped_files "$@" || return "$?"

  lychee \
    --config "$PWD/scripts/config/lychee.toml" \
    --no-progress \
    --quiet \
    -- \
    "${escaped_files[@]}" || return "$?"

  return 0
}

# Run lychee in a Docker container.
# Arguments:
#   $@=[files to check]
function run-lychee-in-docker() {

  local image
  image=$(name=lycheeverse/lychee docker-get-image-version-and-pull) || return "$?"

  local -a escaped_files=()
  escape-lychee-path-globs escaped_files "$@" || return "$?"

  docker run --rm --platform "$DOCKER_PLATFORM" \
    --network none \
    --volume "$PWD":/workdir:ro \
    --workdir /workdir \
    "$image" \
      --config /workdir/scripts/config/lychee.toml \
      --no-progress \
      --quiet \
      -- \
      "${escaped_files[@]}" || return "$?"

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
