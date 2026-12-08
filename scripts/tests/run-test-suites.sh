#!/usr/bin/env bash

set -euo pipefail

# Discover every shell test suite in the repository, run the suites in
# parallel and report each result in a stable order. A test suite is a file
# named '*.test.sh' that is tracked or untracked and not ignored, and a suite
# that is not executable fails. Paths remain NUL-safe throughout discovery and
# execution. Suites in submodules or nested repositories are found only when
# 'dir' points inside them.
#
# Usage:
#   $ [options] ./run-test-suites.sh
#
# Options:
#   dir=path      # Directory within a Git worktree, relative to the
#                 # repository's top-level directory or absolute, default is
#                 # 'scripts'
#   TEST_OWNER=all|template|repository  # Owner to run, default is 'all'
#   TEST_TIER=all|fast|slow             # Tier to run, default is 'all'
#   TEST_TEMPLATE=auto|true|false       # Run template suites when
#                 # TEST_OWNER=template, default is 'auto', which runs them
#                 # only when a Git remote points at the template's source
#                 # repository
#   QUALITY_GATE_RESULT_FILE=path
#                 # Optional absolute private verdict path supplied by the hook
#   VERBOSE=true  # Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - Every test suite passed
#   1 - At least one test suite failed, no test suite was found, or Git could
#       not search the directory
#   77 - Verification is incomplete solely because prerequisites are unavailable
#   Other - Non-zero statuses from temporary-file creation or sorting

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"

function main() {

  publish-result fail || return 1
  cd -P "$(git rev-parse --show-toplevel)" || return 1

  local dir=${dir:-scripts} owner=${TEST_OWNER:-all} tier=${TEST_TIER:-all}
  local template=${TEST_TEMPLATE:-auto} source="" reason=""
  local suite identity root suite_owner suite_tier excluded=0 rc=0
  local -a suites=() selected=() roots=()
  # shellcheck disable=SC2034 # Passed by name to suite-identity as its cache.
  local -A directories=() # NOSONAR
  case "$owner" in
    all|template|repository) ;;
    *) print-diagnostic error "Unknown TEST_OWNER '$owner'. Use all, template or repository."; return 1 ;;
  esac
  case "$tier" in
    all|fast|slow) ;;
    *) print-diagnostic error "Unknown TEST_TIER '$tier'. Use all, fast or slow."; return 1 ;;
  esac
  case "$template" in
    auto|true|false) ;;
    *) print-diagnostic error "Unknown TEST_TEMPLATE '$template'. Use auto, true or false."; return 1 ;;
  esac
  if [[ "$owner" != all ]]; then
    load-template-inventory roots source || rc=$?
    if [[ $rc -eq 77 ]]; then
      publish-result prerequisite || return 1
      return 77
    elif [[ $rc -ne 0 ]]; then
      return "$rc"
    fi
  fi
  if [[ "$owner" == template ]]; then
    template-suites-enabled reason "$template" "$source" || rc=$?
    if [[ $rc -eq 1 ]]; then
      echo "Template Bash suites skipped: $reason. Run them with: TEST_TEMPLATE=true make $(tier-target "$tier")"
      echo "Suites: 0, Passed: 0, Failed: 0"
      publish-result pass || return 1
      return 0
    elif [[ $rc -ne 0 ]]; then
      return 1
    fi
  fi
  find-test-suites suites "$dir" || return "$?"
  if [[ ${#suites[@]} -eq 0 && "$owner" == all && "$tier" == all ]]; then
    print-diagnostic error "No test suites found under '$dir'. Verification did not run. Check discovery with: git -C '$dir' ls-files --cached --others --exclude-standard -- '*.test.sh'"
    return 1
  fi
  for suite in "${suites[@]}"; do
    suite_owner=repository
    if [[ "$owner" != all ]]; then
      suite-identity identity directories "$suite" || return "$?"
      for root in "${roots[@]}"; do
        if [[ "$identity" == "$root/"* ]]; then suite_owner=template; break; fi
      done
      [[ "$suite_owner" == "$owner" ]] || continue
    fi
    suite_tier=fast
    [[ "$suite" == *.slow.test.sh ]] && suite_tier=slow
    if [[ "$tier" != all && "$tier" != "$suite_tier" ]]; then
      printf 'Other tier: %q\n' "$suite"
      excluded=$((excluded + 1))
    else
      selected+=("$suite")
    fi
  done
  if [[ "$tier" != all ]]; then printf 'Other tier: %s suite(s)\n' "$excluded"; fi
  if [[ ${#selected[@]} -eq 0 ]]; then
    if [[ "$owner" == repository && $excluded -eq 0 ]]; then
      echo "No repository Bash suites found"
    fi
    echo "Suites: 0, Passed: 0, Failed: 0"
  else
    run-test-suites "${selected[@]}" || return "$?"
  fi
  publish-result pass || return 1

  return 0
}

# Parse and validate the template inventory before selecting any suite.
# Arguments:
#   $1=[name reference of the root array]
#   $2=[name reference of the source repository, 'owner/repository']
function load-template-inventory() {

  local roots_name="$1"
  local -n source_ref="$2"
  local manifest=scripts/config/template-tests.yaml tmp tool tool_output rc=0
  # Passed by name to validate-template-inventory.
  local -a inventory=() # NOSONAR
  if [[ ! -f "$manifest" || ! -r "$manifest" ]]; then
    print-diagnostic error "Cannot read template inventory '$manifest'. Restore the template file."
    return 1
  fi
  for tool in yq jq; do
    tool_output=""
    if ! command -v "$tool" > /dev/null 2>&1 || ! tool_output="$("$tool" --version 2>&1)"; then
      printf 'PREREQUISITE: %s is unavailable. Check with: %s --version\n' "$tool" "$tool" >&2
      if [[ -n "$tool_output" ]]; then printf '%s\n' "$tool_output" >&2; fi
      return 77
    fi
  done
  tmp="$(mktemp -d)" || return 1
  if ! yq -o=json -I=0 '[... | select(tag == "!!map") | keys]' "$manifest" > "$tmp/keys" ||
    ! jq -se 'length == 1 and (.[0] | type == "array" and all(.[]; length == (unique | length)))' "$tmp/keys" > /dev/null ||
    ! yq -o=json -I=0 '.' "$manifest" > "$tmp/json" ||
    ! jq -se '
      length == 1 and (.[0] |
        type == "object" and (keys == ["roots", "source"]) and
        (.source | type == "string" and test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")) and
        (.roots | type == "array" and length > 0) and
        all(.roots[];
          type == "object" and (keys == ["path", "suites"]) and
          (.path | type == "string" and length > 0 and (contains("\u0000") | not)) and
          (.suites | type == "array" and all(.[];
            type == "string" and length > 0 and (contains("\u0000") | not)))) and
        ([.roots[].path] | length == (unique | length)) and
        ([.roots[].suites[]] | length > 0 and length == (unique | length)) and
        all(.roots[]; .path as $root | all(.suites[];
          startswith($root + "/") and endswith(".test.sh"))))' "$tmp/json" > /dev/null ||
    ! jq -j '.source' "$tmp/json" > "$tmp/source" ||
    ! jq -j '.roots[].path | ., "\u0000"' "$tmp/json" > "$tmp/roots" ||
    ! jq -j '.roots[].suites[] | ., "\u0000"' "$tmp/json" > "$tmp/suites"; then
    print-diagnostic error "Invalid template inventory '$manifest'. Check its YAML, roots and suite entries."
    rc=1
  else
    mapfile -d '' -t "$roots_name" < "$tmp/roots"
    # shellcheck disable=SC2034 # Writes the caller's source through a nameref.
    source_ref="$(< "$tmp/source")"
    # shellcheck disable=SC2034 # Consumed by name below.
    mapfile -d '' -t inventory < "$tmp/suites"
    validate-template-inventory "$roots_name" inventory || rc=$?
  fi
  rm -rf "$tmp" || {
    print-diagnostic error "Cannot remove inventory scratch directory '$tmp'."
    return 1
  }
  return "$rc"
}

# Decide whether template suites run. In 'auto' mode they run only when a Git
# remote URL of the worktree points at the source repository on GitHub, in
# HTTPS, SSH or SCP-like form, ignoring letter case and a '.git' suffix.
# Arguments:
#   $1=[name reference of the reason when the suites are skipped]
#   $2=[mode, 'auto', 'true' or 'false']
#   $3=[source repository, 'owner/repository']
# Returns:
#   0 - Template suites run
#   1 - Template suites are skipped
#   2 - Git could not read the remotes
function template-suites-enabled() {

  local -n skip_reason="$1"
  local mode="$2" source="${3,,}" remotes="" name url status=0
  case "$mode" in
    true) return 0 ;;
    false)
      # shellcheck disable=SC2034 # Writes the reason through a nameref.
      skip_reason="TEST_TEMPLATE=false"
      return 1
      ;;
  esac
  # Exit status 1 means no remote is configured, which is not an error.
  remotes="$(git config --get-regexp '^remote\..*\.url$')" || status=$?
  if [[ $status -gt 1 ]]; then
    print-diagnostic error "Cannot read the Git remotes to detect the template repository. Check with: git remote -v"
    return 2
  fi
  while read -r name url; do
    [[ -n "$name" ]] || continue
    url="${url,,}"
    url="${url%/}"
    url="${url%.git}"
    if [[ "$url" =~ ^https://([^@/]+@)?github\.com/(.+)$ ||
      "$url" =~ ^ssh://git@github\.com/(.+)$ ||
      "$url" =~ ^git@github\.com:(.+)$ ]] &&
      [[ "${BASH_REMATCH[-1]}" == "$source" ]]; then
      return 0
    fi
  done <<< "$remotes"
  # shellcheck disable=SC2034 # Writes the caller's reason through a nameref.
  skip_reason="no Git remote points at github.com/$3"

  return 1
}

# Print the Make target that runs a tier.
# Arguments:
#   $1=[tier, 'fast', 'slow' or 'all']
function tier-target() {

  case "$1" in
    fast) echo test ;;
    slow) echo test-slow ;;
    *) echo test-all ;;
  esac

  return 0
}

# Verify roots and compare the complete inventory with Git discovery.
# Arguments:
#   $1=[name reference of the roots]
#   $2=[name reference of the inventoried suites]
function validate-template-inventory() {

  local -n roots_ref="$1" inventory_ref="$2"
  local root other part path suite rc=0
  local -a components=() found=() discovered=()
  local -A expected=() actual=()
  for root in "${roots_ref[@]}"; do
    if [[ "$root" != scripts/* || "$root" == */ || "$root" == *//* ]]; then
      print-diagnostic error "Invalid template root '$root'. Use a directory below scripts/."
      return 1
    fi
    IFS=/ read -r -d '' -a components < <(printf '%s\0' "$root")
    path=""
    for part in "${components[@]}"; do
      path="${path:+$path/}$part"
      if [[ "$part" == . || "$part" == .. || -L "$path" || ! -d "$path" ]]; then
        print-diagnostic error "Invalid template root '$root': '$path' must be a real directory without symlinks."
        return 1
      fi
    done
    for other in "${roots_ref[@]}"; do
      if [[ "$root" != "$other" && "$root" == "$other/"* ]]; then
        print-diagnostic error "Overlapping template roots '$root' and '$other'."
        return 1
      fi
    done
  done
  for suite in "${inventory_ref[@]}"; do expected["$suite"]=1; done
  for root in "${roots_ref[@]}"; do
    found=()
    find-test-suites found "$root" || return "$?"
    for suite in "${found[@]}"; do
      actual["$suite"]=1
      discovered+=("$suite")
    done
  done
  for suite in "${inventory_ref[@]}"; do
    if [[ ! ${actual["$suite"]+set} ]]; then
      print-diagnostic error "Template suite '$suite' is missing or not discoverable. Restore it or update the template inventory."
      rc=1
    fi
  done
  for root in "${roots_ref[@]}"; do
    for suite in "${discovered[@]}"; do
      if [[ "$suite" == "$root/"* && ! ${expected["$suite"]+set} ]]; then
        print-diagnostic error "Uninventoried suite '$suite' in template root '$root'. Move repository suites to a repository-owned folder."
        rc=1
      fi
    done
  done
  return "$rc"
}

# Resolve a suite to an identity relative to the current worktree. Git reports
# the directory as the file system stores it, so another spelling on a
# case-insensitive file system resolves to the same identity. A suite in a
# nested repository keeps an absolute identity.
# Arguments:
#   $1=[name reference of the result]
#   $2=[name reference of the directory identity cache]
#   $3=[suite path]
function suite-identity() {

  local -n result_identity="$1" directory_cache="$2"
  local suite="$3" directory toplevel prefix
  directory="${suite%/*}"
  if [[ ! ${directory_cache["$directory"]+set} ]]; then
    toplevel="$(git -C "$directory" rev-parse --show-toplevel && printf /)" || return 1
    prefix="$(git -C "$directory" rev-parse --show-prefix && printf /)" || return 1
    toplevel="${toplevel%$'\n/'}"
    prefix="${prefix%$'\n/'}"
    if [[ "$toplevel" == "$PWD" ]]; then
      directory_cache["$directory"]="$prefix"
    else
      directory_cache["$directory"]="$toplevel/$prefix"
    fi
  fi
  # shellcheck disable=SC2034 # Writes the caller's result through a nameref.
  result_identity="${directory_cache["$directory"]}${suite##*/}"
  return 0
}

# Collect the tracked and non-ignored untracked test suites under a directory,
# unique and sorted by byte order, as paths that start with the directory. Skip
# paths that no longer exist and fail if Git cannot search the whole directory.
# Arguments:
#   $1=[name reference of the output array]
#   $2=[directory to search]
function find-test-suites() {

  local -n result="$1" || return "$?"
  local dir="$2" base="${2%/}" tmp suite path rc=0
  tmp="$(mktemp -d)" || {
    print-diagnostic error "cannot create discovery scratch directory. Verification did not run. Diagnose with: mktemp -d"
    return 1
  }
  if list-test-suites "$dir" "$tmp/list"; then
    while IFS= read -r -d '' suite; do
      path="$base/$suite"
      if [[ "$path" == -* ]]; then
        path="./$path"
      fi
      if [[ -f "$path" ]]; then
        result+=("$path")
      fi
    done < "$tmp/list" || rc=$?
  else
    rc=$?
  fi
  rm -rf "$tmp" || {
    print-diagnostic error "cannot remove discovery scratch directory '$tmp'. Inspect with: ls -ld '$tmp'"
    return 1
  }

  return "$rc"
}

# Write the test suites Git lists under a directory to a file, NUL-delimited,
# unique and sorted by byte order, relative to the directory.
# Arguments:
#   $1=[directory to search]
#   $2=[file to write]
function list-test-suites() {

  local dir="$1" list="$2" err="$2.err" rc=0
  env -u GIT_GLOB_PATHSPECS -u GIT_NOGLOB_PATHSPECS \
    -u GIT_LITERAL_PATHSPECS -u GIT_ICASE_PATHSPECS \
    git -C "$dir" ls-files -z --cached --others --exclude-standard -- '*.test.sh' \
    > "$list" 2> "$err" || rc=$?
  # Git only warns about a directory it cannot read, so any message is a failure
  if [[ $rc -ne 0 || -s "$err" ]]; then
    cat "$err" >&2
    print-diagnostic error "cannot search $dir for test suites. Verification did not run. Diagnose with: git -C '$dir' ls-files --cached --others --exclude-standard -- '*.test.sh'"
    return 1
  fi
  # A conflicted path is listed once for each index stage
  LC_ALL=C sort -zu -o "$list" "$list" || {
    print-diagnostic error "cannot sort discovered suites in '$list'. Verification did not run. Diagnose with: sort --version"
    return 1
  }

  return 0
}

# Run test suites in parallel, then print each suite's output in the given
# order.
# Arguments:
#   $@=[test suite paths]
function run-test-suites() {

  local logs suite rc reason message i=0 failed=0 unavailable=0
  local -a pids=() paths=("$@") failures=()
  logs="$(mktemp -d)" || {
    print-diagnostic error "cannot create suite log directory. Verification did not run. Diagnose with: mktemp -d"
    return 1
  }
  # shellcheck disable=SC2064
  trap "rm -rf '$logs'" EXIT

  for suite in "${paths[@]}"; do
    # 'env' keeps the runner's own variables and the quality gate's mode out of
    # the suite and reports a suite that cannot run as 126
    env -u dir -u suites -u TEST_OWNER -u TEST_TEMPLATE -u TEST_TIER \
      -u QUALITY_GATE_RESULT_FILE -u QUALITY_GATE_ACTIVE \
      -u QUALITY_GATE_CHANGED_FILES "$suite" > "$logs/$i.log" 2>&1 < /dev/null &
    pids+=("$!")
    i=$((i + 1))
  done

  for i in "${!paths[@]}"; do
    set +e
    wait "${pids[$i]}"
    rc=$?
    set -e
    echo "== ${paths[$i]} =="
    cat "$logs/$i.log" || return 1
    if [[ -n "$(tail -c 1 "$logs/$i.log")" ]]; then
      echo
    fi
    if [[ $rc -ne 0 ]]; then
      reason="$(awk '/^(ERROR|FAILED|ASSERTION FAILED)/ { print; exit }' "$logs/$i.log" || true)"
      failures+=("${paths[$i]}: ${reason:-exit code $rc}")
      if [[ $rc -eq 77 ]]; then
        echo "UNAVAILABLE: ${paths[$i]} (exit code $rc)"
        unavailable=$((unavailable + 1))
      else
        echo "FAILED: ${paths[$i]} (exit code $rc)"
        failed=$((failed + 1))
        printf 'ERROR: suite %q exited with status %s. Verification failed. Diagnose with: VERBOSE=true %q\n' "${paths[$i]}" "$rc" "${paths[$i]}"
        if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
          print-diagnostic error "Test suite failed: ${paths[$i]}: ${reason:-exit code $rc}"
        fi
        if [[ $rc -eq 126 || $rc -eq 127 ]]; then
          printf -v message 'cannot execute suite %q. Verification failed. Inspect its mode and interpreter with: ls -l %q' "${paths[$i]}" "${paths[$i]}"
          print-diagnostic error "$message"
        fi
      fi
    fi
  done

  printf 'Suites: %s, Passed: %s, Failed: %s' "${#paths[@]}" "$((${#paths[@]} - failed - unavailable))" "$failed"
  if [[ $unavailable -gt 0 ]]; then printf ', Unavailable: %s' "$unavailable"; fi
  printf '\n'
  rm -rf "$logs" || {
    print-diagnostic error "cannot remove suite logs '$logs'. Cleanup failed. Inspect with: ls -ld '$logs'"
    return 1
  }
  trap - EXIT
  if [[ $failed -gt 0 || $unavailable -gt 0 ]]; then
    if [[ $unavailable -gt 0 ]]; then
      echo "Suites requiring attention:"
    else
      echo "Failed suites:"
    fi
    for reason in "${failures[@]}"; do
      echo "  - $reason"
    done
    if [[ $failed -eq 0 ]]; then
      printf 'PREREQUISITE: %s suite(s) could not complete because prerequisites are unavailable. Verification remains unknown. Review the detailed diagnostics above and rerun: TEST_OWNER=%q TEST_TIER=%q dir=%q bash scripts/tests/run-test-suites.sh\n' "$unavailable" "${TEST_OWNER:-all}" "${TEST_TIER:-all}" "${dir:-scripts}"
      publish-result prerequisite || return 1
      return 77
    fi
    return 1
  fi

  return 0
}

# Write a private aggregate verdict when the hook supplies an absolute path.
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
    print-diagnostic error "cannot publish test-suite verdict to '$file'. Verification cannot be classified. Inspect the destination with: ls -ld '${file%/*}' '$file'"
    return 1
  fi

  return 0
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
