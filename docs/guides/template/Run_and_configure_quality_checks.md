# Run and configure quality checks ✅

- [Run and configure quality checks ✅](#run-and-configure-quality-checks-)
  - [Overview 🧭](#overview-)
  - [Prerequisites 📋](#prerequisites-)
  - [Choose a command 🧭](#choose-a-command-)
  - [Why the checks are built in 🧠](#why-the-checks-are-built-in-)
    - [Feedback, constraint and guidance](#feedback-constraint-and-guidance)
    - [Built for agentic development](#built-for-agentic-development)
    - [One check, every stage](#one-check-every-stage)
  - [Choose which files to check 📂](#choose-which-files-to-check-)
  - [Configure rules and exclusions 🔧](#configure-rules-and-exclusions-)
  - [Use native tools or Docker 🐳](#use-native-tools-or-docker-)
  - [Add project checks ➕](#add-project-checks-)

## Overview 🧭

Use this guide to run, scope, configure and extend quality checks. Start with
[Choose a command](#choose-a-command-). The design notes explain how checks
provide feedback for people and AI agents.

## Prerequisites 📋

Run commands from the repository root after completing the
[quick start](../../../README.md#quick-start-). The scripts need GNU Bash 5.2 or
later and GNU userland tools. Run `make toolchain-verify-gnu` to check `PATH`.

## Choose a command 🧭

Start with the template's lint checks, then format Markdown if needed:

```shell
make lint
make format check=working-tree-changes
git diff
make lint
```

`make lint` runs the included checks and stops at the first failure. Fix a
finding, then run again. Run an individual target for a particular finding:

| Included check                 | Behaviour                                                                            |
| ------------------------------ | ------------------------------------------------------------------------------------ |
| `make lint-file-format`        | Checks encoding, line endings, indentation and whitespace against EditorConfig.      |
| `make lint-markdown-format`    | Runs markdownlint and checks for a blank line after YAML frontmatter.                |
| `make lint-markdown-links`     | Checks local Markdown links with Lychee.                                             |
| `make lint-shell`              | Runs ShellCheck and checks comment length in shell and Make include files.           |
| `make lint-pipeline-contract`  | Checks that each CI/CD workflow keeps the delivery rules, such as notification.      |
| `make lint-security-readiness` | Checks workflows, local actions and the repository-wide security readiness baseline. |

Adapt the root lifecycle targets for your project. `make format` currently
formats Markdown, and `make typecheck` is a placeholder. `make test` runs the
template and repository fast [Bash suites](Write_and_run_Bash_tests.md).
Template suites run only in the template's source repository unless
`TEST_TEMPLATE=true`. Attach independent fast project tests to `test` and slower
tests to `test-slow`. `make test`, `make test-slow` and `make test-all` keep
going after a failure. CI runs `make test-all` in the test stage. `make check`
runs `format`, `lint`, `typecheck` and `test`, in that order.

The lint targets validate files without rewriting them. `make format` and
`make check` can change files. Neither stages the results. Review `git diff`
after formatting, especially if a selected file has both staged and unstaged
changes. Prettier does not fix every markdownlint or EditorConfig finding.

Secret scanning is a separate target, `make scan-secrets`. Its default is
`check=whole-history`, and its scopes differ from the file checks below. See
[Scan secrets](Scan_secrets.md).

## Why the checks are built in 🧠

### Feedback, constraint and guidance

Checks provide fast feedback and enforce shared standards. Actionable findings
help contributors correct problems before review. Setup failures can prevent a
check from reaching the files at all.

### Built for agentic development

Checks provide verifiable feedback in an agent's context. By default, the
Copilot Stop hook formats changed Markdown, runs `make lint` and runs fast tests
through `make test-quality-gate`. Blocking failures return feedback, subject to
the continuation limit. A setup-only failure is unknown only when the gate
publishes the required prerequisite verdict.
[Run the quality gate when the agent stops](Run_quality_gate_on_agent_stop.md)
covers the hook in detail.

Several design choices follow from that loop. Keep them when you adapt the
checks:

- **Consistent.** Tools are pinned, and the link check runs offline. Avoid
  network dependencies where practical.
- **Read-only lint.** Lint targets do not rewrite files. The Stop hook also runs
  formatting, which can change them.
- **Fast and scoped.** `make lint` stops at the first failure, and `check=`
  modes narrow file selection. The hook skips gates when it confirms that
  nothing changed during the turn.
- **Isolated where supported.** Container-capable lint checks and secret
  scanning use network-disabled execution and read-only repository mounts.
  Native-only checks run on the host. Formatting writes files and its container
  needs network access.
- **Plain output.** Findings use `ERROR:` and `WARNING:` prefixes locally, and
  become annotations in GitHub Actions. The same message reads well in a
  terminal, in an agent's context and on a pull request.

An agent can still work around a check, for example by loosening a rule or
excluding a file. The hook guards its own configuration. It reads the gate list
from the commit at the start of the turn, so a change made during the turn
cannot switch a gate off for that turn, and it flags the change for review. Rule
and exclusion files, such as `markdownlint.yaml`, have no such guard. Review
changes to them as carefully as code. See
[Configure rules and exclusions](#configure-rules-and-exclusions-).

### One check, every stage

The same Make targets run at four points, from your terminal to the pipeline:

| Where           | When it runs                                                | What it runs                                                                                              |
| --------------- | ----------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| On demand       | When you run it                                             | `make lint`, one `make lint-*` target or `make check`, with any `check=` mode                             |
| Agent Stop hook | When a Copilot agent finishes a turn that changed files     | Scan changed files for secrets, format changed Markdown, `make lint` and `make test-quality-gate`         |
| Git pre-commit  | On every commit, once `make config` has installed the hooks | Each lint check, history and staged secret scans, and `make test`                                         |
| CI/CD pipeline  | On pull requests, the merge queue and pushes to `main`      | Each lint check and the secret scan in the commit stage, then `make typecheck test-all` in the test stage |

Execution points reuse Make targets but run different aggregates and scopes.
Success at one point does not prove every check ran.

## Choose which files to check 📂

Scope trades coverage for speed. A scoped run gives fast feedback on the files
you are working on. `check=all` provides full tracked-file coverage.

The file-check and formatting Make targets default to `check=all`:

| Value                        | Files selected                                                                                         |
| ---------------------------- | ------------------------------------------------------------------------------------------------------ |
| `check=all`                  | Every tracked file that still exists as a regular file.                                                |
| `check=staged-changes`       | Files added or changed in the index.                                                                   |
| `check=working-tree-changes` | Tracked files with changes outside the index. Files with only staged changes are excluded.             |
| `check=branch`               | Files changed since the resolved base's merge base with `HEAD`, including staged and unstaged changes. |

Only tracked files are selected, and checks read their working-tree contents,
even with `check=staged-changes`. Add new files to Git or check them directly.
This matters for agents. A file an agent has just created is invisible to the
checks until it is staged, so the repository's agent instructions tell agents to
stage new files. Each tool filters the selection to the file types it supports.
For example:

```shell
make lint check=working-tree-changes
make lint-shell check=branch
```

Shell lint selects changed or deleted scripts, their callers and those callers'
dependencies by script name. A change to a `.shellcheckrc`, `shellcheckrc` or
`mise.toml` selects every tracked shell script. Comment-length checks cover
selected shell and Make include files. Changes to `.commentlengthignore` select
all tracked shell and Make include files for that check. Run `make lint` after
changing rules or exclusions.

Security readiness checks the repository baseline in every mode, even with no
changed workflows. Only the workflow and action selection is scoped. Run
`make lint-security-readiness` directly to see warnings. It follows
`lint-pipeline-contract` in the lint sequence. Successful tests capture the
checker output. See
[Security readiness](Harden_repository_security.md#security-readiness-) for the
rules and the security readiness checks on the engineering dashboard.

`check=branch` compares the working tree with the merge base of the current
branch and its pull request or default branch. Set `BRANCH_NAME` to choose a
base ref explicitly:

```shell
make lint check=branch BRANCH_NAME=origin/main
```

The base must exist locally. The scripts do not fetch history.

## Configure rules and exclusions 🔧

A rule is a team decision, so change it as you would any shared standard:
deliberately, and with a review. When a check fails, prefer to fix the finding.
If the finding is a genuine exception, add the narrowest exclusion that covers
it. Change the rule itself only when the team's standard has changed.

Watch for the reverse in agent-written changes. An agent that a check blocks may
loosen the rule or exclude the file instead of fixing the code. The diff then
looks green, but the standard has quietly moved.

Edit the relevant tool's rules and exclusions. Exclusion formats differ:

- EditorConfig: [`.editorconfig`](../../../.editorconfig) sets rules.
  [`editorconfig-checker.json`](../../../scripts/config/editorconfig-checker.json)
  excludes paths using Go/RE2 expressions.
- Markdown lint:
  [`markdownlint.yaml`](../../../scripts/config/markdownlint.yaml) sets rules.
  [`.markdownlintignore`](../../../scripts/config/.markdownlintignore) excludes
  paths.
- Markdown formatter:
  [`prettier-markdown.yaml`](../../../scripts/config/prettier-markdown.yaml)
  sets rules. [`.prettierignore`](../../../scripts/config/.prettierignore) uses
  Git ignore patterns.
- Markdown links: [`lychee.toml`](../../../scripts/config/lychee.toml) checks
  local links by default. Its `exclude` expressions match links, not files.
- Shell lint: ShellCheck directives set rules.
  [`.commentlengthignore`](../../../scripts/config/.commentlengthignore) only
  excludes comment-length checks.
- Pipeline contract:
  [`check-pipeline-contract.jq`](../../../scripts/quality/check-pipeline-contract.jq)
  sets rules.
- Security readiness:
  [`check-security-readiness.jq`](../../../scripts/quality/check-security-readiness.jq)
  contains governance-owned rules and hardcoded approved licence references.
  [`security-readiness.yaml`](../../../scripts/config/security-readiness.yaml)
  records reviewed workflow write approvals. See
  [Security readiness](Harden_repository_security.md#security-readiness-) for
  governance requirements and the engineering dashboard checks.

Exclusions apply to individual checks. `.gitignore` does not exclude tracked
files from these checks.

## Use native tools or Docker 🐳

Pinned images help keep tool versions consistent. The container-capable quality
checks use their pinned Docker images by default, locally and in CI, even when
native tools are installed. This also reduces access to the host's files and
network. To opt out for a command when the native tool is available:

```shell
FORCE_USE_DOCKER=false make lint-markdown-format
```

Native mode is not recommended because tools inherit the user's or runner's file
and network access. The pipeline-contract and security-readiness checks always
run natively. The security-readiness check emits one warning, but does not fail,
when `FORCE_USE_DOCKER=false` is set. To make the opt-out persistent for local
development, set it in the team's shell profile. For a CI composite action, set
`FORCE_USE_DOCKER` to `"false"` in its `.github/actions/<check>/action.yaml`
step and ensure the native tool is available on the runner. This is not
recommended.

Container mode calls `docker` and needs a working runtime. A Podman shell alias
is not available to these scripts, so provide a `docker` executable as explained
in [Build Docker images](Build_Docker_images.md). The Markdown frontmatter check
still needs host `python3`. The pipeline-contract check needs host `yq` and
`jq`, while security readiness needs host `yq`, `jq` and `date`. Neither has a
Docker fallback. The Prettier container needs network access and a writable
checkout. Use `VERBOSE=true` on a failing target to see its commands.

## Add project checks ➕

The included checks cover the template's own files. Your project will need its
own, for example a type checker, an architecture rule or a licence check.

Add a check target in a module, a `*.mk` file under `scripts/`, and make it a
prerequisite of `lint` or another lifecycle target. A new check must handle its
own `check=...` file scope. See
[Make modules](Use_Bash_and_Make.md#make-modules) for an example.

Design a new check so it works as well for an agent as for a person:

- Make it deterministic. Pin the tool, and avoid the network where you can.
- Make it fast, or give its gate `paths` so it runs only when relevant files
  change.
- Make each finding actionable. Name the file, the rule and the reason.
- Keep it read-only. Put anything that rewrites files behind `make format`.
- Separate the code from the environment. When the check cannot run for a reason
  outside the code, such as a missing tool or a stopped Docker daemon, print a
  line starting with `PREREQUISITE:` that says how to fix it. If that is the
  only problem, also write `prerequisite` to `QUALITY_GATE_RESULT_FILE` when the
  hook supplies that path, then exit non-zero. The line alone does not downgrade
  a failed gate. Follow the
  [prerequisite reporting contract](Run_quality_gate_on_agent_stop.md#gates-that-cannot-run-).

Then decide where the check runs. A target under `make lint` runs in the Stop
hook and whenever someone runs `make lint`. To run it in the hook on its own,
for example as a warning or only for some paths, add a gate in
`scripts/config/quality-gates.d/`. See
[Add or change a gate](Run_quality_gate_on_agent_stop.md#add-or-change-a-gate-).
Pre-commit and the pipeline's commit stage call each check individually. Add
yours to [`pre-commit.yaml`](../../../scripts/config/pre-commit.yaml) and the
CI/CD workflows as well, as the included checks are.

When editing a pipeline workflow, put the purpose comment after `name`. Follow
it with `on`, `concurrency` (with a two-line comment), `permissions: {}`, then
`env` if needed and `jobs`. In each runner job, put `name`, `runs-on`, the
minimum `permissions` and `timeout-minutes` first. Put job-specific settings
next and `steps` last. Jobs that call a reusable workflow use `uses` instead.
Set the runner, timeout and steps in the called workflow. Each reusable stage
and the notification workflow has its own concurrency group per caller run and
attempt, so it does not share the caller's group.
