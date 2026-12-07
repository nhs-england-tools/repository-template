#!/usr/bin/env bash

set -euo pipefail

# Check that files follow the EditorConfig rules defined in '.editorconfig'. It
# runs in Docker by default, or natively when FORCE_USE_DOCKER=false and
# editorconfig-checker is installed.
#
# Usage:
#   $ [options] ./scripts/quality/check-file-format.sh
#
# Options:
#   check={all,staged-changes,working-tree-changes,branch}
#       Check mode, default is 'working-tree-changes'
#   dry_run=true
#       List the files to check without checking them, default is 'false'
#   BRANCH_NAME=base-branch
#       Local base for the branch mode, chosen automatically when unset, as
#       './scripts/quality/git-base.lib.sh' describes
#   FORCE_USE_DOCKER=false
#       Opt out of Docker when editorconfig-checker is installed
#   VERBOSE=true
#       Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - All selected files are formatted correctly, or no files need checking
#   1 - Files are not formatted correctly, or the branch to compare with is not
#       found
#   126 - The check mode is not recognised
#   Other - Non-zero statuses from Git, EditorConfig Checker, Docker or image
#           pulls
#
# Notes:
#   1) Check modes select existing files known to Git, as described in
#      './scripts/quality/git-files.lib.sh'. With QUALITY_GATE_ACTIVE=1, the
#      quality gate's changed-file list replaces check and can include
#      untracked files.
#   2) Exclusions are Go/RE2 regular expressions in
#      './scripts/config/editorconfig-checker.json', matched against paths
#      relative to the repository root. Escape literal dots and anchor patterns,
#      for example '^docs/generated/'. Empty selections print 'No files to
#      check' and skip EditorConfig Checker.
#   3) Enable EditorConfig in your IDE. For Visual Studio Code, the
#      'editorconfig.editorconfig' extension is listed in
#      './.vscode/extensions.json'.

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/git-files.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../docker/docker.lib.sh"

# Check file format in native or Docker mode.
function main() {

  cd "$(git rev-parse --show-toplevel)"

  local -a files=() dry_run_opt=()
  quality-collect-git-files files "$(quality-check-mode "${check:-working-tree-changes}")" || return "$?"
  if [[ ${#files[@]} -eq 0 ]]; then
    echo "No files to check"
    return 0
  fi
  if is-arg-true "${dry_run:-false}"; then
    dry_run_opt=(--dry-run)
  fi

  if command -v editorconfig-checker > /dev/null 2>&1 && ! is-arg-true "${FORCE_USE_DOCKER:-true}"; then
    run-editorconfig-natively "${dry_run_opt[@]}" -- "${files[@]}" || return "$?"
  else
    run-editorconfig-in-docker "${dry_run_opt[@]}" -- "${files[@]}" || return "$?"
  fi

  return 0
}

# Run editorconfig-checker natively.
# Arguments:
#   $@=[checker options, then '--' and the paths to check]
function run-editorconfig-natively() {

  editorconfig-checker \
    -config "$PWD/scripts/config/editorconfig-checker.json" \
    "$@" || return "$?"

  return 0
}

# Run editorconfig-checker in a Docker container.
# Arguments:
#   $@=[checker options, then '--' and the paths to check]
function run-editorconfig-in-docker() {

  local image
  image=$(name=mstruebing/editorconfig-checker docker-get-image-version-and-pull) || return "$?"
  # Forward the variables that select the output format and colour natively
  docker run --rm --platform "$DOCKER_PLATFORM" \
    --network none \
    --env GITHUB_ACTIONS \
    --env NO_COLOR \
    --volume "$PWD":/check:ro \
    --workdir /check \
    "$image" \
      editorconfig-checker -config /check/scripts/config/editorconfig-checker.json "$@" || return "$?"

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
