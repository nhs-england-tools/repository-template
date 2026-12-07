#!/usr/bin/env bash

set -euo pipefail

# Run the quality gates listed in 'scripts/config/quality-gates.yaml', each a
# Make target, when a Copilot agent finishes a turn and on demand. It is
# registered as a Copilot command hook in '.github/hooks/quality-gate.json', and
# 'make quality-gate' runs the same gates for a developer. A gate that fails
# makes the agent continue with a short report, at most 'max_blocks' times per
# turn.
#
# Usage:
#   $ ./scripts/quality/quality-gate.sh hook {prompt,stop}
#                                             # Hook event JSON arrives on stdin
#   $ [options] ./scripts/quality/quality-gate.sh run
#   $ ./scripts/quality/quality-gate.sh list
#   $ [options] ./scripts/quality/quality-gate.sh pause
#   $ ./scripts/quality/quality-gate.sh resume
#
# Options:
#   scope={changed,all}          # 'changed' skips a gate whose 'paths' match no
#                                # changed file, default is 'changed'
#   hours=1..8                   # Length of a pause, default is '1'
#   QUALITY_GATE_BUDGET=seconds  # Override the Stop hook budget in the config
#   VERBOSE=true                 # Show all the executed commands, default is
#                                # 'false'
#
# Exit codes:
#   0   - The command succeeded, 'hook' returns 0 once it has read the event
#   1   - A blocking gate failed or could not run, jq or yq cannot run, or an
#         option is invalid
#   2   - The gate configuration is invalid, or a Copilot hook reports a warning
#   126 - The command or scope is not recognised
#
# Notes:
#   1) A turn starts with the first prompt after the agent last finished. The
#      hook records a baseline then and keeps it when more prompts arrive
#      before the agent finishes, such as a subagent's prompt or the next one
#      after a cancelled turn. At the stop it runs no gate when the turn changed
#      nothing, and only the gates whose 'paths' match a changed path. It
#      stores the changed paths with hashes of their contents and modes, never
#      the prompt.
#   2) The hook reads the gate list and its rules from the commit at the start
#      of the turn, so a change or a commit made during the turn applies from
#      the next one. 'run' and 'list' read the working tree.
#   3) State is kept in '$(git rev-parse --git-path quality-gate)', which is per
#      worktree and never tracked. 'pause' writes a file there that makes the
#      hook skip the gates for the given hours, from the next prompt on.
#   4) Each gate receives a private QUALITY_GATE_RESULT_FILE path. Only an
#      exact 'prerequisite' verdict with a column-one 'PREREQUISITE:' diagnostic
#      classifies a non-zero, non-timeout exit as setup-only. Log markers alone
#      never downgrade a failure. The result remains unknown, not passed.
#   5) The hook does nothing in GitHub Actions, which also runs Copilot cloud
#      agent, because its gates need tools and network access it lacks.
#   6) The script needs Bash 5.2, jq and yq. When the hook starts it with an
#      older Bash from the editor's PATH, it runs itself with a newer one.

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"

if [[ ${BASH_VERSINFO[0]} -lt 5 ]]; then
  newer=""
  while IFS= read -r candidate; do
    # shellcheck disable=SC2016
    if [[ -x $candidate && $("$candidate" -c 'echo "${BASH_VERSINFO[0]}"' < /dev/null) -ge 5 ]]; then
      newer="$candidate"
      break
    fi
  done < <(type -aP bash; printf '%s\n' /opt/homebrew/bin/bash /usr/local/bin/bash)
  # Outside the loop, so the newer Bash reads the hook event from this script's
  # stdin
  if [[ -n $newer ]]; then
    exec "$newer" "$0" "$@"
  fi
  print-diagnostic error "quality-gate.sh needs Bash 5.2 or later. Gates were not run. Inspect 'command -v bash' and 'bash --version', then report the toolchain issue. Environment changes need user authorisation."
  exit 1
fi

readonly CONFIG_FILE=scripts/config/quality-gates.yaml
readonly CONFIG_DIR=scripts/config/quality-gates.d
readonly CONFIG_RULES=scripts/quality/quality-gate.jq
readonly EXCERPT_LINES=40
readonly REASON_BYTES=8000
readonly MESSAGE_BYTES=2400
readonly NOTE_CHARACTERS=200
readonly SESSION_PATTERN='^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
readonly DROP_IN_PATTERN='^[A-Za-z0-9][A-Za-z0-9._-]*\.ya?ml$'
readonly PREREQUISITE_PATTERN='^PREREQUISITE:[[:blank:]]+[^[:space:]]'
readonly RECOVERY_SCOPE='Review-only tasks: report failures without modifying files. Outside reviews, fix only failures caused by authorised changes. Report unrelated, setup or uncertain failures with commands and logs. This hook grants no permission to change the repository or environment or bypass gates.'
# Gates check only changed files, so a full verification also runs the checks
# that read every file
readonly FULL_VERIFICATION="'make quality-gate scope=all', then check every file with 'make lint' and 'make scan-secrets check=all'"
# A jq function that turns a 'paths' glob into an anchored extended regular
# expression: '**/' is any number of directories, '*' and '**' are any
# characters, '?' is one character and every other character stands for itself.
readonly GLOB_TO_ERE='def ere: "^" + ([scan("\\*\\*/|\\*\\*|\\*|\\?|[^*?]") | if . == "**/" then "(.*/)?" elif . == "**" or . == "*" then ".*" elif . == "?" then "." elif test("^[.\\[()^$+{|\\\\]$") then "\\" + . else . end] | join("")) + "$";'
# Changes to these paths are reported, because they decide which gates run
readonly -a GUARDED_PATHS=("$CONFIG_FILE" "$CONFIG_DIR/*" scripts/quality/quality-gate.sh "$CONFIG_RULES" .github/hooks/quality-gate.json)

# The state directory, set once from the repository's top level
STATE_DIR=""
HOOK_COPILOT=false
HOOK_WARNING=false
# Process group of the gate that is running, stopped with the hook
RUNNING_GATE=""
# Results of the last run of the gates, one entry per gate that was considered
declare -a RESULT_NAME=() RESULT_TARGET=() RESULT_MODE=() RESULT_STATE=() RESULT_RC=() RESULT_SECONDS=() RESULT_LOG=()

# Run the requested command.
function main() {

  local command="${1:-}"
  cd "$(git rev-parse --show-toplevel)"
  STATE_DIR="$(git rev-parse --git-path quality-gate)"
  [[ $STATE_DIR == /* ]] || STATE_DIR="$PWD/$STATE_DIR"
  case $command in
    hook)
      case "${2:-}" in
        '' | prompt | stop) ;;
        *)
          print-diagnostic error "Unrecognised hook event: '$2'. Use prompt or stop."
          return 126
          ;;
      esac
      if is-github-actions; then
        cat > /dev/null
        echo '{}'
        return 0
      fi
      if ! prepare-tools; then
        cat > /dev/null
        return 1
      fi
      handle-hook "${2:-}" || return "$?"
      if [[ $HOOK_COPILOT == true && $HOOK_WARNING == true ]]; then
        return 2
      fi
      ;;
    run)
      prepare-tools || return "$?"
      run-command "${scope:-changed}" || return "$?"
      ;;
    list)
      prepare-tools || return "$?"
      list-command || return "$?"
      ;;
    pause)
      pause-command "${hours:-1}" || return "$?"
      ;;
    resume)
      resume-command || return "$?"
      ;;
    *)
      print-diagnostic error "Unrecognised command: '$command'. Use one of: hook, run, list, pause, resume. Gates were not run. Inspect 'make quality-gate-list' and verify with 'make quality-gate'. $RECOVERY_SCOPE"
      return 126
      ;;
  esac

  return 0
}

# Succeed in GitHub Actions, which also runs Copilot cloud agent. Its sandbox
# sets COPILOT_AGENT_PROMPT, which is tested only for presence.
function is-github-actions() {

  if [[ ${GITHUB_ACTIONS:-} == true || -n ${COPILOT_AGENT_PROMPT+set} ]]; then
    return 0
  fi

  return 1
}

# Put the mise shims first on PATH, as 'scripts/init.mk' does for recipes, and
# check that jq and yq run. A shim exists even when mise.toml is not trusted or
# the tool is not installed, so finding the command is not enough. Another
# program called 'yq' cannot read YAML the way mikefarah yq 4 does.
function prepare-tools() {

  local shims version tool resolved
  if command -v mise > /dev/null 2>&1 && shims="$(mise activate bash --shims 2> /dev/null | sed -n 's/^export PATH="\([^:]*\):.*/\1/p')" && [[ -n $shims ]]; then
    PATH="$shims:$PATH"
    export PATH
  fi
  for tool in jq yq; do
    resolved="$(command -v "$tool")" || resolved='not found on PATH'
    if ! version="$("$tool" --version 2>&1)"; then
      print-diagnostic error "the quality gate cannot run $tool ($resolved). Gates were not run. Inspect 'command -v $tool' and '$tool --version' in $PWD. Tool output: ${version:0:$NOTE_CHARACTERS}. Report the setup issue before any environment change, then verify with 'make quality-gate'. $RECOVERY_SCOPE"
      return 1
    fi
  done
  if [[ $version != *mikefarah/yq*'version v4.'* ]]; then
    print-diagnostic error "the quality gate needs mikefarah yq version 4. Found $resolved: ${version:0:$NOTE_CHARACTERS}. Gates were not run. Inspect 'command -v yq' and 'yq --version', report the mismatch, then verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  fi

  return 0
}

# ==============================================================================
# Hook

# Read the hook event and dispatch it. Only the event name, the session
# identifier, the re-entry flag and the subagent identifier are taken from the
# payload, so the prompt text never reaches a shell variable.
function handle-hook() {

  local fields event session active agent session_status copilot session_ok=false
  local requested_event="${1:-}"
  [[ -z $requested_event ]] || HOOK_COPILOT=true
  if ! fields="$(jq -ers --arg pattern "$SESSION_PATTERN" --arg requested "$requested_event" '
    if length != 1 or (.[0] | type) != "object" then error("invalid hook object") else .[0] end |
    (if has("sessionId") then .sessionId else .session_id end) as $id |
    (if $id == null or $id == "" then "missing"
      elif ($id | type) != "string" then "invalid"
      elif ($id | test($pattern + "\\z")) then "valid" else "invalid" end) as $status |
    [(if $requested == "prompt" then "UserPromptSubmit"
      elif $requested == "stop" then "Stop"
      elif .hook_event_name == "UserPromptSubmit" or .hook_event_name == "Stop" then .hook_event_name else "" end),
      (if $status == "valid" then $id else "" end),
      (.stop_hook_active == true or .stop_hook_active == "true"),
      ((.agent_id != null and .agent_id != "" and .agent_id != false) or
        (.agentId != null and .agentId != "" and .agentId != false)), $status,
      (has("hook_event_name") | not)] |
    map(tostring) | join("\u001f")' 2> /dev/null)"; then
    emit-allow "Quality gate: the hook payload is not valid JSON, so no gate ran and verification is unknown. Inspect the hook event source and verify with 'make quality-gate'."
    return 0
  fi
  IFS=$'\x1f' read -r event session active agent session_status copilot <<< "$fields"
  HOOK_COPILOT="$copilot"
  if is-session-id "$session"; then
    session_ok=true
  fi
  if [[ $fields != "$event"$'\x1f'"$session"$'\x1f'"$active"$'\x1f'"$agent"$'\x1f'"$session_status"$'\x1f'"$copilot" ||
    ( $event != UserPromptSubmit && $event != Stop && -n $event ) ||
    ( $active != true && $active != false ) || ( $agent != true && $agent != false ) ||
    ( $session_status != valid && $session_status != missing && $session_status != invalid ) ||
    ( $copilot != true && $copilot != false ) ||
    ( $session_status == valid && $session_ok != true ) ||
    ( $session_status != valid && -n $session ) ]]; then
    emit-allow "Quality gate: the decoded hook fields are invalid, so no gate ran and verification is unknown. Inspect the hook event source and verify with 'make quality-gate'."
    return 0
  fi
  # The Copilot harness marks events from inside a subagent, whose parent's stop
  # runs the gates
  if [[ $agent == true ]]; then
    emit-allow
    return 0
  fi
  case $event in
    UserPromptSubmit)
      record-baseline "$session" "$session_status" || return "$?"
      ;;
    Stop)
      handle-stop "$session" "$active" "$session_status" || return "$?"
      ;;
    *)
      emit-allow
      ;;
  esac

  return 0
}

# Succeed when the value is a safe session identifier. The C locale in a
# subshell compares bytes and leaves the caller's locale, which gates inherit,
# alone.
# Arguments:
#   $1=[session identifier]
function is-session-id() {

  local session_id="$1"
  (
    LC_ALL=C
    [[ $session_id =~ $SESSION_PATTERN ]]
  ) || return 1

  return 0
}

# Start a turn by storing the working tree state, unless a turn is already open
# because the agent has not finished since an earlier prompt.
# Arguments:
#   $1=[session identifier, empty when unknown]
function record-baseline() {

  local session="$1" session_status="$2" state="$STATE_DIR" action=baseline-recorded
  if ! create-state-dir; then
    emit-allow "Quality gate: cannot create its state directory $state, so no baseline was recorded. Inspect that path and verify with $FULL_VERIFICATION."
    return 0
  fi
  remove-old-state "$state"
  if [[ -z $session ]]; then
    note-hook "$state" UserPromptSubmit "$session" baseline-not-recorded "$session_status" not-evaluated none
    emit-allow "Quality gate: the session identifier is $session_status, so the hook cannot associate a baseline with this turn. A later stop uses all gates as a conservative fallback, not proof of edits. Inspect the hook session_id and verify with $FULL_VERIFICATION."
    return 0
  fi
  if [[ -n $session ]]; then
    if [[ -f $state/$session.baseline ]]; then
      action=turn-already-open
    else
      rm -f "$state/$session.blocks" "$state/$session.blocked" || {
        print-diagnostic warning "Quality gate: cannot reset $state/$session.blocks and $state/$session.blocked. The continuation count is unknown. Inspect those paths and verify with 'make quality-gate'. $RECOVERY_SCOPE"
      }
      if ! write-baseline "$state/$session.baseline"; then
        action=snapshot-failed
        note-hook "$state" UserPromptSubmit "$session" "$action" "$session_status" not-evaluated none
        emit-allow "Quality gate: cannot read the working tree for $state/$session.baseline. Change selection is unknown. Inspect 'git status --short' and verify with $FULL_VERIFICATION."
        return 0
      fi
    fi
  fi
  note-hook "$state" UserPromptSubmit "$session" "$action" "$session_status" not-evaluated none
  emit-allow

  return 0
}

# Write the working tree state atomically. When it cannot be read, write only
# the commit and a marker, which keeps the turn open, keeps the gate list of the
# start of the turn and makes the stop run every gate.
# Arguments:
#   $1=[baseline file]
function write-baseline() {

  local baseline_file="$1" tmp="" head
  if tmp="$(mktemp "$baseline_file.XXXXXX")" && snapshot-tree "$tmp" && mv "$tmp" "$baseline_file"; then
    return 0
  fi
  if [[ -n $tmp ]]; then
    rm -f "$tmp"
  fi
  head="$(git rev-parse --verify --quiet HEAD)" || head=none
  printf '=\t%s\0!\tunreadable\0' "$head" > "$baseline_file" || {
    print-diagnostic error "Quality gate: cannot write baseline $baseline_file. Change selection is unknown. Inspect that path and verify with $FULL_VERIFICATION. $RECOVERY_SCOPE"
  }

  return 1
}

# Remove state files and empty directories older than a week. A newer empty
# directory may belong to another session's gate that is about to write its log.
# Arguments:
#   $1=[state directory]
function remove-old-state() {

  local state_dir="$1"
  # '-delete' visits a directory after its files, so '-empty' sees them gone
  if ! find "$state_dir" -ignore_readdir_race -mindepth 1 \( -type f -mtime +7 -delete \) -o \( -type d -empty -mtime +7 -delete \); then
    print-diagnostic warning "Quality gate: cannot remove old state files from $state_dir. Retention is incomplete. Inspect that directory and 'make quality-gate' output. $RECOVERY_SCOPE"
  fi

  return 0
}

# Decide at the end of a turn whether to let the agent finish, using a scratch
# directory that is always removed.
# Arguments:
#   $1=[session identifier, empty when unknown]
#   $2=[stop_hook_active, 'true' when an earlier Stop hook already blocked this
#     turn]
function handle-stop() {

  local session="$1" active="$2" session_status="$3" scratch rc=0
  if ! scratch="$(make-temp -d)"; then
    emit-allow "Quality gate: cannot create a temporary directory under $STATE_DIR, so no gate ran and verification is unknown. Inspect that path and verify with 'make quality-gate'."
    return 0
  fi
  decide-stop "$session" "$active" "$scratch" "$session_status" || rc=$?
  rm -rf "$scratch" || {
    print-diagnostic warning "Quality gate: cannot remove scratch directory $scratch. Cleanup is incomplete, not evidence of a pass. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
  }

  return "$rc"
}

# Run the gates for the end of a turn and print the hook response. The turn ends
# unless a gate blocks, so the next prompt records a new baseline.
# Arguments:
#   $1=[session identifier] $2=[stop_hook_active] $3=[scratch directory]
#   $4=[session status]
function decide-stop() {

  local session="$1" active="$2" scratch="$3" state="$STATE_DIR" baseline="" pause=none config source start="" max_blocks blocks=0 budget="${QUALITY_GATE_BUDGET:-}"
  local session_status="$4" selection_reason=not-evaluated selection_scope=none
  local current="$scratch/current" changes="$scratch/changes" known=true guard_note="" notes message snapshot_ok=true selected fallback_base=""
  if ! create-state-dir; then
    emit-allow "Quality gate: cannot create its state directory $state, so no gate ran and verification is unknown. Inspect that path and verify with 'make quality-gate'."
    return 0
  fi
  if [[ -n $session ]]; then
    baseline="$state/$session.baseline"
  fi
  if [[ -f $state/paused ]]; then
    pause="$(pause-state "$state" "$baseline")"
  fi
  case $pause in
    until:*)
      finish-turn "$state" "$session"
      note-hook "$state" Stop "$session" paused "$session_status" "$selection_reason" "$selection_scope"
      emit-allow "Quality gate is paused until $(format-time "${pause#until:}"). Gates were not run, not passed. Pause state: $state/paused. When authorised, resume it with: make quality-gate-resume, then verify with 'make quality-gate'."
      return 0
      ;;
    during-turn)
      guard_note="The gate was paused during this turn, so the pause applies from the next prompt."
      ;;
    *) ;;
  esac
  if [[ -n $baseline && -f $baseline ]]; then
    start="$(snapshot-head "$baseline")"
  fi
  source="$(config-source "$start")"
  # Errors go to their own file, as a warning on stderr would corrupt the JSON
  if ! config="$(read-config "$source" "$scratch" 2> "$scratch/config-errors")"; then
    finish-turn "$state" "$session"
    note-hook "$state" Stop "$session" invalid-configuration "$session_status" "$selection_reason" "$selection_scope"
    emit-allow "Quality gate: no gate ran and verification is unknown. $(< "$scratch/config-errors") Inspect $CONFIG_FILE and $CONFIG_DIR from $(describe-source "$source" "$start") Verify with 'make quality-gate-list' and 'make quality-gate'."
    return 0
  fi
  if [[ $budget =~ ^[0-9]{1,6}$ ]] && (( 10#$budget > 0 )); then
    budget=$((10#$budget))
  elif ! budget="$(jq -er 'if has("budget") then .budget | select(type == "number" and . == floor and . >= 3 and . <= 119) | floor else 100 end' <<< "$config")"; then
    finish-turn "$state" "$session"
    note-hook "$state" Stop "$session" invalid-configuration "$session_status" "$selection_reason" "$selection_scope"
    emit-allow "Quality gate: the configured budget is invalid, so no gate ran and verification is unknown. Inspect $CONFIG_FILE and $CONFIG_DIR from $(describe-source "$source" "$start") Verify with 'make quality-gate-list' and 'make quality-gate'."
    return 0
  fi
  # Rules from the start of the turn may print a whole number as 1.0
  max_blocks="$(jq -r '.max_blocks | floor' <<< "$config")" || max_blocks=1
  [[ $max_blocks =~ ^[0-9]+$ ]] || max_blocks=1
  # Blocks are counted only across continuations, so a stop after a cancelled
  # continuation starts at zero
  if [[ $active == true ]]; then
    if [[ -z $session ]]; then
      note-hook "$state" Stop "$session" already-continued "$session_status" "$selection_reason" "$selection_scope"
      emit-allow "Quality gate not run: an earlier block already continued this turn. This is not a pass. Inspect $state/last-run.json and $state/logs, then run 'make quality-gate' to check."
      return 0
    fi
    if [[ -e $state/$session.blocks ]]; then
      blocks="$(cat "$state/$session.blocks")" || blocks=unknown
      if [[ ! $blocks =~ ^[0-9]{1,6}$ ]]; then
        finish-turn "$state" "$session"
        note-hook "$state" Stop "$session" block-count-unknown "$session_status" "$selection_reason" "$selection_scope"
        emit-allow "Quality gate not run: the continuation count in $state/$session.blocks is unreadable or invalid, so max_blocks cannot be enforced. This is not a pass. Inspect that path and $state/last-run.json, then run 'make quality-gate' to check."
        return 0
      fi
      blocks=$((10#$blocks))
    fi
  fi
  if (( blocks >= max_blocks )); then
    finish-turn "$state" "$session"
    note-hook "$state" Stop "$session" block-limit-reached "$session_status" "$selection_reason" "$selection_scope"
    emit-allow "Quality gate not run: it already blocked $blocks time(s) this turn. This is not a pass. Inspect $state/last-run.json and $state/logs, then run 'make quality-gate' to check."
    return 0
  fi

  snapshot-tree "$current" || snapshot_ok=false
  # A stop with no edit since the block would only repeat the same result
  if [[ $snapshot_ok == true && $active == true && -n $session && -f $state/$session.blocked ]] &&
    cmp -s "$state/$session.blocked" "$current"; then
    finish-turn "$state" "$session"
    note-hook "$state" Stop "$session" unchanged-since-block "$session_status" "$selection_reason" "$selection_scope"
    emit-allow "Quality gate not rerun: nothing changed since it blocked this turn, so its earlier result stands. This is not a pass. Report the failures recorded in $state/last-run.json and $state/logs, then run 'make quality-gate' when authorised."
    return 0
  fi
  if [[ $snapshot_ok == false ]]; then
    known=false
    selection_reason=snapshot-failed
    guard_note="${guard_note:+$guard_note }The working tree could not be read, so the hook ran every enabled gate."
  elif [[ -z $baseline || ! -f $baseline ]]; then
    known=false
    if [[ -z $session ]]; then
      selection_reason="$session_status-session-id"
      guard_note="${guard_note:+$guard_note }The session identifier is $session_status, so the hook cannot associate a baseline with this turn."
    else
      selection_reason=missing-baseline
      guard_note="${guard_note:+$guard_note }The baseline file is absent at Stop."
    fi
    guard_note+=" The hook ran every enabled gate as a conservative fallback, not proof of edits."
  elif baseline-unreadable "$baseline"; then
    known=false
    selection_reason=unreadable-baseline
    guard_note="${guard_note:+$guard_note }The working tree could not be read at the start of the turn, so the hook ran every enabled gate."
  elif cmp -s "$baseline" "$current"; then
    selection_reason=unchanged
    finish-turn "$state" "$session"
    note-hook "$state" Stop "$session" unchanged "$session_status" "$selection_reason" "$selection_scope"
    emit-allow "${guard_note:+Quality gate: $guard_note}"
    return 0
  elif ! diff-snapshots "$baseline" "$current" "$changes"; then
    known=false
    selection_reason=comparison-failed
    guard_note="${guard_note:+$guard_note }The changes of this turn could not be compared with its start, so the hook ran every enabled gate."
  fi

  if [[ $known == true ]]; then
    selection_reason=changed-files
    selection_scope=changed
    notes="$(changed-guarded-paths "$changes")"
    if [[ -n $notes ]]; then
      guard_note="${guard_note:+$guard_note }This turn changed quality gate files ($notes). $(describe-source "$source" "$start") Review that change."
    fi
    execute-gates "$config" "$changes" changed "$budget" false "$state/logs/${session:-hook}" ||
      guard_note="${guard_note:+$guard_note }Gate execution stopped early under $state/logs/${session:-hook}. Verification is unknown for the gates that did not run. Inspect that path and run 'make quality-gate'."
  else
    selection_scope=all
    # Without the turn's changes, a gate list that is not the start's may have
    # been changed in it
    if [[ $source != "$start" ]]; then
      guard_note="${guard_note:+$guard_note }$(describe-source "$source" "$start")"
    fi
    guard_note+=" Change selection is unknown. Inspect ${baseline:-$state} and 'git status --short', then verify with $FULL_VERIFICATION."
    # This turn's work is uncommitted, untracked or not yet pushed. After a Git
    # error, every tracked file is checked instead
    selected=""
    if collect-fallback-paths "$changes" fallback_base 2> /dev/null; then
      selected="$changes"
      if [[ -n $fallback_base ]]; then
        guard_note+=" Gates received the uncommitted, untracked and unpushed files, compared with $fallback_base."
      else
        guard_note+=" Gates received the uncommitted and untracked files. No upstream branch or origin/HEAD was found, so committed changes were not included."
      fi
    else
      guard_note+=" Git could not list the changed files, so gates received every tracked file."
    fi
    execute-gates "$config" "$selected" all "$budget" false "$state/logs/${session:-hook}" ||
      guard_note+=" Gate execution stopped early under $state/logs/${session:-hook}. Verification is unknown for the gates that did not run. Inspect that path and run 'make quality-gate scope=all'."
  fi
  write-last-run "$state" Stop "$session" "$session_status" "$selection_reason" "$selection_scope"
  notes="$(summary-notes)"
  if blocking-failure; then
    if [[ -n $session ]]; then
      printf '%s\n' "$((blocks + 1))" > "$state/$session.blocks" || {
        print-diagnostic warning "Quality gate: cannot write $state/$session.blocks. The continuation count is unknown. The failed gates still block. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
      }
      if [[ $snapshot_ok == true ]] && ! cp "$current" "$state/$session.blocked"; then
        print-diagnostic warning "Quality gate: cannot write $state/$session.blocked, so the next stop reruns the gates even without an edit. Inspect that path. $RECOVERY_SCOPE"
      fi
    fi
    note-hook "$state" Stop "$session" blocked "$session_status" "$selection_reason" "$selection_scope"
    emit-block "$(build-reason "$REASON_BYTES" true "$guard_note")" "$(build-reason "$MESSAGE_BYTES" false "$guard_note")"
    return 0
  fi
  finish-turn "$state" "$session"
  note-hook "$state" Stop "$session" allowed "$session_status" "$selection_reason" "$selection_scope"
  message="${notes:+$notes. }$guard_note"
  emit-allow "${message:+Quality gate: ${message% }}"

  return 0
}

# End the turn, so the next prompt records a new baseline.
# Arguments:
#   $1=[state directory] $2=[session identifier, empty when unknown]
function finish-turn() {

  local state_dir="$1" session="$2"
  if [[ -n $session ]]; then
    rm -f "$state_dir/$session.baseline" "$state_dir/$session.blocks" "$state_dir/$session.blocked" || {
      print-diagnostic warning "Quality gate: cannot close turn state $state_dir/$session.baseline, $state_dir/$session.blocks and $state_dir/$session.blocked. Turn tracking is unknown, not evidence of a pass. Inspect those paths and verify with $FULL_VERIFICATION. $RECOVERY_SCOPE"
    }
  fi

  return 0
}

# Print 'until:<epoch seconds>' when a pause applies to this stop, 'during-turn'
# when it was made after the turn started and so applies from the next prompt,
# or 'none'. Remove an expired pause.
# Arguments:
#   $1=[state directory] $2=[baseline of the turn, empty when unknown]
function pause-state() {

  local file="$1/paused" baseline="$2" expiry
  if [[ ! -f $file ]]; then
    echo none
    return 0
  fi
  expiry="$(cat "$file")" || expiry=unknown
  if [[ ! $expiry =~ ^[0-9]{1,12}$ ]] || (( 10#$expiry <= $(date +%s) )); then
    if [[ ! $expiry =~ ^[0-9]{1,12}$ ]]; then
      print-diagnostic warning "Quality gate: pause state $file is unreadable or invalid. No pause was applied and verification is not implied. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    fi
    rm -f "$file" || {
      print-diagnostic warning "Quality gate: cannot remove expired or invalid pause $file. Pause tracking is unknown, not evidence of a pass. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    }
    echo none
    return 0
  fi
  if [[ -n $baseline && -f $baseline && $file -nt $baseline ]]; then
    echo during-turn
    return 0
  fi
  echo "until:$((10#$expiry))"

  return 0
}

# Say where the hook read the gate list from.
# Arguments:
#   $1=[a commit, or 'working-tree']
#   $2=[commit at the start of the turn, 'none' before the first commit, empty
#     when unknown]
function describe-source() {

  local source="$1" turn_start="$2"
  if [[ -n $turn_start && $source == "$turn_start" ]]; then
    echo "The hook used the gate list from commit ${source:0:7}, where the turn started."
  elif [[ $source != working-tree ]]; then
    echo "The hook could not tell where the turn started, so it used the gate list from commit ${source:0:7}."
  elif [[ -n $turn_start ]]; then
    echo "No commit held the gate list when the turn started, so the hook used the working tree."
  else
    echo "No commit holds the gate list, so the hook used the working tree."
  fi

  return 0
}

# Write a record of the last hook event, for diagnosing the hook. It holds no
# prompt.
# Arguments:
#   $1=[state directory]
#   $2=[event name]
#   $3=[session identifier]
#   $4=[what the hook did] $5=[session status]
#   $6=[selection reason] $7=[selection scope]
function note-hook() {

  local state_dir="$1" event="$2" session="$3" action="$4" session_status="$5" selection_reason="$6" selection_scope="$7"
  local record tmp=""
  if ! record="$(jq -nc --arg event "$event" --arg session "$session" --arg action "$action" \
    --arg session_status "$session_status" --arg selection_reason "$selection_reason" --arg scope "$selection_scope" \
    '{time: (now | floor | todate), event: $event, session: $session, action: $action,
      session_status: $session_status, selection_reason: $selection_reason, scope: $scope}')"; then
    print-diagnostic warning "Quality gate: cannot encode $state_dir/last-hook.json. The event audit is incomplete. Inspect jq diagnostics and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 0
  fi
  if ! { tmp="$(mktemp "$state_dir/.last-hook.XXXXXX")" && printf '%s\n' "$record" > "$tmp" && [[ ! -d $state_dir/last-hook.json ]] && mv "$tmp" "$state_dir/last-hook.json"; }; then
    print-diagnostic warning "Quality gate: cannot write $state_dir/last-hook.json. The event audit is incomplete, not evidence of a pass. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
  fi
  if [[ -n $tmp ]]; then
    remove-files "$tmp" || audit-error "$tmp" 'temporary event cleanup failed'
  fi
  record-history "$state_dir" "$session" "$record" "$session_status"

  return 0
}

# Publish one immutable completed event before pruning its own namespace.
# Arguments:
#   $1=[state directory] $2=[validated session or empty] $3=[event JSON]
#   $4=[session status]
function record-history() {

  local state_dir="$1" session="$2" record="$3" session_status="$4"
  local directory="$state_dir/history" tmp="" published name
  if [[ -n $session ]]; then
    directory+="/sessions/$session"
  else
    directory+="/unidentified/$session_status"
  fi
  if ! mkdir -p "$directory"; then
    audit-error "$directory" 'event history could not be created'
    return 0
  fi
  if ! tmp="$(mktemp "$directory/.${EPOCHREALTIME//[!0-9]/}.$BASHPID.XXXXXX")"; then
    audit-error "$directory" 'event history could not be allocated'
    return 0
  fi
  name="${tmp##*/}"
  published="$directory/${name#.}.json"
  if ! { printf '%s\n' "$record" > "$tmp" && ln "$tmp" "$published"; }; then
    audit-error "$published" 'event history could not be published'
    rm -f "$tmp" || audit-error "$tmp" 'temporary history cleanup failed'
    return 0
  fi
  rm -f "$tmp" || audit-error "$tmp" 'temporary history cleanup failed'
  prune-history "$directory" "$published"

  return 0
}

# Keep the newest 50 readable completed events. Leave corrupt files for
# diagnosis.
# Arguments:
#   $1=[session history directory] $2=[fresh record, never pruned here]
function prune-history() {

  local history_dir="$1" fresh_record="$2" LC_ALL=C file excess index verdicts
  local -a records=("$history_dir"/*.json) completed=() arguments=()
  [[ -f ${records[0]} ]] || return 0
  # shellcheck disable=SC2016
  local predicate='
    def completed:
      length == 1 and (.[0] |
        type == "object" and
        (.time | type == "string") and
        (try (.time | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") and (fromdate | type == "number")) catch false) and
        (.session | type == "string") and
        (if .session_status == "valid" then (.session | test($pattern + "\\z"))
          else ((.session_status == "missing" or .session_status == "invalid") and .session == "") end) and
        (.selection_reason | IN("not-evaluated", "snapshot-failed", "missing-session-id", "invalid-session-id",
          "missing-baseline", "unreadable-baseline", "unchanged", "comparison-failed", "changed-files")) and
        (.scope | IN("none", "changed", "all")) and
        (if .event == "UserPromptSubmit" then
            (.action | IN("baseline-recorded", "baseline-not-recorded", "turn-already-open", "snapshot-failed"))
          elif .event == "Stop" then
            (.action | IN("paused", "invalid-configuration", "already-continued", "block-limit-reached", "block-count-unknown", "unchanged-since-block", "unchanged", "blocked", "allowed"))
          else false end));
    def validraw:
      if contains("\u0000") then false
      else try ([fromjson] | completed) catch false end;
  '
  for index in "${!records[@]}"; do
    arguments+=(--rawfile "record$index" "${records[index]}")
  done
  if ! verdicts="$(jq -nr --arg pattern "$SESSION_PATTERN" \
    --argjson count "${#records[@]}" "${arguments[@]}" "$predicate"'
      [range(0; $count) | $ARGS.named["record\(.)"] | validraw |
        if . then "1" else "0" end] | join("")' 2> /dev/null)"; then
    verdicts=""
  fi
  if [[ ${#verdicts} -ne ${#records[@]} || $verdicts == *[!01]* ]]; then
    audit-error "$history_dir" 'history validation failed; retrying individual events'
    verdicts=""
    for file in "${records[@]}"; do
      if jq -en --arg pattern "$SESSION_PATTERN" --rawfile record "$file" \
        "$predicate"'$record | validraw' > /dev/null 2>&1; then
        verdicts+='1'
      else
        verdicts+='0'
      fi
    done
  fi
  for index in "${!records[@]}"; do
    file="${records[index]}"
    if [[ ${verdicts:index:1} != 1 ]]; then
      audit-error "$file" 'existing event is unreadable or malformed'
    else
      completed+=("$file")
    fi
  done
  excess=$((${#completed[@]} - 50))
  for file in "${completed[@]}"; do
    if (( excess > 0 )) && [[ $file != "$fresh_record" ]]; then
      if rm -f -- "$file"; then
        excess=$((excess - 1))
      else
        audit-error "$file" 'history retention is incomplete'
      fi
    fi
  done

  return 0
}

# Report audit failures without changing the gate's allow or block decision.
# Arguments:
#   $1=[affected path] $2=[impact]
function audit-error() {

  local path="$1" impact="$2"
  print-diagnostic warning "Quality gate: $impact at $path. The audit is incomplete, not evidence of a pass. Inspect that path, its permissions and free space, and verify with 'make quality-gate'. $RECOVERY_SCOPE"

  return 0
}

# ==============================================================================
# Commands for developers

# Run the gates and print the result.
# Arguments:
#   $1=[scope]
function run-command() {

  local scope="$1" scratch rc=0
  case $scope in
    changed | all) ;;
    *)
      print-diagnostic error "Unrecognised scope: '$scope'. Use one of: changed, all. Gates were not run. Verify with 'make quality-gate scope=changed' or 'make quality-gate scope=all'. $RECOVERY_SCOPE"
      return 126
      ;;
  esac
  if [[ -n ${QUALITY_GATE_ACTIVE:-} ]]; then
    print-diagnostic error "quality-gate is running inside a gate. Nested gates were not run. Inspect $CONFIG_FILE and $CONFIG_DIR for recursive targets, report the configuration issue, then verify with 'make quality-gate' outside the gate. $RECOVERY_SCOPE"
    return 1
  fi
  scratch="$(make-temp -d)" || return "$?"
  run-gates "$scope" "$scratch" || rc=$?
  rm -rf "$scratch"

  return "$rc"
}

# Collect the changed paths, run the gates and print a table.
# Arguments:
#   $1=[scope] $2=[scratch directory]
function run-gates() {

  local scope="$1" changes="$2/changes" config state="$STATE_DIR"
  if ! config="$(load-config working-tree)"; then
    return 2
  fi
  create-state-dir || return "$?"
  collect-changed-paths "$changes" || {
    print-diagnostic error "Quality gate: change selection is unknown, so gates were not run. Inspect 'git status --short' and the Git errors above, then verify with $FULL_VERIFICATION. State: $state. $RECOVERY_SCOPE"
    return 1
  }
  execute-gates "$config" "$changes" "$scope" 0 true "$state/logs/run" || return "$?"
  write-last-run "$state" run "" not-applicable "manual-$scope" "$scope"
  summarise-results
  local notes
  notes="$(summary-notes)"
  if [[ -n $notes ]]; then
    printf '%s\n%s\n' "$notes" "$RECOVERY_SCOPE"
  fi
  if blocking-failure; then
    build-reason
  fi
  if run-failed; then
    return 1
  fi

  return 0
}

# Print the configured gates.
function list-command() {

  local config rows
  if ! config="$(load-config working-tree)"; then
    return 2
  fi
  rows="$(jq -r '.gates[] | [.name, .target, .mode, "\(.timeout | floor)s", ((if (.paths | length) == 0 then "all" else (.paths | join(" ")) end) + (if ((.exclude_paths // []) | length) == 0 then "" else " except " + (.exclude_paths | join(" ")) end)), .description] | @tsv' <<< "$config")" || {
    print-diagnostic error "Quality gate: cannot list the validated configuration from $CONFIG_FILE and $CONFIG_DIR. Gates were not run. Inspect the jq errors above and verify with 'make quality-gate-list'. $RECOVERY_SCOPE"
    return 2
  }
  printf '%s\n' "$rows" \
    | awk -F'\t' 'BEGIN { printf "%-22s %-22s %-6s %-8s %-24s %s\n", "NAME", "TARGET", "MODE", "TIMEOUT", "PATHS", "DESCRIPTION" } NF > 0 { printf "%-22s %-22s %-6s %-8s %-24s %s\n", $1, $2, $3, $4, $5, $6 }'

  return 0
}

# Make the hook skip the gates for a number of hours, from the next prompt on.
# Arguments:
#   $1=[hours from 1 to 8]
function pause-command() {

  local hours="$1" state="$STATE_DIR" expiry
  if [[ ! $hours =~ ^[1-8]$ ]]; then
    print-diagnostic error "hours must be a whole number from 1 to 8, for example: make quality-gate-pause hours=2. Pause unchanged. Inspect 'make quality-gate-list' and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  fi
  create-state-dir || return "$?"
  expiry=$(( $(date +%s) + hours * 3600 ))
  printf '%s\n' "$expiry" > "$state/paused" || {
    print-diagnostic error "Quality gate: cannot write $state/paused. Pause state is unknown. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  }
  echo "Quality gate paused from the next prompt until $(format-time "$expiry"). Paused gates are not passed. State: $state/paused. When authorised, resume it with: make quality-gate-resume, then verify with 'make quality-gate'."

  return 0
}

# Remove a pause.
function resume-command() {

  create-state-dir || return "$?"
  rm -f "$STATE_DIR/paused" || {
    print-diagnostic error "Quality gate: cannot remove $STATE_DIR/paused. Resume failed and gates were not run. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  }
  echo "Quality gate resumed. No gates ran during resume. Verify with 'make quality-gate'. State: $STATE_DIR/paused."

  return 0
}

# ==============================================================================
# Configuration

# Print the commit to read the gate configuration from: the one at the start of
# the turn, or HEAD when the start is unknown. Print 'working-tree' when that
# commit does not hold the gate list.
# Arguments:
#   $1=[commit at the start of the turn, 'none' before the first commit, empty
#     when unknown]
function config-source() {

  local commit="$1"
  if [[ -z $commit ]]; then
    commit="$(git rev-parse --verify --quiet HEAD)" || commit=none
  fi
  if [[ $commit != none ]] && git cat-file -e "$commit:$CONFIG_FILE" 2> /dev/null; then
    printf '%s\n' "$commit"
  else
    echo working-tree
  fi

  return 0
}

# Print the validated gate configuration as JSON, or why it is invalid.
# Arguments:
#   $1=[a commit to read the files and rules from, or 'working-tree']
function load-config() {

  local from="$1" scratch rc=0
  scratch="$(make-temp -d)" || return 2
  read-config "$from" "$scratch" || rc=$?
  rm -rf "$scratch"

  return "$rc"
}

# Read and validate the gate configuration. A commit without the rules file uses
# the working tree's rules.
# Arguments:
#   $1=[a commit, or 'working-tree']
#   $2=[scratch directory]
function read-config() {

  local from="$1" scratch="$2"
  local names="$scratch/names" rules="$CONFIG_RULES" file doc out rc=0 committed_rules=false
  local -a docs=() files=("$CONFIG_FILE")
  if [[ $from == working-tree && ! -f $CONFIG_FILE ]]; then
    print-diagnostic error "$CONFIG_FILE is missing. Gates were not run. Compare it with the repository template and report the missing configuration, then verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"
    return 2
  fi
  if ! list-drop-ins "$from" "$scratch/tree" committed_rules > "$names"; then
    print-diagnostic error "cannot list the files in $CONFIG_DIR. Gates were not run. Inspect that path and verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"
    return 2
  fi
  while IFS= read -r -d '' file; do
    if ! is-drop-in-name "${file##*/}"; then
      print-diagnostic error "$file: drop-in file names may use only ASCII letters, digits, '.', '_' and '-', and end in .yaml or .yml. Gates were not run. Report the configuration issue and verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"
      return 2
    fi
    files+=("$file")
  done < "$names"
  if [[ $committed_rules == true ]]; then
    rules="$scratch/rules.jq"
    git show "$from:$CONFIG_RULES" > "$rules" || {
      print-diagnostic error "cannot read $CONFIG_RULES from commit $from into $rules. Gates were not run. Inspect 'git show $from:$CONFIG_RULES' and verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"
      return 2
    }
  fi
  for file in "${files[@]}"; do
    if [[ $from == working-tree ]]; then
      doc="$(yq -o=json 'explode(.)' "$file")" || { print-diagnostic error "$file could not be read as valid YAML. Gates were not run. Inspect the parser output and verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"; return 2; }
    else
      doc="$(git show "$from:$file" | yq -o=json 'explode(.)' -)" || { print-diagnostic error "$file at commit ${from:0:7} could not be read as valid YAML. Gates were not run. Inspect 'git show $from:$file' and verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"; return 2; }
    fi
    docs+=("$doc")
  done
  out="$(printf '%s\n' "${docs[@]}" | jq -c -s -f "$rules" 2> "$scratch/errors")" || rc=$?
  if [[ $rc -ne 0 ]]; then
    out="$(< "$scratch/errors")"
    print-diagnostic error "gate configuration: ${out#jq: error (at *): }. Gates were not run. Inspect $CONFIG_FILE, $CONFIG_DIR and $rules, then verify with 'make quality-gate-list' and 'make quality-gate'. $RECOVERY_SCOPE"
    return 2
  fi
  printf '%s\n' "$out"

  return 0
}

# Succeed when a drop-in file name is plain ASCII, so a commit and the working
# tree, which may store other names in different Unicode forms, order it alike.
# The C locale in a subshell compares bytes and leaves the caller's locale
# alone.
# Arguments:
#   $1=[file name]
function is-drop-in-name() {

  local name="$1"
  (
    LC_ALL=C
    [[ $name =~ $DROP_IN_PATTERN ]]
  ) || return 1

  return 0
}

# Print the drop-in files, NUL-separated and in byte order of their names, the
# same for a commit and the working tree. Only regular '*.yaml' and '*.yml'
# files count, not dot files. The same inventory checks for committed rules.
# Arguments:
#   $1=[a commit, or 'working-tree']
#   $2=[scratch inventory file] $3=[committed-rules flag output variable]
# shellcheck disable=SC2034
function list-drop-ins() {

  local from="$1" inventory="$2" entry path
  local -n has_rules="$3"
  local -a drop_ins=()
  has_rules=false
  if [[ $from == working-tree ]]; then
    for path in "$CONFIG_DIR"/*.yaml "$CONFIG_DIR"/*.yml; do
      if [[ -f $path && ! -L $path ]]; then
        drop_ins+=("$path")
      fi
    done
  else
    git ls-tree -z "$from" -- "$CONFIG_DIR/" "$CONFIG_RULES" > "$inventory" || return "$?"
    while IFS= read -r -d '' entry; do
      path="${entry#*$'\t'}"
      if [[ $path == "$CONFIG_RULES" ]]; then
        has_rules=true
      elif [[ ${entry%% *} =~ ^100(644|755)$ && ${path##*/} != .* && $path =~ \.ya?ml$ ]]; then
        drop_ins+=("$path")
      fi
    done < "$inventory"
  fi
  if [[ ${#drop_ins[@]} -gt 1 ]]; then
    printf '%s\0' "${drop_ins[@]}" | LC_ALL=C sort -z || return "$?"
  elif [[ ${#drop_ins[@]} -eq 1 ]]; then
    printf '%s\0' "${drop_ins[0]}"
  fi

  return 0
}

# ==============================================================================
# Working tree state

# Create STATE_DIR, the directory that holds the hook's state, when needed.
function create-state-dir() {

  if [[ ! -d $STATE_DIR/logs ]] && ! mkdir -p "$STATE_DIR/logs"; then
    print-diagnostic error "Quality gate: cannot create $STATE_DIR/logs. State is unavailable and verification is unknown. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  fi

  return 0
}

# Create a temporary file, or a directory with -d, in the state directory, so
# the hook works when the system's temporary directory is unusable.
# Arguments:
#   $1=[-d for a directory, optional]
function make-temp() {

  create-state-dir || return "$?"
  mktemp "$@" "$STATE_DIR/tmp.XXXXXX" || {
    print-diagnostic error "Quality gate: cannot create temporary state under $STATE_DIR. Verification is unknown. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  }

  return 0
}

# Remove files, starting 'rm' only when at least one of them, or a link with
# its name, exists. 'rm -f' on absent files does nothing.
# Arguments:
#   $@=[files]
function remove-files() {

  local file
  for file in "$@"; do
    if [[ -e $file || -L $file ]]; then
      rm -f -- "$@"
      return "$?"
    fi
  done

  return 0
}

# Write the paths that differ from HEAD, or are tracked in a repository with no
# commit, and the untracked ones that Git does not ignore, NUL-separated and
# sorted.
# Arguments:
#   $1=[output file]
#   $2=[commit at HEAD, 'none' before the first commit, looked up when empty]
function collect-changed-paths() {

  local out="$1" head="${2:-}" errors="" rc=0
  if [[ -z $head ]]; then
    head="$(git rev-parse --verify --quiet HEAD)" || head=none
  fi
  if [[ $head != none ]]; then
    git diff -z --name-only --no-renames "$head" > "$out" || rc=$?
  else
    git ls-files -z --cached > "$out" || rc=$?
  fi
  # Git only warns about a directory it cannot read, which would hide its files
  errors="$(git ls-files -z --others --exclude-standard 2>&1 >> "$out")" || rc=$?
  if [[ -n $errors ]]; then
    printf '%s\n' "$errors" >&2
    rc=1
  fi
  if [[ $rc -eq 0 ]]; then
    LC_ALL=C sort -z -u -o "$out" "$out" || rc=$?
  fi

  return "$rc"
}

# Write the paths a turn may have changed when its start is unknown,
# NUL-separated and sorted: the uncommitted and untracked paths from
# collect-changed-paths, and the paths changed since the merge base with the
# upstream branch, or else origin/HEAD. Fail on any Git error or warning.
# Arguments:
#   $1=[output file]
#   $2=[name of the variable set to the ref compared with, empty when none
#     resolves]
function collect-fallback-paths() {

  local out="$1" ref merge_base
  local -n compared_with="$2"
  compared_with=""
  collect-changed-paths "$out" || return 1
  for ref in '@{upstream}' origin/HEAD; do
    git rev-parse --verify --quiet "$ref^{commit}" > /dev/null 2>&1 || continue
    merge_base="$(git merge-base "$ref" HEAD)" || return 1
    git diff -z --name-only --no-renames "$merge_base" HEAD >> "$out" || return 1
    # shellcheck disable=SC2034 # Returned to the caller by name.
    compared_with="$ref"
    break
  done
  LC_ALL=C sort -z -u -o "$out" "$out" || return 1

  return 0
}

# Write the commit and, for every path from collect-changed-paths, its Git mode
# and content hash. A link is hashed by its target, as Git stores it, a nested
# repository such as a submodule by its own state, and any other path that is
# not a file is recorded with '-'.
# Arguments:
#   $1=[output file]
function snapshot-tree() {

  local out="$1" paths="$1.paths" head file hash mode i j hashes readable=true
  local -a regular=() chunk=() lines=()
  head="$(git rev-parse --verify --quiet HEAD)" || head=none
  if ! collect-changed-paths "$paths" "$head"; then
    rm -f "$paths"
    return 1
  fi
  printf '=\t%s\0' "$head" > "$out"
  while IFS= read -r -d '' file; do
    if [[ -L $file ]]; then
      if ! hash="$(readlink -- "$file" | git hash-object --stdin)"; then
        readable=false
        break
      fi
      printf '120000:%s\t%s\0' "$hash" "$file" >> "$out"
    elif [[ -f $file ]]; then
      regular+=("$file")
    elif [[ -d $file && -e $file/.git ]]; then
      if ! hash="$(nested-snapshot-hash "$file" < /dev/null)"; then
        readable=false
        break
      fi
      printf '160000:%s\t%s\0' "$hash" "$file" >> "$out"
    else
      printf -- '-\t%s\0' "$file" >> "$out"
    fi
  done < "$paths"
  rm -f "$paths"
  if [[ $readable == false ]]; then
    return 1
  fi
  for ((i = 0; i < ${#regular[@]}; i += 100)); do
    chunk=("${regular[@]:i:100}")
    hashes="$(git hash-object --no-filters -- "${chunk[@]}")" || return 1
    mapfile -t lines <<< "$hashes"
    for j in "${!chunk[@]}"; do
      mode=100644
      if [[ -x ${chunk[$j]} ]]; then
        mode=100755
      fi
      printf '%s:%s\t%s\0' "$mode" "${lines[$j]}" "${chunk[$j]}" >> "$out"
    done
  done

  return 0
}

# Print the commit recorded in a snapshot, 'none' before the first commit, or
# nothing when the snapshot has no commit.
# Arguments:
#   $1=[snapshot file]
function snapshot-head() {

  local snapshot_file="$1" record=""
  IFS= read -r -d '' record < "$snapshot_file" || true
  if [[ ${record%%$'\t'*} == = ]]; then
    printf '%s\n' "${record#*$'\t'}"
  fi

  return 0
}

# Succeed when a baseline holds no working tree state: write-baseline could not
# read the tree, or the file is empty.
# Arguments:
#   $1=[baseline file]
function baseline-unreadable() {

  local baseline="$1" first="" second=""
  { IFS= read -r -d '' first && IFS= read -r -d '' second; } < "$baseline" || true
  if [[ -z $first || $second == $'!\tunreadable' ]]; then
    return 0
  fi

  return 1
}

# Print a hash of the state of a repository nested in the working tree, such as
# a submodule, so that a change inside it counts as a change.
# Arguments:
#   $1=[path of the nested repository]
function nested-snapshot-hash() {

  local repository="$1" listing rc=0
  listing="$(make-temp)" || return "$?"
  if ( cd "$repository" && snapshot-tree "$listing" ); then
    git hash-object --no-filters -- "$listing" || rc=$?
  else
    rc=1
  fi
  rm -f "$listing"

  return "$rc"
}

# Write the paths whose state differs between two snapshots, and the paths of
# commits made between them, NUL-separated. Fail when the commits cannot be
# compared.
# Arguments:
#   $1=[snapshot taken first]
#   $2=[snapshot taken second]
#   $3=[output file]
function diff-snapshots() {

  local first="$1" second="$2" output="$3"
  local -A before=() after=() seen=()
  local head_before="" head_after="" key tmp empty
  read-snapshot "$first" before head_before
  read-snapshot "$second" after head_after
  for key in "${!before[@]}"; do
    if [[ ${after["$key"]+set} != set || ${after["$key"]} != "${before["$key"]}" ]]; then
      seen["$key"]=1
    fi
  done
  for key in "${!after[@]}"; do
    if [[ ${before["$key"]+set} != set ]]; then
      seen["$key"]=1
    fi
  done
  if [[ $head_before != "$head_after" ]]; then
    # Before the first commit, or after HEAD is unborn again, compare with the
    # empty tree
    if [[ $head_before == none || $head_after == none ]]; then
      empty="$(git hash-object -t tree /dev/null)" || return 1
      [[ $head_before != none ]] || head_before="$empty"
      [[ $head_after != none ]] || head_after="$empty"
    fi
    tmp="$(make-temp)" || return 1
    if ! git diff -z --name-only --no-renames "$head_before" "$head_after" > "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
    while IFS= read -r -d '' key; do
      seen["$key"]=1
    done < "$tmp"
    rm -f "$tmp"
  fi
  : > "$output"
  if [[ ${#seen[@]} -gt 0 ]]; then
    printf '%s\0' "${!seen[@]}" > "$output"
    LC_ALL=C sort -z -o "$output" "$output"
  fi

  return 0
}

# Load a snapshot into an associative array and read its commit.
# Arguments:
#   $1=[snapshot file]
#   $2=[name of the associative array to fill]
#   $3=[name of the variable that receives the commit]
function read-snapshot() {

  local snapshot_file="$1" record
  local -n hashes="$2" head_ref="$3"
  while IFS= read -r -d '' record; do
    if [[ ${record%%$'\t'*} == = ]]; then
      # shellcheck disable=SC2034
      head_ref="${record#*$'\t'}"
    else
      hashes["${record#*$'\t'}"]="${record%%$'\t'*}"
    fi
  done < "$snapshot_file"

  return 0
}

# Print the changed paths that are gate configuration or hook files, comma
# separated.
# Arguments:
#   $1=[file of changed paths, NUL-separated]
function changed-guarded-paths() {

  local changes="$1" file pattern matched=""
  while IFS= read -r -d '' file; do
    for pattern in "${GUARDED_PATHS[@]}"; do
      # shellcheck disable=SC2053
      if [[ $file == $pattern ]]; then
        matched="${matched:+$matched, }$file"
        break
      fi
    done
  done < "$changes"
  printf '%s\n' "$matched"

  return 0
}

# ==============================================================================
# Running gates

# Run the gates and record each result in the RESULT_ arrays.
# Arguments:
#   $1=[gate configuration JSON]
#   $2=[file of changed paths, NUL-separated, empty when they are unknown]
#   $3=[scope, 'changed' or 'all']
#   $4=[seconds all gates may use, 0 for no limit]
#   $5=[true to print progress]
#   $6=[directory for the gate logs]
function execute-gates() {

  local config="$1" changes="$2" scope="$3" budget="$4" progress="$5" logs="$6"
  local name target mode timeout patterns excludes limit remaining capped log rc seconds start outcome result
  local started=$SECONDS
  mkdir -p "$logs" || {
    print-diagnostic error "Quality gate: cannot create log directory $logs. Gates were not run. Inspect that path and verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 1
  }
  # Gates run from other directories, so the private result path is absolute
  logs="$(cd "$logs" && pwd)" || return 1
  RESULT_NAME=() RESULT_TARGET=() RESULT_MODE=() RESULT_STATE=() RESULT_RC=() RESULT_SECONDS=() RESULT_LOG=()
  if [[ -z $changes ]]; then
    changes="$logs/all-files.nul"
    git ls-files -z --cached > "$changes" || {
      print-diagnostic error "Quality gate: tracked files could not be listed, so gates were not run. Inspect the Git errors above and verify with $FULL_VERIFICATION. $RECOVERY_SCOPE"
      return 1
    }
  fi
  while IFS=$'\x1f' read -r name target mode timeout patterns excludes; do
    log="$logs/$name.log"
    if ! remove-files "$logs/$name.result" "$log"; then
      print-diagnostic error "Quality gate: cannot remove stale results under $logs for make $target. Verification is unknown. Inspect that path and verify with 'make $target'. $RECOVERY_SCOPE"
      return 1
    fi
    if [[ $scope == changed && ( -n $patterns || -n $excludes ) && -n $changes ]] && ! changes-match "$changes" "$patterns" "$excludes"; then
      record-result "$name" "$target" "$mode" skipped 0 0 "$log"
      continue
    fi
    limit=$timeout
    capped=false
    if (( budget > 0 )); then
      remaining=$(( budget - (SECONDS - started) ))
      if (( remaining < 3 )); then
        record-result "$name" "$target" "$mode" not-run 0 0 "$log"
        continue
      fi
      if (( remaining < limit )); then
        limit=$remaining
        capped=true
      fi
    fi
    if [[ $progress == true ]]; then
      printf 'RUN    %s: make %s\n' "$name" "$target"
    fi
    start=$SECONDS
    if ! result="$(mktemp "$logs/$name.result.XXXXXX")" || ! rm -f "$result"; then
      print-diagnostic error "Quality gate: cannot prepare a private result under $logs for make $target. This gate was not run and verification is unknown. Inspect that path and verify with 'make $target'. $RECOVERY_SCOPE"
      return 1
    fi
    rc=0
    if [[ -n $changes ]]; then
      run-with-limit "$limit" "$log" env QUALITY_GATE_ACTIVE=1 QUALITY_GATE_RESULT_FILE="$result" QUALITY_GATE_CHANGED_FILES="$changes" make --no-print-directory "$target" || rc=$?
    else
      run-with-limit "$limit" "$log" env QUALITY_GATE_ACTIVE=1 QUALITY_GATE_RESULT_FILE="$result" make --no-print-directory "$target" || rc=$?
    fi
    seconds=$(( SECONDS - start ))
    if [[ $rc -eq 0 ]]; then
      outcome=pass
    elif [[ $rc -eq 124 && $capped == true ]]; then
      outcome=incomplete
    elif [[ $rc -eq 124 ]]; then
      outcome=timeout
    elif [[ -f $result && ! -L $result ]] && { cmp -s "$result" <(printf prerequisite) || cmp -s "$result" <(printf 'prerequisite\n'); } && grep -Eq "$PREREQUISITE_PATTERN" "$log"; then
      outcome=prerequisite
    else
      outcome=fail
    fi
    remove-files "$result" || {
      print-diagnostic warning "Quality gate: cannot remove private result $result. Cleanup is incomplete. Inspect that path and verify with 'make $target'. $RECOVERY_SCOPE"
    }
    record-result "$name" "$target" "$mode" "$outcome" "$rc" "$seconds" "$log"
    if [[ $progress == true ]]; then
      printf '%-6s %s (%ss)\n' "${outcome^^}" "$name" "$seconds"
    fi
  done < <(jq -r "$GLOB_TO_ERE"' .gates[] | [.name, .target, .mode, (.timeout | floor | tostring), (.paths | map(ere) | join("\u001e")), ((.exclude_paths // []) | map(ere) | join("\u001e"))] | join("\u001f")' <<< "$config")

  return 0
}

# Append one result.
# Arguments:
#   $1=[gate name] $2=[target] $3=[mode] $4=[state] $5=[exit status]
#   $6=[seconds] $7=[log file]
function record-result() {

  RESULT_NAME+=("$1") RESULT_TARGET+=("$2") RESULT_MODE+=("$3") RESULT_STATE+=("$4") RESULT_RC+=("$5") RESULT_SECONDS+=("$6") RESULT_LOG+=("$7")

  return 0
}

# Succeed when a changed path matches one of the patterns, or every path when
# there are none, and none of the exclusions. The C locale in a subshell
# compares bytes, so a name that is not valid UTF-8 still matches, and leaves
# the caller's locale alone.
# Arguments:
#   $1=[file of changed paths, NUL-separated]
#   $2=[anchored extended regular expressions separated by the ASCII record
#     separator, empty for every path]
#   $3=[anchored extended regular expressions of excluded paths, separated
#     the same way, empty for none]
function changes-match() {

  local changes="$1" patterns="$2" excludes="${3:-}"
  (
    LC_ALL=C
    regexes=() exclusions=()
    IFS=$'\x1e' read -r -a regexes <<< "$patterns"
    IFS=$'\x1e' read -r -a exclusions <<< "$excludes"
    while IFS= read -r -d '' file; do
      for regex in "${exclusions[@]}"; do
        [[ ! $file =~ $regex ]] || continue 2
      done
      [[ ${#regexes[@]} -gt 0 ]] || exit 0
      for regex in "${regexes[@]}"; do
        if [[ $file =~ $regex ]]; then
          exit 0
        fi
      done
    done < "$changes"
    exit 1
  ) || return 1

  return 0
}

# Run a command in its own process group with its output in a file. Stop it with
# TERM, then KILL, when it exceeds the time limit, or when the hook itself is
# stopped, as the group does not receive the hook's signals.
# Arguments:
#   $1=[seconds]
#   $2=[log file]
#   $@=[command and arguments]
# Returns the command's status, or 124 when it was stopped.
function run-with-limit() {

  local seconds="$1" log="$2" pid rc=0 deadline timed_out=false
  shift 2
  trap 'stop-gate-and-exit 129' HUP
  trap 'stop-gate-and-exit 130' INT
  trap 'stop-gate-and-exit 143' TERM
  set -m
  # The parent also sets the group, so hide the child's setpgid warning
  { "$@" > "$log" 2>&1 < /dev/null & } 2> /dev/null
  pid=$!
  RUNNING_GATE=$pid
  set +m
  deadline=$(( SECONDS + seconds ))
  # Poll quickly at first so short gates finish promptly, then back off to 0.2
  # seconds
  local -a naps=(0.01 0.02 0.05 0.1 0.2)
  local nap=0
  while kill -0 "$pid" 2> /dev/null; do
    if (( SECONDS >= deadline )); then
      timed_out=true
      stop-group "$pid"
      break
    fi
    sleep "${naps[nap]}"
    (( nap >= ${#naps[@]} - 1 )) || nap=$((nap + 1))
  done
  wait "$pid" 2> /dev/null || rc=$?
  RUNNING_GATE=""
  trap - HUP INT TERM
  if [[ $timed_out == true ]]; then
    rc=124
  fi

  return "$rc"
}

# Stop a process group with TERM, then KILL what is left a second later.
# Arguments:
#   $1=[process group identifier]
function stop-group() {

  local group="$1"
  # The group may already have exited
  kill -TERM -- "-$group" 2> /dev/null || true
  for _ in 1 2 3 4 5; do
    kill -0 -- "-$group" 2> /dev/null || break
    sleep 0.2
  done
  kill -KILL -- "-$group" 2> /dev/null || true

  return 0
}

# Stop the running gate and exit, for a signal that stops the hook. The traps
# that run-with-limit sets call it.
# Arguments:
#   $1=[exit status]
# shellcheck disable=SC2329
function stop-gate-and-exit() {

  local status="$1"
  if [[ -n $RUNNING_GATE ]]; then
    stop-group "$RUNNING_GATE"
  fi
  exit "$status"
}

# ==============================================================================
# Reporting

# Succeed when a result makes the agent continue: a gate in block mode failed or
# timed out. A gate that could not run is reported to the user instead.
# Arguments:
#   $1=[result index]
function is-blocking() {

  local index="$1"
  if [[ ${RESULT_MODE[$index]} == block && ${RESULT_STATE[$index]} =~ ^(fail|timeout)$ ]]; then
    return 0
  fi

  return 1
}

# Succeed when a gate makes the agent continue.
function blocking-failure() {

  local i
  for i in "${!RESULT_STATE[@]}"; do
    if is-blocking "$i"; then
      return 0
    fi
  done

  return 1
}

# Succeed when a gate in block mode did not pass, which fails 'make
# quality-gate'.
function run-failed() {

  local i
  for i in "${!RESULT_STATE[@]}"; do
    if [[ ${RESULT_MODE[$i]} == block && ${RESULT_STATE[$i]} != pass && ${RESULT_STATE[$i]} != skipped ]]; then
      return 0
    fi
  done

  return 1
}

# Print the condition, command and log for a blocking gate.
# Arguments:
#   $1=[result index]
function blocking-metadata() {

  local index="$1" condition
  if [[ ${RESULT_STATE[$index]} == timeout ]]; then
    condition="timed out after ${RESULT_SECONDS[$index]}s (exit status ${RESULT_RC[$index]})"
  else
    condition="failed with exit status ${RESULT_RC[$index]}"
  fi
  printf '== %s (make %s) %s ==\nRerun: make %s. Full log: %s\n' \
    "${RESULT_NAME[$index]}" "${RESULT_TARGET[$index]}" "$condition" \
    "${RESULT_TARGET[$index]}" "${RESULT_LOG[$index]#"$PWD"/}"

  return 0
}

# Print why a gate could not run: its first prerequisite line, without colour or
# the 'PREREQUISITE: ' prefix, cut to NOTE_CHARACTERS.
# Arguments:
#   $1=[result index]
function prerequisite-line() {

  local line
  line="$(grep -E -m1 "$PREREQUISITE_PATTERN" "${RESULT_LOG[$1]}" | strip-ansi)" || true
  line="${line#PREREQUISITE: }"
  printf '%s\n' "${line:0:$NOTE_CHARACTERS}"

  return 0
}

# Describe the results the user should know about that do not block: gates that
# could not run, warnings and the time budget.
# Arguments:
#   $1=[optional result index, otherwise all results]
function summary-notes() {

  local result_index="${1:-}" i notes=""
  for i in "${!RESULT_STATE[@]}"; do
    [[ -z $result_index || $i == "$result_index" ]] || continue
    case ${RESULT_STATE[$i]} in
      prerequisite)
        notes="${notes:+$notes. }${RESULT_NAME[$i]} could not run ($(prerequisite-line "$i")), so its result is unknown, not passed (exit status ${RESULT_RC[$i]}). Report the prerequisite and inspect 'make ${RESULT_TARGET[$i]}'. Full log: ${RESULT_LOG[$i]}"
        ;;
      fail | timeout)
        if [[ ${RESULT_MODE[$i]} == warn ]]; then
          notes="${notes:+$notes. }${RESULT_NAME[$i]} did not pass (warning only)"
          if [[ ${RESULT_STATE[$i]} == timeout ]]; then
            notes+=". make ${RESULT_TARGET[$i]} timed out after ${RESULT_SECONDS[$i]}s (exit status ${RESULT_RC[$i]})"
          else
            notes+=". make ${RESULT_TARGET[$i]} failed with exit status ${RESULT_RC[$i]}"
          fi
          notes+=". Inspect 'make ${RESULT_TARGET[$i]}' and Full log: ${RESULT_LOG[$i]}"
        fi
        ;;
      incomplete) notes="${notes:+$notes. }${RESULT_NAME[$i]} did not finish within the time budget (${RESULT_SECONDS[$i]}s, exit status ${RESULT_RC[$i]}). Result unknown, not passed. Verify with 'make ${RESULT_TARGET[$i]}'. Full log: ${RESULT_LOG[$i]}" ;;
      not-run) notes="${notes:+$notes. }${RESULT_NAME[$i]} was not run, the time budget was used up. Result unknown, not passed. Verify with 'make ${RESULT_TARGET[$i]}'. No current log was produced. State: $STATE_DIR/last-run.json" ;;
      *) ;;
    esac
  done
  printf '%s\n' "$notes"

  return 0
}

# Build a byte-bounded diagnostic, reserving whole metadata before excerpts.
# Arguments:
#   $1=[byte limit, default REASON_BYTES] $2=[include excerpts, default true]
#   $3=[additional hook context, optional]
function build-reason() {

  local limit="${1:-$REASON_BYTES}" excerpts="${2:-true}" context="${3:-}"
  local LC_ALL=C
  local i count=0 share text opening metadata="" entry excerpt footer omitted overhead=0
  local -a entries=()
  opening="Quality gates have not passed. $RECOVERY_SCOPE"
  if [[ $excerpts == false ]]; then
    opening="Quality gate blocked the stop: gates have not passed. $RECOVERY_SCOPE"
  fi
  for i in "${!RESULT_STATE[@]}"; do
    if is-blocking "$i"; then
      count=$((count + 1))
      entry="$(blocking-metadata "$i")"
      excerpt=$'\n\n'"Output (${RESULT_NAME[$i]}):"$'\n'
      overhead=$((overhead + ${#excerpt}))
    else
      entry="$(summary-notes "$i")"
    fi
    [[ -n $entry ]] || continue
    entries+=("$entry")
    metadata+=$'\n'"$entry"
  done
  text="$opening$metadata${context:+$'\n'$context}"
  if (( ${#text} > limit )); then
    omitted=${#entries[@]}
    footer=$'\n'"Partial metadata: $omitted gate(s) omitted. Rerun: make quality-gate scope=all. Results: ${STATE_DIR#"$PWD"/}/last-run.json. Full logs: ${STATE_DIR#"$PWD"/}/logs."
    [[ -z $context ]] || footer+=" Additional hook context omitted."
    text="$opening"
    for entry in "${entries[@]}"; do
      (( ${#text} + 1 + ${#entry} + ${#footer} <= limit )) || break
      text+=$'\n'"$entry"
      omitted=$((omitted - 1))
    done
    printf '%s%s\n' "$text" "${footer/Partial metadata: ${#entries[@]}/Partial metadata: $omitted}"
    return 0
  fi
  share=$(( (limit - ${#text} - overhead) / (count > 0 ? count : 1) ))
  if [[ $excerpts == false ]] || (( share <= 0 )); then
    printf '%s\n' "$text"
    return 0
  fi
  for i in "${!RESULT_STATE[@]}"; do
    is-blocking "$i" || continue
    excerpt="$(
      if [[ -r ${RESULT_LOG[$i]} ]]; then
        strip-ansi < "${RESULT_LOG[$i]}" | tail -n "$EXCERPT_LINES"
      else
        printf 'Gate log is unreadable. Result unknown, not passed. Inspect %s.' "${RESULT_LOG[$i]}"
      fi | jq -Rrs --argjson limit "$share" '.[-$limit:] | until(utf8bytelength <= $limit; .[1:])'
    )"
    text+=$'\n\n'"Output (${RESULT_NAME[$i]}):"$'\n'"$excerpt"
  done
  printf '%s\n' "$text"

  return 0
}

# Print a table of the results.
function summarise-results() {

  local i
  for i in "${!RESULT_STATE[@]}"; do
    printf '%-14s %-12s %s\n' "${RESULT_NAME[$i]}" "${RESULT_STATE[$i]}" "make ${RESULT_TARGET[$i]}"
  done

  return 0
}

# Save the results of the last run as JSON, for diagnosing the hook.
# Arguments:
#   $1=[state directory] $2=[event] $3=[session identifier]
#   $4=[session status] $5=[selection reason] $6=[selection scope]
function write-last-run() {

  local state_dir="$1" event="$2" session="$3" session_status="$4" selection_reason="$5" selection_scope="$6"
  local i rows="" record tmp=""
  for i in "${!RESULT_STATE[@]}"; do
    rows+="${RESULT_NAME[$i]}"$'\t'"${RESULT_STATE[$i]}"$'\t'"${RESULT_RC[$i]}"$'\t'"${RESULT_SECONDS[$i]}"$'\n'
  done
  if ! record="$(jq -R -s -c --arg event "$event" --arg session "$session" \
    --arg session_status "$session_status" --arg selection_reason "$selection_reason" --arg scope "$selection_scope" \
    '{time: (now | floor | todate), event: $event, session: $session,
      session_status: $session_status, selection_reason: $selection_reason, scope: $scope,
      gates: (split("\n") | map(select(length > 0) | split("\t") | {name: .[0], state: .[1], status: (.[2] | tonumber), seconds: (.[3] | tonumber)}))}' \
    <<< "$rows")"; then
    print-diagnostic warning "Quality gate: cannot write $state_dir/last-run.json because encoding failed. Result history is unavailable, not evidence of a pass. Inspect jq diagnostics and $state_dir/logs, then verify with 'make quality-gate'. $RECOVERY_SCOPE"
    return 0
  fi
  if ! { tmp="$(mktemp "$state_dir/.last-run.XXXXXX")" && printf '%s\n' "$record" > "$tmp" && [[ ! -d $state_dir/last-run.json ]] && mv "$tmp" "$state_dir/last-run.json"; }; then
    print-diagnostic warning "Quality gate: cannot write $state_dir/last-run.json. Result history is unavailable, not evidence of a pass. Inspect that path and $state_dir/logs, then verify with 'make quality-gate'. $RECOVERY_SCOPE"
  fi
  if [[ -n $tmp ]]; then
    remove-files "$tmp" || audit-error "$tmp" 'temporary run cleanup failed'
  fi

  return 0
}

# Print a hook response that lets the agent finish.
# Arguments:
#   $1=[message for the user, optional]
function emit-allow() {

  local message="${1:-}"
  if [[ -n $message ]]; then
    if [[ $HOOK_COPILOT == true ]]; then
      print-diagnostic warning "$message $RECOVERY_SCOPE"
      HOOK_WARNING=true
    fi
    jq -nc --arg message "$message $RECOVERY_SCOPE" '{systemMessage: $message}'
  else
    echo '{}'
  fi

  return 0
}

# Print a hook response that makes the agent continue. It carries the decision
# both at the top level, which the Copilot runtime reads, and in
# hookSpecificOutput, which the VS Code Local harness reads.
# Arguments:
#   $1=[reason given to the agent]
#   $2=[message for the user]
function emit-block() {

  local reason="$1" message="$2"
  jq -nc --arg reason "$reason" --arg message "$message" \
    '{decision: "block", reason: $reason, systemMessage: $message, hookSpecificOutput: {hookEventName: "Stop", decision: "block", reason: $reason}}'

  return 0
}

# ==============================================================================
# Utilities

# Remove terminal colour sequences from stdin.
function strip-ansi() {

  sed "s/$(printf '\033')\[[0-9;]*[A-Za-z]//g"

  return 0
}

# Print a clock time for an epoch second, with GNU or BSD date.
# Arguments:
#   $1=[epoch seconds]
function format-time() {

  local epoch="$1"
  date -d "@$epoch" '+%H:%M %Z' 2> /dev/null || date -r "$epoch" '+%H:%M %Z'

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
