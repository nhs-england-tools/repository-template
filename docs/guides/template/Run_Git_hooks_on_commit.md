# Run Git hooks on commit 🪝

- [Run Git hooks on commit 🪝](#run-git-hooks-on-commit-)
  - [Install and run 🚀](#install-and-run-)
  - [What runs on commit 🔍](#what-runs-on-commit-)

## Install and run 🚀

Review and trust `mise.toml` before installing the hooks. Run these commands
from the repository root. If you already ran `make config`, the hooks are
installed and you can skip `make githooks-config`:

```shell
mise trust mise.toml
make githooks-config
make githooks-run
```

`make githooks-run` runs the configured hooks once. The lint hooks check only
staged files, so commits stay fast. Run `make lint` to check every tracked file.
The secret hooks scan committed history and staged changes. The staged scan
reads the Git index even when the hooks are run against all files. Run
`make scan-secrets check=all` to check other local changes. See
[Scan secrets](Scan_secrets.md) for scopes and limitations.

## What runs on commit 🔍

After installation, pre-commit runs the entries in
[`pre-commit.yaml`](../../../scripts/config/pre-commit.yaml) on each commit. CI
reuses the Make targets, but a successful hook does not prove every CI check
ran.

Security readiness always checks the repository baseline, even when no files are
selected. Run it alone with:

```shell
pre-commit run check-security-readiness --config scripts/config/pre-commit.yaml --all-files
```

See [Security readiness](Harden_repository_security.md#security-readiness-) for
local rules and dashboard checks that require remote state.

The test hook runs `make test`, the fast test tier, and needs its tools. Suites
that need a running Docker daemon are slow and run with `make test-slow`, not on
commit. The agent quality gate is separate. See
[Run the quality gate when the agent stops](Run_quality_gate_on_agent_stop.md).
