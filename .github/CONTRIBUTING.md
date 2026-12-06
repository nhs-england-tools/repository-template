# Contributing 🤝

Thank you for helping improve this project.

## Before you contribute 📋

- Read the [Code of Conduct](CODE_OF_CONDUCT.md).
- Check the repository's GitHub Issues for an existing report or discussion
  before opening a new one. Use the issue forms for support, bugs, and feature
  requests.
- Report suspected security vulnerabilities through the private route in
  [SECURITY.md](SECURITY.md). Do not disclose vulnerabilities in public issues
  or pull requests.
- Follow the project's documented requirements for approvals, accessibility,
  information governance, security, and clinical safety where they apply.

## Protect sensitive information 🔒

Do not add patient information, personal data, credentials, security-sensitive
details, or other confidential information to issues, pull requests, source
code, test fixtures, logs, or screenshots. Use synthetic or properly anonymised
examples. Review output before sharing it, and follow the applicable
[NHS data safety guidance](https://digital.nhs.uk/data-and-information/keeping-data-safe-and-benefitting-the-public)
and your organisation's policies.

## Set up your environment 🛠️

Start with the prerequisites and setup steps in the [README](../README.md).

If the adopted project needs additional dependencies or setup, document and
maintain those steps in its README and Makefile.

## Make a focused change 🎯

- Keep each change focused on one problem or outcome.
- Discuss larger or breaking changes with the maintainers before investing in
  implementation.
- Add or update tests and documentation when behaviour or instructions change.
- When adding or renaming a template capability, update the
  [capability summary](../docs/guides/template/README.md#template-capabilities-).
- When changing template file ownership, extension points or adoption checks,
  review the
  [repository-template-sync plugin](https://github.com/NHSDigital/agent-plugins/tree/main/plugins/repository-template-sync)
  for required updates. Coordinate any plugin changes and tests in
  `NHSDigital/agent-plugins`.
- Follow the conventions already used in the repository. Use approved
  dependencies and follow the project's licensing and supply-chain requirements.
- Keep changes reviewable. Do not include generated files or unrelated clean-up
  unless the project requires them.

## Run checks ✅

Run the available checks from the repository root before opening a pull request:

```shell
make lint
make test
```

`make lint` checks file formats, Markdown formatting and links, shell scripts,
pipeline contracts and security readiness. Secret scanning is a separate target,
`make scan-secrets`. `make test` is the quick-feedback target for development.
It runs fast template and repository Bash suites. Attach independent fast
project tests to `test` and slower tests to `test-slow` from repository Make
modules. `make test-slow` includes template suites that need a Docker daemon.
`make test-all` attempts both tiers and CI runs it in the test stage. Extend the
lifecycle with the project's build, type checks, security checks and other
required quality gates.

## Name your pull request 🏷️

The title of the pull request becomes the squash commit on `main` and
contributes to the release. Use
[Conventional Commits](https://www.conventionalcommits.org/) in the form
`type(optional scope): description`. These examples assume an existing release
and no other unreleased commits. The first release is `1.0.0`:

- `feat(api): add patient search` creates a minor release.
- `fix: handle an empty NHS number` creates a patch release.
- `docs: explain the release flow` creates no release.

Add `!` before the colon for a breaking change. The
[quick reference](../docs/guides/template/Publish_releases.md#quick-reference-for-contributors-)
lists every type and explains the title check.

## Open a pull request 🔀

CI runs on pull requests, the merge queue and pushes to `main`, not on a pushed
branch alone. Open a draft pull request to see CI results early.

Use the [pull request template](PULL_REQUEST_TEMPLATE.md) and:

- Sign every commit on your branch. GitHub checks branch commits against the
  signed commits rule, so an unsigned commit can block the squash merge. See
  [Sign Git commits](../docs/guides/template/Sign_Git_commits.md).
- Explain what changed and why. Link the related issue or decision where
  relevant.
- List the commands you ran and their results. If a check could not run, say
  why.
- Describe relevant risks, compatibility effects, data handling, and deployment
  or operational changes.
- Update documentation when setup, behaviour, or support routes change.
- Complete the checklist accurately, including its sensitive-information
  declaration.

Maintainers apply the project's review, approval, and protected-branch rules.
These rules should be documented by the project team after adopting this
template.

## When main is broken 🚨

The CI/CD pipeline runs every stage on each push to `main`. When configured,
notifications report failures and recovery to the team's Microsoft Teams alerts
channel. See
[pipeline notifications](../docs/guides/template/Configure_pipeline_notifications.md)
for delivery and suppression limits.

- Stop merging to `main` until it is green again. Only the fix or the revert may
  merge.
- The author of the breaking change owns the fix. Anyone may help.
- Fix forward only when the fix is quick. If `main` is still broken 10 minutes
  after the message, revert the change and fix it on a branch.
- Re-run a failed job only when the change clearly did not cause the failure,
  such as a runner outage, and say so in the channel. A passing re-run posts
  recovery when the notification conditions are met.

A project can change the time limit when it adopts this template. Update the
message in
[notify-pipeline-status.jq](../scripts/cicd/notify-pipeline-status.jq) to match.

## Tailor this guide when adopting the template 🧩

Before accepting contributions to an NHS project created from this template,
follow
[Set up a new repository](../docs/guides/template/Set_up_a_new_repository.md) to
open the setup issue in the new repository and complete its checklist in an
initial setup pull request. Ask a project maintainer and the relevant security
or policy owner to review the changes before closing the issue and accepting
contributions. Tailor this guide to the project's setup, tests, review rules and
release process as described in the setup guide. This template is a starting
point, not a complete contribution process for every NHS project.
