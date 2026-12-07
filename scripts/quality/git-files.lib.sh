#!/usr/bin/env bash

set -euo pipefail

# Collect existing Git paths for a quality check. Source this file from the
# repository root.
#
# Usage:
#   $ source ./scripts/quality/git-files.lib.sh
#
# Check modes:
#   all                   # Every tracked file
#   staged-changes        # Files added or changed in the index
#   working-tree-changes  # Files changed in the working tree but not yet staged
#   branch                # Files added or changed since the resolved branch
#                         # fork point, including staged and unstaged changes
#   quality-gate          # Files in the quality gate's changed-file list, as
#                         # 'quality-collect-gate-files' describes. Checks
#                         # select it with 'quality-check-mode'
#
# Notes:
#   1) Only paths that exist as regular files are returned. Untracked files are
#      never returned, except in 'quality-gate' mode.
#   2) Checks read each returned path from the working tree, so in
#      'staged-changes' mode they also see unstaged edits to a staged file.
#      pre-commit stashes those edits before its hooks run.
#   3) 'quality-remove-ignored-paths' drops the paths that a check's ignore
#      file matches, with Git's ignore rules read from the repository root.
#   4) 'quality-collect-gate-files' reads the quality gate's changed-file list
#      instead of asking Git. It may return untracked files. It never returns a
#      path with a symbolic link anywhere in it, and it fails on paths that
#      leave the repository. In 'quality-gate' mode the pathspec is used as a
#      Bash pattern, where '*' also matches '/'.

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"
# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/git-base.lib.sh"

# Run Git without caller pathspec overrides. The collector requests NUL output.
# Arguments:
#   $@=[Git subcommand and arguments]
function quality-git-paths() {

  env -u GIT_GLOB_PATHSPECS -u GIT_NOGLOB_PATHSPECS \
    -u GIT_LITERAL_PATHSPECS -u GIT_ICASE_PATHSPECS git "$@"

  return $?
}

# Collect unique, existing paths selected by the requested check mode.
# Arguments:
#   $1=[name reference of output array]
#   $2=[check mode]
#   $3=[optional Git pathspec, empty for every path]
#   $4=[optional name reference of an array for the paths that the change set
#     deletes, including the old paths of renamed files, whether or not they
#     exist in the working tree]
function quality-collect-git-files() {

  # Before any local, so the caller's array names cannot be shadowed
  if [[ ${2:-} == quality-gate ]]; then
    quality-collect-gate-files "$1" "${3:-}" "${4:-}" || return "$?"
    return 0
  fi
  local -n result="$1" || return "$?"
  local check_mode="$2" deleted_name="${4:-}"
  local file status list_file rc=0 fork_point
  # shellcheck disable=SC2034 # Filled by quality-resolve-base by name.
  local base_ref # NOSONAR
  local -a pathspec=()
  local -A seen=()
  if [[ -n "$deleted_name" ]]; then
    local -n quality_deleted_paths="$deleted_name" || return "$?"
  fi
  if [[ -n "${3:-}" ]]; then
    pathspec=(-- "$3")
  fi
  list_file="$(mktemp)" || return "$?"

  # Renames are listed as a deletion and an addition, so both paths are seen
  case $check_mode in
    all)
      quality-git-paths ls-files -z "${pathspec[@]}" > "$list_file" || rc=$?
      ;;
    staged-changes)
      quality-git-paths diff --diff-filter=ACMRTD --no-renames --name-status -z --cached "${pathspec[@]}" > "$list_file" || rc=$?
      ;;
    working-tree-changes)
      quality-git-paths diff --diff-filter=ACMRTD --no-renames --name-status -z "${pathspec[@]}" > "$list_file" || rc=$?
      ;;
    branch)
      if quality-resolve-base base_ref fork_point; then
        quality-git-paths diff --diff-filter=ACMRTD --no-renames --name-status -z "$fork_point" "${pathspec[@]}" > "$list_file" || rc=$?
      else
        rc=$?
      fi
      ;;
    *)
      print-diagnostic error "Unrecognised check mode: '$check_mode'. Use check=all, check=staged-changes, check=working-tree-changes, check=branch"
      rc=126
      ;;
  esac
  if [[ $rc -ne 0 ]]; then
    rm -f "$list_file"
    return "$rc"
  fi

  status=''
  while IFS= read -r -d '' file; do
    # Diff modes print each status and path as two NUL-terminated fields
    if [[ "$check_mode" != all ]]; then
      status="$file"
      IFS= read -r -d '' file || break
    fi
    [[ -z "${seen[$file]:-}" ]] || continue
    seen["$file"]=1
    [[ "$file" == -* ]] && file="./$file"
    # A path deleted only from the index can still exist, untracked
    if [[ "$status" == D ]]; then
      [[ -z "$deleted_name" ]] || quality_deleted_paths+=("$file")
    elif [[ -f "$file" ]]; then
      result+=("$file")
    fi
  done < "$list_file"
  rm -f "$list_file"

  return 0
}

# Collect existing regular files from the NUL-separated list that the quality
# gate names in QUALITY_GATE_CHANGED_FILES. Deleted paths are reported
# separately when asked for. Paths with a symbolic link anywhere in them are
# skipped. An invalid list, a path outside the repository, a changed directory
# or an unreadable file fails the collection, so a check never claims to cover
# paths it could not process.
# Arguments:
#   $1=[name reference of output array]
#   $2=[optional Bash pattern that a path must match, empty for every path]
#   $3=[optional name reference of an array for the listed paths that no
#     longer exist]
function quality-collect-gate-files() {

  local -n quality_gate_paths="$1" || return "$?"
  local pattern="${2:-*}" deleted_name="${3:-}" list="${QUALITY_GATE_CHANGED_FILES:-}" file=''
  local -a quality_gate_selected=() quality_gate_gone=()
  if [[ -z $list || ! -f $list || -L $list || ! -r $list ]]; then
    print-diagnostic error "QUALITY_GATE_CHANGED_FILES must name a readable NUL-separated changed-file list when the quality gate is active. Run the check with check=working-tree-changes to check manually."
    return 1
  fi
  while IFS= read -r -d '' file; do
    if [[ -z $file || $file == /* || $file == .. || $file == ../* || $file == */../* || $file == */.. ]]; then
      print-diagnostic error "QUALITY_GATE_CHANGED_FILES contains an invalid path"
      return 1
    fi
    # shellcheck disable=SC2053 # The pattern is a glob on purpose.
    [[ $file == $pattern ]] || continue
    if quality-has-symbolic-link "$file"; then
      continue
    fi
    if [[ -d $file ]]; then
      print-diagnostic error "Cannot identify changed files inside directory '$file'. Check it separately before finishing."
      return 1
    fi
    [[ $file != -* ]] || file="./$file"
    if [[ ! -e $file ]]; then
      quality_gate_gone+=("$file")
      continue
    fi
    [[ -f $file ]] || continue
    if [[ ! -r $file ]]; then
      print-diagnostic error "Cannot read changed file '$file'."
      return 1
    fi
    quality_gate_selected+=("$file")
  done < "$list"
  if [[ -n $file ]]; then
    print-diagnostic error "QUALITY_GATE_CHANGED_FILES must contain NUL-separated paths"
    return 1
  fi
  # shellcheck disable=SC2034 # Returned to the caller by name.
  quality_gate_paths+=("${quality_gate_selected[@]}")
  if [[ -n $deleted_name ]]; then
    local -n quality_gate_deleted="$deleted_name" || return "$?"
    # shellcheck disable=SC2034 # Returned to the caller by name.
    quality_gate_deleted+=("${quality_gate_gone[@]}")
  fi

  return 0
}

# Succeed when a relative path is a symbolic link or passes through one.
# Arguments:
#   $1=[path]
function quality-has-symbolic-link() {

  local path="${1#./}" prefix=''
  [[ ! -L $path ]] || return 0
  while [[ $path == */* ]]; do
    prefix+="${path%%/*}"
    path="${path#*/}"
    [[ ! -L $prefix ]] || return 0
    prefix+=/
  done

  return 1
}

# Remove from an array the paths that are symbolic links or pass through one.
# A tool that rewrites them would change their targets, which may lie outside
# the repository.
# Arguments:
#   $1=[name reference of the path array]
function quality-remove-symbolic-links() {

  local -n quality_link_paths="$1" || return "$?"
  local path
  local -a kept=()
  for path in "${quality_link_paths[@]}"; do
    quality-has-symbolic-link "$path" || kept+=("$path")
  done
  quality_link_paths=("${kept[@]}")

  return 0
}

# Print the check mode to use: 'quality-gate' while the quality gate runs the
# check, so it reads only the gate's changed-file list, otherwise the requested
# mode.
# Arguments:
#   $1=[requested check mode]
function quality-check-mode() {

  if [[ ${QUALITY_GATE_ACTIVE:-} == 1 ]]; then
    printf 'quality-gate\n'
  else
    printf '%s\n' "$1"
  fi

  return 0
}

# Remove from an array the paths that an ignore file matches. The file
# uses Git's ignore syntax, read from the repository root, unlike tools such as
# Prettier that read patterns relative to the ignore file. A missing file
# removes nothing. Paths keep the form they had, including a leading './'.
# Arguments:
#   $1=[name reference of the path array]
#   $2=[ignore file, relative to the repository root]
function quality-remove-ignored-paths() {

  local -n quality_filtered_paths="$1" || return "$?"
  local ignore_file="$2" path list_file rc=0
  local -a kept=()
  local -A ignored=()
  [[ -f "$ignore_file" && ${#quality_filtered_paths[@]} -gt 0 ]] || return 0
  list_file="$(mktemp)" || return "$?"
  quality-git-paths ls-files -z --cached --others --ignored \
    --exclude-from="$ignore_file" > "$list_file" || rc=$?
  if [[ $rc -eq 0 ]]; then
    while IFS= read -r -d '' path; do
      ignored["$path"]=1
    done < "$list_file"
  fi
  rm -f "$list_file"
  [[ $rc -eq 0 ]] || return "$rc"
  for path in "${quality_filtered_paths[@]}"; do
    [[ -n "${ignored["${path#./}"]:-}" ]] || kept+=("$path")
  done
  quality_filtered_paths=("${kept[@]}")

  return 0
}
