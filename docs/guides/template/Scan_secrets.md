# Scan secrets 🔐

- [Scan secrets 🔐](#scan-secrets-)
  - [Choose a scan 🧭](#choose-a-scan-)
  - [Configure the scanner 🔧](#configure-the-scanner-)
  - [Respond to exposed secrets 🚨](#respond-to-exposed-secrets-)

## Choose a scan 🧭

Scan for credentials before sharing or committing changes. From the repository
root, scan committed history available locally:

```shell
make scan-secrets
```

The default `check=whole-history` scans committed history, not uncommitted
files. CI uses this mode. The pre-commit hooks scan both history and staged
changes.

Check staged changes, working-tree files and branch commits together:

```shell
make scan-secrets check=all
```

The working-tree scan can include untracked files. Branch scanning needs a
locally available base. Unfetched history is not inspected. To scan only the
staged changes:

```shell
make scan-secrets check=staged-changes
```

The scanner uses Docker by default and supports linked Git worktrees. Unreadable
history or staged diffs fail the scan rather than reporting success. See
[`scan-secrets.sh`](../../../scripts/quality/scan-secrets.sh) for all modes. The
Copilot Stop gate scans existing files changed during the turn, including
untracked files. It fails if the changed-file list is unavailable. Run
`make scan-secrets check=working-tree-changes` for a manual working-tree scan.

## Configure the scanner 🔧

Add custom patterns to [`gitleaks.toml`](../../../scripts/config/gitleaks.toml).
Review findings before adding false-positive fingerprints to
[`.gitleaksignore`](../../../scripts/config/.gitleaksignore). The optional
`scripts/config/.gitleaks-baseline.json` is a separate JSON baseline.

Keep the existing full-history commit-stage scan so new patterns also check
older commits available to CI.

## Respond to exposed secrets 🚨

Revoke or rotate exposed credentials first. Removing Git history does not
invalidate credentials or remove existing copies. Coordinate history rewriting
with maintainers using
[GitHub's sensitive-data removal guidance](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository).
Tools include [BFG Repo-Cleaner](https://github.com/rtyley/bfg-repo-cleaner) and
[git-filter-repo](https://github.com/newren/git-filter-repo).
