# Write and run Bash tests 🧪

- [Write and run Bash tests 🧪](#write-and-run-bash-tests-)
  - [Prerequisites and discovery 🔍](#prerequisites-and-discovery-)
  - [Write a small suite 📝](#write-a-small-suite-)
  - [Capture expected failures 🚨](#capture-expected-failures-)
  - [Stub external commands 🧩](#stub-external-commands-)
  - [Use isolated fixtures 📁](#use-isolated-fixtures-)
  - [Run and debug suites 🔧](#run-and-debug-suites-)

The template provides a Bash test harness in
[test.lib.sh](../../../scripts/tests/test.lib.sh) and a suite runner in
[run-test-suites.sh](../../../scripts/tests/run-test-suites.sh). Use them for
repository scripts and Make wrappers. `make test` runs the fast suites. Attach
other fast tests to `test` and slower tests to `test-slow`. See
[Use Bash and Make](Use_Bash_and_Make.md#compose-with-root-lifecycle-targets).

## Prerequisites and discovery 🔍

Complete the [quick start](../../../README.md#quick-start-) and run
`make toolchain-verify-gnu`. Tests require the GNU Bash and userland versions
used by the scripts. Execute the commands below from the repository root.

The runner discovers `*.test.sh` files under `scripts/`, including tracked files
and non-ignored untracked files. A nearby `tests/` directory is a convention,
not a discovery filter. Make each suite executable. A discovered non-executable
suite fails the run.

The template owns the roots listed in
[template-tests.yaml](../../../scripts/config/template-tests.yaml). The template
maintains this inventory when roots or suites change. Adopters do not edit it.
All other folders belong to the repository without configuration. Extra suites
inside a template root fail inventory validation. Move them to a
repository-owned folder.

Template suites test the template's own tooling, so they run automatically only
in the template's source repository, named by `source` in the inventory. The
runner looks for a Git remote that points at `github.com/<source>`, in HTTPS or
SSH form. In CI, `actions/checkout` sets `origin` to the workflow's repository.
Template contributors clone the template or add it as the `upstream` remote. In
a repository created from the template, the template suites are skipped and
repository suites still run. A skip prints
`Template Bash suites skipped: <reason>` and counts no suites. The inventory is
still validated.

Set `TEST_TEMPLATE` to override the detection. `true` runs the template suites
in any repository, for example after changing template scripts. `false` skips
them, also in the source repository. The default is `auto`:

```shell
TEST_TEMPLATE=true make test
make test-all TEST_TEMPLATE=true
```

The switch applies to the Make test targets and to direct runner calls with
`TEST_OWNER=template`. A direct call without `TEST_OWNER` runs every suite. To
keep the setting for your local runs, export it from your shell profile, for
example `export TEST_TEMPLATE=true`.

Suites ending in `.slow.test.sh` are slow. Other suites are fast. Choose the
slow suffix when measured runtime or setup costs justify it. For example:

```text
scripts/docker/tests/docker.lib.test.sh                 template, fast
scripts/docker/tests/docker.slow.test.sh                template, slow
scripts/developer-tools/tests/check-version.test.sh     repository, fast
scripts/release/tests/package-artifact.test.sh          repository, fast
scripts/release/tests/package-artifact.slow.test.sh     repository, slow
```

The fast packaging suite can stub external tools. A slow suite can exercise them
with a large temporary fixture. Each suite is selected as a whole. A direct
suite invocation always runs every registered test in it.

The example below sources `../../tests/test.lib.sh` from its chosen layout.
Adjust the relative path for a different suite location. Public template
libraries are the `*.lib.sh` files directly inside template roots, such as
`scripts/docker/docker.lib.sh` and `scripts/cicd/github-actions.lib.sh`. Other
helpers inside template `tests/` folders are internal. Source public libraries
instead of copying or editing them. Put repository extensions in their own
folders, even when they extend template functionality. Propose needed changes
upstream and record approved local exceptions in the pull request.

Real-Docker suites need a running Docker daemon and their pinned images. Suites
that stub Docker can run without the daemon.

If a test cannot run because a tool or service is missing, print a line to
stderr starting with `PREREQUISITE:` that names it and how to check it, then
return `77` from the test function. `test-isolate-path` does this for you. The
runner then reports the test as `UNAVAILABLE`, not `FAIL`. That is still not a
pass. A Make aggregate returns failure when any selected suite is unavailable or
fails. A direct runner call returns 77 when unavailable prerequisites are the
only problem. A genuine failure takes precedence.

## Write a small suite 📝

Create `scripts/developer-tools/check-version.lib.sh`:

```shell
#!/usr/bin/env bash

set -euo pipefail

# Validate and print a tool version.
#
# Usage:
#   $ source ./scripts/developer-tools/check-version.lib.sh

# ==============================================================================

# shellcheck disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../cicd/github-actions.lib.sh"

# Print the supplied version or report a missing value.
# Arguments:
#   $1=[tool version]
function check-version() {
  local version="${1:-}"
  if [[ -z "$version" ]]; then
    print-diagnostic error "version is required"
    return 2
  fi

  printf 'Checking tool version %s\n' "$version" || return "$?"
  return 0
}
```

Create `scripts/developer-tools/tests/check-version.test.sh`:

```shell
#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317,SC2329

set -euo pipefail

# Test version validation without running an external tool.
#
# Usage:
#   $ ./scripts/developer-tools/tests/check-version.test.sh
#
# Options:
#   VERBOSE=true  # Show all the executed commands, default is 'false'
#
# Exit codes:
#   0 - All tests passed
#   Other - A test or the harness failed, or a prerequisite was unavailable

# ==============================================================================

source "$(dirname "${BASH_SOURCE[0]}")/../../tests/test.lib.sh"
source "$(dirname "${BASH_SOURCE[0]}")/../check-version.lib.sh"

# Run the version validation tests from the repository root.
function main() {
  cd "$TEST_REPO_ROOT" || return "$?"
  test-run-suite test-check-version-with-value test-check-version-without-value
  return 0
}

# ==============================================================================

function test-check-version-with-value() {
  # Arrange
  local version='1.2.3'
  # Act
  test-capture check-version "$version"
  # Assert
  assert-equal 0 "$TEST_STATUS" "exit status"
  assert-equal "Checking tool version $version" "$TEST_STDOUT" "version"
  assert-equal "" "$TEST_STDERR" "stderr"
  return 0
}

function test-check-version-without-value() {
  # Arrange: omit the version argument.
  # Act
  test-capture check-version
  # Assert
  assert-equal 2 "$TEST_STATUS" "exit status"
  assert-equal "" "$TEST_STDOUT" "stdout"
  assert-contains "$TEST_STDERR" "version is required"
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
```

The ShellCheck directives account for sourced files and test functions called
indirectly by the harness. Use them only where needed. Make the suite executable
and run it:

```shell
chmod +x scripts/developer-tools/tests/check-version.test.sh
./scripts/developer-tools/tests/check-version.test.sh
```

Expect two `PASS` lines and a summary showing two passing tests. Register each
test explicitly in `test-run-suite`. It does not discover functions by name. An
empty test list fails. When adding behaviour, first check that the new test
fails for the intended reason, then implement the behaviour and rerun it.

## Capture expected failures 🚨

Each test runs in a subshell with `set -e` enabled. An unexpected failed command
fails the test immediately. Calling `exit 0` also fails a test because it did
not return normally. Do not use exit status `77` to skip a failing test. It
means a prerequisite is missing.

`test-capture` runs a command or function in a subshell and records:

| Variable      | Value                                            |
| ------------- | ------------------------------------------------ |
| `TEST_STATUS` | Exit status of the command.                      |
| `TEST_STDOUT` | Standard output, with trailing newlines removed. |
| `TEST_STDERR` | Standard error, with trailing newlines removed.  |

It returns success so the test can assert an expected non-zero status. Always
assert `TEST_STATUS` as well as relevant output. The captured command reads from
`/dev/null`, has tracing disabled and does not inherit `VERBOSE`. Variable and
directory changes inside it do not persist in the test.

Call `test-capture` directly. Avoid putting test functions or the suite runner
inside `if`, `!`, `&&` or `||` to handle failure, because those contexts can
disable Bash's errexit behaviour. For assertions, use the harness helpers:

| Helper                                          | Arguments                                                 |
| ----------------------------------------------- | --------------------------------------------------------- |
| `assert-equal`                                  | Expected value, actual value, optional description.       |
| `assert-contains` / `assert-not-contains`       | Text to search, fixed string, optional description.       |
| `assert-matches`                                | Value, extended regular expression, optional description. |
| `assert-file-exists` / `assert-file-not-exists` | File path.                                                |
| `assert-file-has-line`                          | File path, exact line.                                    |
| `assert-files-identical`                        | Expected file, actual file.                               |

For exact output including trailing newlines, write to a fixture file and use
`assert-files-identical`.

To test code that reports a missing prerequisite, capture it and assert status
`77`. The test passes, and the suite is not marked as unavailable.

## Stub external commands 🧩

The harness creates a fresh `STUB_DIR` at the front of each test's `PATH`. Use
`test-stub` to replace a command with a small Bash body and record its
arguments. To exercise the Compose status helper without starting Docker, first
source its library alongside the other suite imports:

```shell
source "$(dirname "${BASH_SOURCE[0]}")/../../docker/docker.lib.sh"
```

Isolate the path before creating the Docker stub:

```shell
function test-compose-status() {
  # Arrange
  test-isolate-path
  mkdir -p "$TEST_TMP/compose"
  printf 'services: {}\n' > "$TEST_TMP/compose/compose.yaml"
  test-stub docker 'exit 0'

  # Act
  file='' \
  compose_dir="$TEST_TMP/compose" \
  project=guide-demo \
    test-capture docker-compose-status

  # Assert
  assert-equal 0 "$TEST_STATUS" "exit status"
  assert-equal "" "$TEST_STDERR" "stderr"
  assert-stub-called docker "compose version"
  assert-stub-called docker "compose --project-name guide-demo ps"
  return 0
}
```

Add the function to a suite and its `test-run-suite` list. To simulate a
failure, use a body such as `echo "daemon unavailable" >&2; exit 1` and assert
the result. Stub bodies have access to their arguments through `"$@"` and to
exported variables.

`test-stub-calls docker` prints the recorded calls. Each argument is escaped
with Bash `printf %q`, so paths containing spaces need the corresponding escaped
form in `assert-stub-called`. `assert-stub-not-called` checks that no call was
recorded. Repeating `test-stub` replaces the body but keeps recorded calls
within that test.

The stub executable is a symlink to the shared dispatcher. Never write to that
symlink. Replace its body with `test-stub`. A stub only intercepts commands
resolved through `PATH`, so it does not replace an absolute executable path.

## Use isolated fixtures 📁

Each test gets `TEST_TMP` for scratch files. The harness removes it afterwards
and isolates shell state and Git identity/configuration. It does not isolate the
filesystem or network: scripts can still affect real resources. Put fixtures
under `TEST_TMP` and stub external commands before exercising them.

`test-isolate-path` restricts `PATH` to the harness's base tools plus tools you
name. Call it before creating command stubs when testing missing-tool or
fallback behaviour. For example, `test-isolate-path make` retains Make as well
as the base tools. Name every tool in the first call. Invalid names or a later
call with a new tool fail the test.

Use `test-create-repo "$TEST_TMP/repo" path/to/file ...` when the script needs
Git history. It creates a repository on `main` with one initial commit and the
requested repository files. Executable files are symlinked to the real checkout
for speed. Do not edit, `chmod` or `touch` those links. Create or copy separate
fixture files when a test needs to change them.

For shared, read-only fixture setup, define `test-suite-setup` and
`test-suite-teardown`. The harness calls them once before and after the suite.
They can use `SUITE_TMP`, which is removed on exit. Per-test variables such as
`TEST_TMP` and `STUB_DIR` are not available there. Teardown runs even when setup
or a test fails. Keep it safe to run after incomplete setup.

## Run and debug suites 🔧

Run one suite directly or restrict discovery to a directory:

```shell
./scripts/quality/tests/check-file-format.test.sh
dir=scripts/quality ./scripts/tests/run-test-suites.sh
make test
make test-slow
make test-all
```

`make test` selects template and repository fast suites. `make test-slow`
selects both owners' slow suites. `make test-all` runs both aggregates. Template
suites run only where they are [switched on](#prerequisites-and-discovery-) by
the source repository or `TEST_TEMPLATE`. All three keep going after a failure,
including repository prerequisites attached to either aggregate. The four Bash
leaves can run independently:

```shell
make --keep-going test-template-fast test-template-slow
make --keep-going test-bash-fast test-bash-slow
```

The first command selects template Bash suites. The second selects only
repository Bash suites. Non-Bash tests use their own targets. Attach independent
targets to `test` or `test-slow`, never to a Bash leaf. Keep-going attempts
independent targets after a failure. It cannot run a target with a failed
prerequisite, continue within a failed recipe or recover from interruption. It
covers discoverable suites and registered targets, not ignored files,
unregistered test functions or unregistered non-Bash tests.

The direct runner defaults to all owners and tiers without needing the manifest.
Set `TEST_OWNER=template|repository` and `TEST_TIER=fast|slow` to filter it.
`TEST_TEMPLATE` takes effect only with `TEST_OWNER=template`. `dir` intersects
selection with a directory. An excluded tier is reported as `Other tier`, not
passed. An empty repository group is normal, but `Suites: 0` does not prove that
the intended suite ran. Check its owner, tier and directory filters, or invoke
the suite directly.

Owner-filtered runs need `yq` and `jq` to validate the complete inventory.
Missing or unusable tools are unavailable prerequisites. The runner reports the
tool's diagnostic when it cannot start. If mise reports that its version is too
old, follow [Update Dependencies](./Update_Dependencies.md#mise-tools). Invalid
or stale inventories fail before any suite starts. Discovery excludes ignored
and deleted files and does not descend into nested Git repositories unless `dir`
points inside one.

The suite runner starts all selected suites in parallel, then prints their
output in a stable order and a summary of passed, failed and unavailable suites.
The exit status is non-zero unless every suite passed. Each failed suite comes
with a `VERBOSE=true` command to rerun it. During a review, report failures
rather than changing tests or the environment.

Within a suite, `TEST_JOBS` controls parallel tests and defaults to the CPU
count. It does not limit how many suites the runner starts. For a sequential,
verbose diagnostic run, use one suite:

```shell
TEST_JOBS=1 VERBOSE=true ./scripts/developer-tools/tests/check-version.test.sh
```

`VERBOSE=true` enables tracing and shows output from passing tests. To trace a
captured command itself, pass `bash -x` explicitly to `test-capture`, because
capture suppresses the harness's tracing. Debug output may include command
arguments, so use synthetic test data.

For timing data, set `TEST_PROFILE` to a writable file outside the checkout. The
harness appends each test's start time, end time and name. On interruption, the
harness stops running test process groups, waits up to `TEST_STOP_TIMEOUT`
seconds (default five), then kills remaining processes before teardown.
