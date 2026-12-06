# Developer guides 📚

- [Developer guides 📚](#developer-guides-)
  - [Find a guide by task 🔎](#find-a-guide-by-task-)
  - [Recommended onboarding 🧭](#recommended-onboarding-)
  - [Template capabilities 🧩](#template-capabilities-)
  - [Keep a repository in sync with the template 🔄](#keep-a-repository-in-sync-with-the-template-)
  - [Related documentation 🔗](#related-documentation-)

Choose a task below to find the right guide. If you are adopting the template,
start with [Set up a new repository](Set_up_a_new_repository.md). If you are
joining an existing project, complete its
[repository quick start](../../../README.md#quick-start-).

## Find a guide by task 🔎

| I want to…                                                | Guide                                                                          |
| --------------------------------------------------------- | ------------------------------------------------------------------------------ |
| Set up a new repository                                   | [Set up a new repository](Set_up_a_new_repository.md)                          |
| Keep a repository in sync with the template               | [Repository template sync](#keep-a-repository-in-sync-with-the-template-)      |
| Set up the development tools                              | [Quick start](../../../README.md#quick-start-)                                 |
| Add a Make target or script                               | [Use Bash and Make](Use_Bash_and_Make.md)                                      |
| Remove generated files or local Docker resources          | [Cleanup options](Use_Bash_and_Make.md#clean-up-files-and-docker-resources-)   |
| Run linters, format Markdown or configure exclusions      | [Run and configure quality checks](Run_and_configure_quality_checks.md)        |
| Write or debug a shell test suite                         | [Write and run Bash tests](Write_and_run_Bash_tests.md)                        |
| Build, tag and run a Docker image                         | [Build Docker images](Build_Docker_images.md)                                  |
| Start and inspect a local service stack                   | [Run services with Docker Compose](Run_Docker_Compose_services.md)             |
| Understand the checks that run on commit                  | [Run Git hooks on commit](Run_Git_hooks_on_commit.md)                          |
| Configure checks when a Copilot agent finishes            | [Run the quality gate when the agent stops](Run_quality_gate_on_agent_stop.md) |
| Scan for committed or uncommitted secrets                 | [Scan secrets](Scan_secrets.md)                                                |
| Sign commits with GPG or SSH                              | [Sign Git commits](Sign_Git_commits.md)                                        |
| Review workflow permissions and security controls         | [Harden repository security](Harden_repository_security.md)                    |
| Connect SonarQube Cloud analysis                          | [Configure SonarQube Cloud](Configure_SonarQube_Cloud.md)                      |
| Name a pull request or fix a failed release               | [Publish releases](Publish_releases.md)                                        |
| Send pipeline notifications to a Teams channel            | [Configure pipeline notifications](Configure_pipeline_notifications.md)        |
| Update tools, images, actions or application dependencies | [Update Dependencies](Update_Dependencies.md)                                  |

## Recommended onboarding 🧭

Complete the [quick start](../../../README.md#quick-start-), then run
`make help` to see available commands. Read
[Use Bash and Make](Use_Bash_and_Make.md) when adding targets, scripts or
service Makefiles.

Use [quality checks](Run_and_configure_quality_checks.md) to validate changes,
[Git hooks](Run_Git_hooks_on_commit.md) to understand commit checks, and
[secret scanning](Scan_secrets.md) for additional scan modes. When changing
scripts, run the relevant suite during development. The
[Bash test guide](Write_and_run_Bash_tests.md) explains the fast and slow tiers.

## Template capabilities 🧩

These capabilities are shipped with the template unless noted otherwise. The
table shows what to run, where to find the implementation and which guide
explains how to use it.

The `format`, `lint` and `test` Make targets serve the whole project. They start
with the template's formatting, checks and Bash tests. Extend them with the
project's formatters, checks and fast tests without removing the existing work.
Follow [Use Bash and Make] for module and library patterns.

Project environment setup, dependency installation, type checking, artefact
builds, publishing and deployment remain placeholders. CI/CD calls `make build`,
`make publish` and `make deploy` in their corresponding stages. Implement these
recipes and configure artefact transfer for the application delivery pipeline.
SonarQube Cloud and Teams notifications need configuration.

| Capability                                    | Tool                               | Run it                                                                                                 | Entry point                                                                         | Guide                                                                          |
| --------------------------------------------- | ---------------------------------- | ------------------------------------------------------------------------------------------------------ | ----------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| Project lifecycle and Make modules            | GNU Make and project tools         | `make help`, `make format`, `make lint`, `make test`, `make check`                                     | [Makefile](../../../Makefile)                                                       | [Use Bash and Make]                                                            |
| Toolchain pinning and upgrades                | mise                               | `make config`, `make toolchain-upgrade`                                                                | [mise.toml](../../../mise.toml)                                                     | [Update Dependencies]                                                          |
| GNU prerequisites                             | GNU Bash, Make and userland tools  | `make toolchain-verify-gnu`, `make toolchain-install-gnu-macos` (macOS only, via Homebrew)             | [verify-gnu.sh](../../../scripts/toolchain/verify-gnu.sh)                           | [Quick start](../../../README.md#quick-start-)                                 |
| Git hooks                                     | pre-commit                         | On commit after `make config`, or `make githooks-run`                                                  | [pre-commit.yaml](../../../scripts/config/pre-commit.yaml)                          | [Run Git hooks on commit](Run_Git_hooks_on_commit.md)                          |
| Secret scanning                               | Gitleaks                           | `make scan-secrets` for history, `make scan-secrets check=all` for local changes                       | [scan-secrets.sh](../../../scripts/quality/scan-secrets.sh)                         | [Scan secrets](Scan_secrets.md)                                                |
| File format                                   | editorconfig-checker               | `make lint-file-format`                                                                                | [check-file-format.sh](../../../scripts/quality/check-file-format.sh)               | [Quality checks]                                                               |
| Markdown lint                                 | markdownlint                       | `make lint-markdown-format`                                                                            | [check-markdown-format.sh](../../../scripts/quality/check-markdown-format.sh)       | [Quality checks]                                                               |
| Markdown formatting                           | Prettier                           | `make format-markdown`                                                                                 | [format-markdown.sh](../../../scripts/quality/format-markdown.sh)                   | [Quality checks]                                                               |
| Markdown links                                | Lychee                             | `make lint-markdown-links`                                                                             | [check-markdown-links.sh](../../../scripts/quality/check-markdown-links.sh)         | [Quality checks]                                                               |
| Shell lint and comment length                 | ShellCheck and built-in checks     | `make lint-shell`                                                                                      | [check-shell-lint.sh](../../../scripts/quality/check-shell-lint.sh)                 | [Quality checks]                                                               |
| Pipeline contract                             | Bash, yq and jq                    | `make lint-pipeline-contract`                                                                          | [check-pipeline-contract.sh](../../../scripts/quality/check-pipeline-contract.sh)   | [Quality checks]                                                               |
| Security readiness                            | Bash, yq and jq                    | `make lint-security-readiness`                                                                         | [check-security-readiness.sh](../../../scripts/quality/check-security-readiness.sh) | [Harden repository security]                                                   |
| Check scopes and PR base detection            | Git and Bash                       | `check=all`, `check=staged-changes`, `check=working-tree-changes`, `check=branch` on file checks       | [git-files.lib.sh], [git-base.lib.sh]                                               | [Quality checks]                                                               |
| Agent quality gate                            | GitHub Copilot hooks               | Copilot Stop normally skips unchanged turns and selects by changed paths. Or run `make quality-gate`   | [quality-gates.yaml](../../../scripts/config/quality-gates.yaml)                    | [Run the quality gate when the agent stops](Run_quality_gate_on_agent_stop.md) |
| Bash test harness                             | Bash                               | Included in `make test`                                                                                | [run-test-suites.sh](../../../scripts/tests/run-test-suites.sh)                     | [Write and run Bash tests](Write_and_run_Bash_tests.md)                        |
| Docker image lifecycle and metadata           | Docker or Podman via `docker`      | `make docker-build`, `make docker-run`, `make docker-push` for a project image                         | [docker.lib.mk](../../../scripts/docker/docker.lib.mk)                              | [Build Docker images]                                                          |
| Dockerfile lint                               | Hadolint                           | `make docker-lint`, also required by `make docker-build`                                               | [dockerfile-linter.sh](../../../scripts/docker/dockerfile-linter.sh)                | [Build Docker images]                                                          |
| Compose services                              | Docker Compose                     | `make docker-compose-up`, `make docker-compose-status`, `make docker-compose-logs` for a project stack | [docker.lib.mk](../../../scripts/docker/docker.lib.mk)                              | [Run services with Docker Compose](Run_Docker_Compose_services.md)             |
| Effective version files                       | Bash                               | `make version-create-effective-file`                                                                   | [docker.lib.sh](../../../scripts/docker/docker.lib.sh)                              | [Versioning](Build_Docker_images.md#versioning)                                |
| CI/CD stage structure and release workflow    | GitHub Actions                     | Pull requests, merge queue and `main` pushes, release on push to `main`, manual tag deployment         | [workflows](../../../.github/workflows/)                                            | [Workflow controls](Harden_repository_security.md#github-actions-)             |
| Semantic versioning and releases              | semantic-release                   | Pull request title check and release on push to `main`                                                 | [.releaserc](../../../.releaserc)                                                   | [Publish releases](Publish_releases.md)                                        |
| Static analysis                               | SonarQube Cloud                    | PRs or `main`: after unit tests pass, token and both variables available, `SONAR_DISABLED` not `true`  | [stage-2-test.yaml](../../../.github/workflows/stage-2-test.yaml)                   | [Configure SonarQube Cloud](Configure_SonarQube_Cloud.md)                      |
| Pipeline notifications                        | Microsoft Teams and Power Automate | When configured, `main` failure and recovery, publish failures and releases, deploy outcomes           | [notify-pipeline-status.sh](../../../scripts/cicd/notify-pipeline-status.sh)        | [Configure pipeline notifications](Configure_pipeline_notifications.md)        |
| Dependency update PRs                         | Dependabot                         | Daily checks for Docker, GitHub Actions, npm and uv, with a seven-day cooldown                         | [dependabot.yaml](../../../.github/dependabot.yaml)                                 | [Update Dependencies]                                                          |
| File and Docker resource cleanup              | Git and Docker helpers             | `make clean` previews Git cleanup by default but removes Docker artefacts immediately                  | [init.mk](../../../scripts/init.mk)                                                 | [Cleanup options](Use_Bash_and_Make.md#clean-up-files-and-docker-resources-)   |
| Commit signing guidance                       | GPG or SSH                         | Follow the guide to configure signing                                                                  | [Sign_Git_commits.md](Sign_Git_commits.md)                                          | [Sign Git commits](Sign_Git_commits.md)                                        |
| Community policies, ownership and issue forms | GitHub                             | Configure during repository setup, use when contributing and reporting                                 | [CONTRIBUTING.md](../../../.github/CONTRIBUTING.md)                                 | [Set up a new repository](Set_up_a_new_repository.md)                          |
| Copilot engineering instructions              | GitHub Copilot                     | Loaded by supported Copilot clients                                                                    | [copilot-instructions.md](../../../.github/copilot-instructions.md)                 | No separate guide                                                              |
| Editor settings and extension recommendations | VS Code                            | Open the repository in VS Code                                                                         | [settings.json](../../../.vscode/settings.json), [extensions.json]                  | No separate guide                                                              |
| Architecture Decision Records                 | Markdown template                  | Copy the template to record a decision and compare alternatives                                        | [ADR template](../../adr/ADR-nnn_Any_Decision_Record_Template.md)                   | [Technology Recommendations]                                                   |
| Technology recommendations                    | Reference guidance                 | Consult the NHS Tech Radar for approval before selecting a tool                                        | [Technology_Recommendations.md](../../adr/Technology_Recommendations.md)            | No separate guide                                                              |
| Team-owned guide area                         | Markdown                           | Add project guides under `docs/guides/`, outside `template/`                                           | [guides/README.md](../README.md)                                                    | No separate guide                                                              |

[Use Bash and Make]: Use_Bash_and_Make.md
[Update Dependencies]: Update_Dependencies.md
[Quality checks]: Run_and_configure_quality_checks.md
[Harden repository security]: Harden_repository_security.md
[Build Docker images]: Build_Docker_images.md
[Technology Recommendations]: ../../adr/Technology_Recommendations.md
[git-files.lib.sh]: ../../../scripts/quality/git-files.lib.sh
[git-base.lib.sh]: ../../../scripts/quality/git-base.lib.sh
[extensions.json]: ../../../.vscode/extensions.json

## Keep a repository in sync with the template 🔄

For a repository created from or modelled on this template, use the
[repository-template-sync plugin](https://github.com/NHSDigital/agent-plugins/tree/main/plugins/repository-template-sync).
You need read access to `NHSDigital/agent-plugins`. Follow the plugin's
installation instructions and start a new chat after installing it.

Start with a clean working tree in the target repository and ask Copilot:

> Sync this repository with the repository template.

The plugin's instructions say you can select a template branch, with `main` as
the default. They describe possible file changes and how project-owned content
is preserved. Review its report and changes before committing, and retain its
suggested `Template-Sync` trailer.

For a fork that shares Git history with the template, use Git merge or pull
instead. The plugin's instructions describe its full workflow and limitations.

## Related documentation 🔗

- [Contributing](../../../.github/CONTRIBUTING.md) describes preparing a change
  and opening a pull request.
- [Technology Recommendations](../../adr/Technology_Recommendations.md) provides
  candidate tools to compare when making a technology decision.
- The [ADR template](../../adr/ADR-nnn_Any_Decision_Record_Template.md) provides
  a structure for recording the decision and its alternatives.
