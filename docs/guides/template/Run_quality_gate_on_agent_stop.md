# Run the quality gate when the agent stops 🚦

- [Run the quality gate when the agent stops 🚦](#run-the-quality-gate-when-the-agent-stops-)
  - [Overview 🧭](#overview-)
  - [Key files 📁](#key-files-)
  - [When the gate runs 🕒](#when-the-gate-runs-)
  - [Add or change a gate 🔧](#add-or-change-a-gate-)
  - [Pause and resume 🔁](#pause-and-resume-)
  - [Limits and cost 📏](#limits-and-cost-)
  - [Gates that cannot run 🚫](#gates-that-cannot-run-)
  - [When a gate fails 🔎](#when-a-gate-fails-)
  - [Troubleshooting 🔍](#troubleshooting-)
  - [Testing 🧪](#testing-)

## Overview 🧭

A GitHub Copilot agent may say it is done while `make lint` or `make test` still
fails. The quality gate closes that gap. When the agent tries to finish a turn,
a Stop hook runs the gates in
[`quality-gates.yaml`](../../../scripts/config/quality-gates.yaml). If a
blocking gate fails, the hook sends the report back and the agent continues. The
same gates run on demand with `make quality-gate`.

Only GitHub Copilot is supported. The hook uses the Copilot harness events
`userPromptSubmitted` and `agentStop`. Its tests exercise Copilot payloads and
the older VS Code Local payloads. The hook does nothing in GitHub Actions, which
also runs Copilot cloud agent, because the gates need tools and network access
that its sandbox lacks.

## Key files 📁

- Scripts
  - [`quality-gate.sh`](../../../scripts/quality/quality-gate.sh): hook handler
    and command line
  - [`quality-gate.jq`](../../../scripts/quality/quality-gate.jq): validates and
    merges the gate configuration
- Configuration
  - [`quality-gates.yaml`](../../../scripts/config/quality-gates.yaml): the
    gates
  - `scripts/config/quality-gates.d/*.yaml`: optional project gates
  - [`quality-gate.json`](../../../.github/hooks/quality-gate.json): registers
    the hook
  - [`init.mk`](../../../scripts/init.mk): make targets
- Tests
  - [`quality-gate.test.sh`](../../../scripts/quality/tests/quality-gate.test.sh)

## When the gate runs 🕒

- **Prompt submitted.** A turn starts with the first prompt after the agent last
  finished. The hook records a baseline of the working tree then. It stores the
  changed paths with hashes of their contents and modes, never the prompt. A
  prompt that arrives before the agent finishes keeps the baseline. That covers
  the next prompt after a cancelled turn. Events identified as subagent events
  do not change the parent's baseline.
- **Agent stops.** The hook compares the tree with the baseline. It skips the
  gates when nothing changed in the turn, so a question never costs a run. It
  runs only the gates whose `paths` match the changed files and whose
  `exclude_paths` leave at least one of them. A change inside a nested
  repository, such as a submodule, counts. When it cannot read the tree, compare
  it or find the turn's baseline, it runs every enabled gate and records why. So
  a gate can run even when the agent changed nothing. The gates then receive the
  uncommitted, untracked and unpushed files. Unpushed files are those changed
  since the merge base with the upstream branch, or else `origin/HEAD`. If Git
  reports an error while listing them, the gates receive every tracked file.
- **On demand.** `make quality-gate` selects gates using current changes
  relative to `HEAD`, including untracked files Git does not ignore.
  `make quality-gate scope=all` selects every enabled gate regardless of path
  filters. It does not make every target process every file. Secrets, formatting
  and lint still use the changed-file list. Run `make lint` and
  `make scan-secrets check=all` to check every file.

Both manual modes collect changed paths. If collection fails, resolve the Git
error and retry. Alternatively, run the underlying target directly and report
the narrower verification. `scope=all` does not bypass collection.

The default gates are `secrets`, `format`, `lint` and `test`. The `secrets` gate
scans existing files changed during the turn, including untracked files. It
skips deleted files and paths that pass through a symbolic link. It copies the
files to a private folder under the repository's `quality-gate` state folder,
scans them in one Gitleaks run and removes the copy, even when the gate times
out. If the changed-file list is missing, unreadable or invalid, it fails
without scanning. Run `make scan-secrets check=working-tree-changes` for a
manual working-tree scan. Changes inside a nested repository are reported as a
directory, so the gate fails and asks for a separate scan instead of claiming
those files were checked.

The `format` gate runs `make format` only for existing Markdown files changed
during the current turn. It reads the exact NUL-separated changed-file list
supplied by the Stop hook and applies the repository's existing Prettier ignore
rules. It skips deleted files and paths that pass through a symbolic link, so
Prettier never rewrites a file outside the repository. If that list is missing,
unreadable or invalid, the gate fails closed instead of formatting the whole
repository. It also fails on a path outside the repository, a changed directory
with a Markdown name or an unreadable Markdown file.

The `lint` gate runs `make lint`, and every check in it reads the same list
instead of its `check` mode. So it checks only the turn's changed files,
including untracked ones. Some checks add context. Shell lint also lints the
scripts that name a changed or deleted script. A change to a check's rules or
settings makes that check cover every file it applies to. Security readiness
always checks the repository baseline. A project check added to `make lint` gets
the same behaviour by choosing its mode with `quality-check-mode` from
[`git-files.lib.sh`](../../../scripts/quality/git-files.lib.sh), which every
gate uses to read the list.

The `test` gate runs the fast tests unless the turn changed only Markdown files
or files under `docs/`.

The gate does not run on commit. The Git pre-commit hooks in
[`pre-commit.yaml`](../../../scripts/config/pre-commit.yaml) do that. Their lint
checks cover the staged files, and they include `make test`, so an agent that
commits runs the tests at both points.

The hook reads the gate list and its rules from the commit at the start of the
turn. A change to them, or a commit made during the turn, applies from the next
turn, and the report notes it. Until a commit holds the gate list, and when no
baseline says where the turn started, the hook says which gate list it used. The
hook still runs the script, the Make targets and the tests from the working
tree, so review changes to those too. `make quality-gate` and
`make quality-gate-list` read the working tree.

## Add or change a gate 🔧

A gate is a Make target. Exit status 0 passes it. Put project gates in
`scripts/config/quality-gates.d/*.yaml` so template updates do not conflict:

```yaml
version: 1
gates:
  - name: architecture
    target: check-architecture
    paths: ["src/*"]
    mode: warn
  - name: test
    enabled: false
```

A gate with the name of an existing gate overrides only the fields it sets.
Drop-in files are read in byte order of their names, and dot files are ignored.
A name may use only ASCII letters, digits, `.`, `_` and `-`, starting with a
letter or digit, so a commit and the working tree order it alike. Commit the
file, as the hook reads the commit at the start of each turn. The fields are
documented in the header of `quality-gates.yaml`. Run `make quality-gate-list`
to see the result. An invalid file fails with the field and the reason.

In `paths`, `**/` matches any number of directories, `*` and `**` match any
characters including `/`, and `?` matches one character. Every other character
stands for itself, so `docs/**/*.md` matches `docs/README.md` and
`docs/guides/a.md`.

`exclude_paths` uses the same patterns. A changed file that matches one never
makes the gate run, so a turn that changes only such files skips the gate. The
`test` gate excludes `*.md` and `docs/**`, as no fast test reads documentation.
A project whose tests do can override it in a drop-in file with
`{name: test, exclude_paths: []}`. Exclusions apply only when the hook knows the
turn's changes. A fallback run and `make quality-gate scope=all` ignore them.

A gate can read the changed paths from the NUL-separated file named by
`QUALITY_GATE_CHANGED_FILES`.

## Pause and resume 🔁

```shell
make quality-gate-pause hours=2
make quality-gate-resume
```

Pausing is local to the worktree. It applies from the next prompt, so a pause
made while the agent works does not change the current turn. It expires after
the given hours, from 1 to 8. Use it for long refactors where a failing gate is
expected.

## Limits and cost 📏

- `max_blocks` limits blocks per turn. This repository configures 3. When
  omitted, the parser uses 1. Allowed values are 1 to 5. Each block requests
  another agent continuation.
- After a block, the hook runs the gates again only if the agent changed
  something. If it did not, the turn ends and the failures stand. The turn also
  ends if the hook cannot read how many times it has blocked.
- If a gate cannot start, the hook still blocks on failures it has already found
  and reports the remaining gates as unknown.
- The Copilot harness and Copilot CLI override a hook after eight blocks in a
  row. The Local harness documents no such limit, so `max_blocks` is the limit
  there. A hook that times out does not block.
- Copilot hook warnings use standard error and exit status 2. They report that
  verification is unknown without blocking the agent.
- Each gate has a `timeout`. The hook stops a gate that runs over, and the
  report names it. The editor may interrupt the hook earlier, including when you
  cancel the turn. Forced termination can leave a process running after the hook
  ends.
- The Stop hook gives all gates a shared `budget` of 100 seconds, configured in
  `quality-gates.yaml` or a drop-in. It must be a whole number from 3 to 119
  seconds, below the editor's 120-second timeout. The budget starts when gate
  execution begins, so the remaining time for setup and reporting is not
  guaranteed. Gates cut short or not run because of the budget are unknown, not
  passed. `QUALITY_GATE_BUDGET` overrides the configuration with a positive
  whole number of seconds with at most six digits. A higher override can remove
  the headroom. Manual `make quality-gate` runs have no shared budget.
- The report is cut to the last lines of each failing gate and about 8 KB in
  total. If even the list of gates does not fit, the report says how many it
  left out and where to find the full results.

## Gates that cannot run 🚫

A gate may not run because a tool or service is missing. A gate that explicitly
publishes a prerequisite verdict is unknown, not passed. The hook reports it
without blocking. `make quality-gate` still fails.

The default `test` gate runs `make test-quality-gate`. It runs every target
attached to `make test`, then the fast template and repository Bash suites, each
with its own private verdict. Every part runs, even after a failure. The gate is
unknown only when Bash suites report missing prerequisites and nothing else
failed. Any other failure, including a repository target that cannot start, is a
failure. `make test` itself publishes no verdict, because Make does not pass the
private verdict path to prerequisites of the test aggregates. For your own gate,
do all three:

1. Print a line starting with `PREREQUISITE:` that says what is missing and how
   to check it.
2. Write `prerequisite` to the file named by `QUALITY_GATE_RESULT_FILE`.
3. Exit with a non-zero status.

Write the file only when a missing prerequisite is the only problem. Otherwise
the hook treats the gate as failed. Earlier versions needed only the
`PREREQUISITE:` line. A gate that still relies on that now blocks.

## When a gate fails 🔎

The hook does not give the agent permission to change files or the environment.

- In a review, report the failures. Do not fix them.
- When making changes, fix only the failures your changes caused.
- Report any other failure with the command and log the hook shows.
- Never weaken a test or turn off a gate to make it pass.

## Troubleshooting 🔍

- **The gate does not run.** Select the Copilot session target, trust the
  workspace and check that user-level `chat.useHooks` and managed policy allow
  repository hooks. Check that `disableAllHooks` is not set in a hook file or
  Copilot settings file. The last event is in
  `.git/quality-gate/last-hook.json`, the last run in `last-run.json` and each
  session's gate logs in `logs/<session>/`.
- **Gates ran during a review.** Check `selection_reason` in `last-run.json`.
  `changed-files` means files differ from the start of the turn, not that the
  agent changed them. Any other value means the hook could not tell, so it ran
  every gate. Either way, report the failures rather than fixing them.
- **It runs twice.** User level hooks in `~/.copilot/hooks` run in addition to
  this one. Keep only one Stop hook that runs the gates.
- **It cannot run `jq` or `yq`.** Run `mise trust` and `make config`. A mise
  shim fails until `mise.toml` is trusted and the tools are installed. The `yq`
  must be mikefarah yq version 4, not the Python `yq`.
- **It blocks on a gate you do not want.** Set `enabled: false` in a drop-in, or
  pause it.

To see what the hook decided, read its records before the next run replaces
them:

```shell
state="$(git rev-parse --git-path quality-gate)"
jq . "$state/last-hook.json" "$state/last-run.json"
```

Each record has these fields:

- `action`: what the hook did, for example `blocked`, `allowed` or `unchanged`.
- `selection_reason`: why it chose the gates, for example `changed-files`, or a
  fallback such as `missing-baseline` when it could not tell what changed.
- `scope`: `changed`, `all` or `none`.
- `session_status`: whether the editor sent a usable session ID.

The hook also keeps the last 50 events of each session in
`history/sessions/<session>/` and deletes state older than a week. The history
never holds prompts or test output. The next run replaces a gate's log, so copy
it if you need to keep it.

## Testing 🧪

```shell
./scripts/quality/tests/quality-gate.test.sh
make quality-gate-list
make quality-gate
```

The test suite also runs as part of `make test`.
