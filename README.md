# .github

The devantler-tech organization's GitHub home: its public profile and community defaults, the
declarative configuration of the GitHub organization itself (`deploy/`), and the shared CI/CD
building blocks every product repository uses, documented below. To make a small, credential-free
documentation contribution, start with [Contributing](CONTRIBUTING.md). The
[repository contract](AGENTS.md) carries the detailed ownership and engineering rules.

To find an application's README, CI results or manual-run form, follow the
[GitHub navigation guide](docs/github-navigation.md).

New repositories deliberately enrolled in Renovate inherit the organization's
[onboarding preset](renovate-config.json): recommended updates after a seven-day wait, with the
Dependency Dashboard disabled. Renovate [discovers this preset during onboarding](https://docs.renovatebot.com/config-presets/#grouporganization-level-presets).
Templates using Dependabot need no inactive Renovate config. Existing Renovate configurations
keep their own settings; this preset does not enroll repositories or replace them.

Workflow ownership follows three rules:

- Organization-required workflows cover pull-request concerns shared across repositories.
- Reusable workflows provide job-level behavior with more than one real caller;
  self-tests alone do not establish product reuse.
- A single-repository pipeline belongs in that repository, normally in its own CI/CD
  workflow, with local actions for smaller steps and repository rulesets for required checks.

Single-product publication jobs belong in their consuming repositories, not this shared catalogue.
The .NET package publisher retired with the deleted `dotnet-template`.

## Shared automation catalogue

The shared CI/CD building blocks used across devantler-tech projects — both **composite actions** and
**reusable `workflow_call` workflows** — in one maintained catalogue. Use this repository for new
consumers and changes. The former `maintenance` and `actions` repositories have been deleted after
migration; do not copy references from older examples. Their recovery limits and verified retirement
are recorded in [#84](https://github.com/devantler-tech/.github/issues/84) and
[#240](https://github.com/devantler-tech/.github/issues/240).

## Using them

An **action** is a step inside one of your jobs. A **reusable workflow** replaces a whole job. Both
are called by path from this repository, pinned to a full commit SHA:

```yaml
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      # an action — a step in your own job
      - uses: devantler-tech/.github/actions/validate-shell-pipelines@<full-commit-sha> # vX.Y.Z

  release:
    # a reusable workflow — the whole job comes from here
    uses: devantler-tech/.github/.github/workflows/create-release.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      id-token: write # the release token comes from the GitHub token broker; pass no App key
```

Replace `<full-commit-sha>` with the selected release's full 40-character commit SHA and `vX.Y.Z` with its version. The placeholders must be replaced before running these examples. The action and workflow indexes below link to their source or reference. Action READMEs and the collapsible workflow references describe the individual interfaces.

Run this revision on GitHub.com with GitHub Actions Runner **2.336.0 or newer**. Update self-hosted runners before adopting it. Internal [native self-repository references](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax#example-using-an-action-in-the-same-repository-as-the-workflow-at-the-running-commit-recommended) bind to the defining component's exact repository revision, independently of your checkout.

The diagram below shows how GitHub Workflows, Jobs, Steps, Reusable Workflows, and Actions relate.

```mermaid
---
title: GitHub Actions Relationship Diagram
---
flowchart TD
  A[Workflows] --> B[Jobs]
  B --> C([Reusable Workflows])
  B --> D[Steps]
  C --> D
  C --> B
  D --> E[Actions]
  E -.- F([Composite Actions])
  F --> D
  E -.- G([JavaScript Actions])
  E -.- H([Docker Container Actions])
```

## Actions

Each action reference documents its inputs, outputs and usage. The source link opens its executable
declaration. These are steps inside a caller-owned job, not required workflows.

<details>
<summary>Browse available interfaces</summary>

| Reference                                                                        | Purpose                                                                                                     | Source                                                           |
|----------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------|
| [aggregate-job-checks](actions/aggregate-job-checks/README.md)                   | Aggregate multiple job results into a single required check                                                 | [action.yaml](actions/aggregate-job-checks/action.yaml)          |
| [check-ci-run-budget](actions/check-ci-run-budget/README.md)                     | Opt-in, metadata-only 15-minute budget check for one exact completed workflow run                           | [action.yaml](actions/check-ci-run-budget/action.yaml)           |
| [create-issues-from-todos](actions/create-issues-from-todos/README.md)           | Create GitHub issues from TODO comments, with optional project integration                                  | [action.yaml](actions/create-issues-from-todos/action.yaml)      |
| [dependency-review](actions/dependency-review/README.md)                         | Scan a PR's dependency changes for vulnerabilities and disallowed licenses                                  | [action.yaml](actions/dependency-review/action.yaml)             |
| [diagnose-flux](actions/diagnose-flux/README.md)                                 | Dump Flux reconcile state, controller logs, and failing pod logs on a stuck deploy                          | [action.yaml](actions/diagnose-flux/action.yaml)                 |
| [prepare-read-only-workspace](actions/prepare-read-only-workspace/README.md)     | Audit the runner before checking out the repository without persistent Git credentials                      | [action.yaml](actions/prepare-read-only-workspace/action.yaml)   |
| [publish-app](actions/publish-app/README.md)                                     | Publish a release signed as the calling workflow on its release tag; refuses tags not on the default branch | [action.yaml](actions/publish-app/action.yaml)                   |
| [run-dotnet-tests](actions/run-dotnet-tests/README.md)                           | Test .NET solution or project with coverage                                                                 | [action.yaml](actions/run-dotnet-tests/action.yaml)              |
| [setup-container-builder](actions/setup-container-builder/README.md)             | Set up QEMU and Docker Buildx for multi-platform container builds                                           | [action.yaml](actions/setup-container-builder/action.yaml)       |
| [setup-ksail-cli](actions/setup-ksail-cli/README.md)                             | Install a chosen KSail CLI version and check its published checksum                                         | [action.yaml](actions/setup-ksail-cli/action.yaml)               |
| [upload-coverage](actions/upload-coverage/README.md)                             | Upload a Cobertura coverage report to GitHub Code Quality                                                   | [action.yaml](actions/upload-coverage/action.yaml)               |
| [upsert-issue](actions/upsert-issue/README.md)                                   | Create, update, reopen, or close a GitHub issue by title                                                    | [action.yaml](actions/upsert-issue/action.yaml)                  |
| [triage-stale-issues](actions/triage-stale-issues/README.md)                     | Remind inactive issues, then close after a further grace period                                             | [action.yaml](actions/triage-stale-issues/action.yaml)           |
| [validate-crossplane-manifests](actions/validate-crossplane-manifests/README.md) | Check Crossplane manifests against the provider versions your cluster runs                                  | [action.yaml](actions/validate-crossplane-manifests/action.yaml) |
| [validate-naming](actions/validate-naming/README.md)                             | Validate Kubernetes manifest and machine patch names                                                        | [action.yaml](actions/validate-naming/action.yaml)               |
| [validate-retired-repo-links](actions/validate-retired-repo-links/README.md)     | Catch links to retired repositories with documented historical exceptions                                   | [action.yaml](actions/validate-retired-repo-links/action.yaml)   |
| [validate-shell-pipelines](actions/validate-shell-pipelines/README.md)           | Detect early-exit assertions that can invert results under pipefail                                         | [action.yaml](actions/validate-shell-pipelines/action.yaml)      |

</details>

### Distribution

The catalogue actions share this repository and release stream. The three Marketplace actions
are Git submodules at their original `actions/` paths, pinned to independently published release
commits in their public repositories.

### Marketplace actions

| Action                                                                                                     | Purpose                                                | Catalogue source                                                                                                                                                     |
|------------------------------------------------------------------------------------------------------------|--------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| [setup-agent-skills-action](https://github.com/devantler-tech/setup-agent-skills-action)                   | Install skills for one or more coding agents           | [actions/setup-agent-skills](https://github.com/devantler-tech/setup-agent-skills-action/blob/f526e71368c09f8f670d5f1b85f44cb3821f3763/action.yml)                   |
| [update-agent-skills-action](https://github.com/devantler-tech/update-agent-skills-action)                 | Update installed skills and open reviewable update PRs | [actions/update-agent-skills](https://github.com/devantler-tech/update-agent-skills-action/blob/31a0f0bf3fd4c8bd58ead01f5d182ea31ce17296/action.yml)                 |
| [guard-installed-skill-edits-action](https://github.com/devantler-tech/guard-installed-skill-edits-action) | Refuse edits that bypass a skill's upstream source     | [actions/guard-installed-skill-edits](https://github.com/devantler-tech/guard-installed-skill-edits-action/blob/166e2c3061fccd1f3147b6fc0949156e1c82809e/action.yml) |

Use the public repository and a full release commit pin in workflows. The submodules retain the
usual catalogue locations for source navigation. The update repository also owns the reusable
update workflow and the installer repositories maintain their own reviewed CLI digests.

## Reusable workflows

Use these only for repeated job-level behavior. As in the Actions index, the reference documents
the interface and usage, while the source link opens the executable declaration. A listed
interface is not a reason to centralize a single-product pipeline.

<details>
<summary>Browse available interfaces</summary>

| Reference                                                                  | Purpose                                                                 | Source                                                                                 |
|----------------------------------------------------------------------------|-------------------------------------------------------------------------|----------------------------------------------------------------------------------------|
| [Check installed skills](#workflow-check-installed-skills)                 | Protect imported skills during pull request and merge queue checks      | [check-installed-skills.yaml](.github/workflows/check-installed-skills.yaml)           |
| [Create release](#workflow-create-release)                                 | Calculate a version and publish a GitHub release                        | [create-release.yaml](.github/workflows/create-release.yaml)                           |
| [Scan TODO comments](#workflow-scan-todos)                                 | Turn actionable TODOs into tracked work                                 | [scan-for-todo-comments.yaml](.github/workflows/scan-for-todo-comments.yaml)           |
| [Template sync](#workflow-template-sync)                                   | Open updates from an upstream template                                  | [template-sync.yaml](.github/workflows/template-sync.yaml)                             |
| [Triage stale issues](#workflow-triage-stale-issues)                       | Apply the shared 90-day reminder and 30-day closure policy              | [triage-stale-issues.yaml](.github/workflows/triage-stale-issues.yaml)                 |
| [Validate Go project](#workflow-validate-go)                               | Validate Go modules; also an organization PR gate                       | [validate-go-project.yaml](.github/workflows/validate-go-project.yaml)                 |
| [Validate with MegaLinter](#workflow-validate-megalinter)                  | Require a complete scan with zero findings                              | [validate-megalinter.yaml](.github/workflows/validate-megalinter.yaml)                 |
| [Validate retired repository links](#workflow-validate-retired-repo-links) | Check consumer documentation and exercise the validator's refusal cases | [validate-retired-repo-links.yaml](.github/workflows/validate-retired-repo-links.yaml) |

</details>

## Repository-owned manual workflows

These operate this catalogue itself; they are not reusable consumer interfaces.

| Reference                                              | Description                                                                              | Source                                                                           |
|--------------------------------------------------------|------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------|
| [Inspect release recovery](#workflow-inspect-recovery) | Diagnose a stranded stable release without publication authority                         | [inspect-release-recovery.yaml](.github/workflows/inspect-release-recovery.yaml) |
| [Publish release recovery](#workflow-publish-recovery) | Recover this catalogue's stranded stable release; default-off and confirmation-gated     | [publish-release-recovery.yaml](.github/workflows/publish-release-recovery.yaml) |
| [Stale issue pilot](#workflow-triage-stale-issues)     | Daily triage and manual read-only preview using this repository's reviewed shared policy | [stale-issues.yaml](.github/workflows/stale-issues.yaml)                         |

## Organization-required workflow sources

These are selected by declarative rulesets, not installed by copying a reusable-workflow example.
Dependency review, auto-merge policy, workflow scanning and Go validation serve multiple products.
Reviewed repository admission also serves multiple products while each product owns its validator.
World's product-specific evaluator lives in its own repository. Its former singleton source
was retired after native positive and tampering controls passed under the shared runner.

| Reference                                                              | Current responsibility                                                       | Source                                                                                             |
|------------------------------------------------------------------------|------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------|
| [Dependency review](#workflow-dependency-review)                       | Shared dependency-security PR gate                                           | [dependency-review.yaml](.github/workflows/dependency-review.yaml)                                 |
| [Enable auto-merge](#workflow-enable-auto-merge)                       | Shared trusted-author PR merge policy                                        | [enable-auto-merge.yaml](.github/workflows/enable-auto-merge.yaml)                                 |
| [Scan workflow vulnerabilities](#workflow-scan-workflows)              | Shared workflow-security PR gate                                             | [scan-for-workflow-vulnerabilities.yaml](.github/workflows/scan-for-workflow-vulnerabilities.yaml) |
| [Check GitHub token broker policies](#workflow-github-broker-policies) | Shared token-broker grant PR gate                                            | [check-github-broker-policies.yaml](.github/workflows/check-github-broker-policies.yaml)           |
| [Validate Go project](#workflow-validate-go)                           | Shared Go validation, also reused by repository-owned jobs                   | [validate-go-project.yaml](.github/workflows/validate-go-project.yaml)                             |
| [Repository PR admission](#workflow-repository-admission)              | Shared read-only runner for each enrolled product's reviewed-base validation | [repository-pr-admission.yaml](.github/workflows/repository-pr-admission.yaml)                     |

An ownership migration must prove the replacement's live enforcement before retiring an older
gate; a passing local caller alone is insufficient.

## Repository-owned PR checks

These workflows belong only to this repository and are not reusable exports or organization-wide
required workflow associations. Protected reviewed-base validation is enforced by shared admission.

| Reference                                | Current responsibility                                          | Source                                                     |
|------------------------------------------|-----------------------------------------------------------------|------------------------------------------------------------|
| [Deploy guards](#workflow-deploy-guards) | Repository-local feedback for release and deletion declarations | [deploy-guards.yaml](.github/workflows/deploy-guards.yaml) |

## Internal job components and fixtures

These support the catalogue itself. They are not new consumer entrypoints; repeated fixture calls
do not establish a product need for a shared workflow.

| Reference                                                      | Description                                                                                                        | Source                                                                                                       |
|----------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| [Applied-fix signing](#workflow-applied-fixes)                 | Isolated, shared signer for eligible fixer artifacts                                                               | [apply-signed-fixes.yaml](.github/workflows/apply-signed-fixes.yaml)                                         |
| [Auto-merge dry-run CI](#workflow-enable-auto-merge-dry-run)   | Generated broker-free projection for the auto-merge self-tests                                                     | [enable-auto-merge-dry-run.yaml](.github/workflows/enable-auto-merge-dry-run.yaml)                           |
| [Release offline CI](#workflow-create-release-offline)         | Generated broker-free projection for the release self-tests                                                        | [create-release-offline.yaml](.github/workflows/create-release-offline.yaml)                                 |
| [Applied-fix signing CI](#workflow-applied-fixes-ci)           | Generated broker-free projection for the signer self-tests                                                         | [apply-signed-fixes-ci.yaml](.github/workflows/apply-signed-fixes-ci.yaml)                                   |
| [TODO read-only smoke](#workflow-todos-readonly)               | Generated projection for credential-free scanner tests                                                             | [scan-for-todo-comments-readonly.yaml](.github/workflows/scan-for-todo-comments-readonly.yaml)               |
| [TODO default fixture](#workflow-todos-fixture)                | Offline dependencies for testing the production defaults                                                           | [scan-for-todo-comments-default-fixture.yaml](.github/workflows/scan-for-todo-comments-default-fixture.yaml) |
| [Release-recovery offline fixture](#workflow-recovery-fixture) | Generated complete offline build/refusal job, with no publisher or secret interface                                | [release-recovery-offline-fixture.yaml](.github/workflows/release-recovery-offline-fixture.yaml)             |
| [Go read-only projection](#workflow-go-readonly)               | Generated Go validation with Code Quality uploads but no repository-mutation credentials; not a consumer interface | [validate-go-project-readonly.yaml](.github/workflows/validate-go-project-readonly.yaml)                     |
| [Go validation CI](#workflow-go-ci)                            | Generated broker-free projection for the Go validation interface self-test                                         | [validate-go-project-ci.yaml](.github/workflows/validate-go-project-ci.yaml)                                 |

Some required sources also expose `workflow_call` for their native regression fixtures. Those
fixture calls do not make them public reusable products. Every declared input and secret remains
documented in the reference below, including internal interfaces.

## Workflow reference

Every peer entry has one independently collapsible reference. Internal components retain their
interfaces here so the same input/secret parity check covers them.

<a name="workflow-repository-admission"></a>

### Organization-required: Repository PR admission

<details>
<summary>Purpose, interface and usage</summary>

[`repository-pr-admission.yaml`](.github/workflows/repository-pr-admission.yaml) is selected by
declarative organization rules for monorepo, this catalogue and World at Ruin. Its shared resolver and read-only
runner execute each product's own admission action from the immutable reviewed base, never the
candidate implementation. Each repository separately requires the executed result from GitHub
Actions; the source-only skipped job cannot satisfy that binding.

The former singleton sources are retired. Product validation and time budgets stay with each
product; [catalogue ownership](.github/agent-guides/catalogue.md#repository-workflows) describes
the shared boundary and the proof required before changing enforcement.

This is not a `workflow_call` export and has no caller inputs or secrets. Product-specific rules
and time budgets stay in the owning repository. New enrollments require actual positive and
tampering-refusal proof before any older protection is retired.

</details>

<a name="workflow-deploy-guards"></a>

### Repository-owned: Deploy guards

<details>
<summary>Purpose, interface and usage</summary>

[`deploy-guards.yaml`](.github/workflows/deploy-guards.yaml) is this repository's ordinary PR
wrapper around its product-owned release and deletion validators. It supplies local feedback,
but does not establish independent trust by itself: protected enforcement comes from the shared
admission runner executing the reviewed-base implementation against candidate data. Its former
singleton organization association is disabled without a workflow reference.

This is not a reusable export and has no `workflow_call` inputs or secrets. There is no
`merge_group` entrypoint: that event lacks the PR title, commits and body needed by the guards,
so unsupported merge-group metadata cannot become an empty successful validation.

</details>

<a name="workflow-applied-fixes"></a>

### Internal: applied-fix signing

<details>
<summary>Purpose, interface and usage</summary>

[`apply-signed-fixes.yaml`](.github/workflows/apply-signed-fixes.yaml) commits a patch back to a
pull request branch as a signed commit. It is an internal building block, not a caller-facing
workflow: it expects a patch artifact uploaded earlier in the same run, so it does nothing useful on
its own.

Commits made with the git CLI on a runner are unsigned. A commit created through GitHub's commit API
with an App token is signed by GitHub, so this workflow creates it that way and then reads the new
commit's own verification object to prove it — an unsigned automation commit is what stops commit
signature verification from being required on anything but the default branch.

The caller runs the fixer and exports its result as a patch; this workflow mints the write credential
on a fresh runner and commits it. A fixer configured from the pull request under review can execute
arbitrary commands, so it never runs in a job holding a write-scoped token. Callers gate on whether
auto-fixing is enabled; everything visible from the pull request itself — event type, forks, and
dependency-bot branches — is gated here, so a caller cannot omit it.

The branch-tip signature check runs on every call before the App token is minted.
The `fixes-created` input defaults to `true` and controls whether the signer applies a patch.
Committing raises `synchronize`, which can start a replacement run before the committing run
verifies its own commit. For every eligible pull request, `validate-go-project` verifies the
triggering head for all three fixers in a single read-only job, including when path filters skip
all fixers. The Go workflow calls the signer only for successful fixers that produced an eligible
patch.

Both MegaLinter workflows keep the signer's token limited to file contents. Opt in with
`manual-workflow-fixes: true` to recover workflow-file edits manually. The option defaults to `false`,
preserving existing routing for callers that omit it. When enabled, a formatter change under the
repository's `.github/workflows/` directory produces a warning instead of an automatic commit.
Runs eligible to upload fixes retain the **complete** patch as `megalinter-fixes-<check-run-id>`,
including when linting also reports an unfixable error. Cancelled runs do not force recovery.
Related edits and renames stay together; ordinary patches without workflow edits still receive
automatic signed commits.
Download and extract the artifact from the run, then apply its `.patch` file from the repository root
with `git apply <file>.patch`, review, and push. Successful lint runs still check the branch-tip
signature. Actual lint errors still fail the job and prevent signer writes;
`validate-go-project`'s read-only mode still fails on uncommitted fixes.
Consumer rollout and flag removal are tracked in [#275](https://github.com/devantler-tech/.github/issues/275).

#### Inputs

| Key              | Type            | Default                         | Required | Description                                                                            |
|------------------|-----------------|---------------------------------|----------|----------------------------------------------------------------------------------------|
| `artifact-name`  | Input (string)  | `megalinter-fixes`              | No       | Uploaded artifact containing one `<artifact-name>.patch` file                          |
| `commit-message` | Input (string)  | `chore: Apply megalinter fixes` | No       | Commit message for the applied patch                                                   |
| `pr-owner`       | Input (string)  | `""`                            | No       | Pull request author login used to suppress commits to dependency-bot branches          |
| `fixes-created`  | Input (boolean) | `true`                          | No       | Whether a patch exists; false skips signing and retains the branch-tip signature check |

The signing token comes from the GitHub token broker
([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md))
through [`.github/chainguard/apply-signed-fixes.sts.yaml`](.github/chainguard/apply-signed-fixes.sts.yaml):
a same-repository `pull_request` run of this workflow, on `main` or at a pinned commit, gets
`contents: write` scoped to its own repository, from either botantler App. There is still no unsigned fallback.
The `apply-fixes` job asks for `id-token: write`, so every caller must grant it, even one that never
runs the signing step. Catalogue CI calls the generated
[broker-free projection](#workflow-applied-fixes-ci).

</details>

<a name="workflow-applied-fixes-ci"></a>

### 📤 Apply Signed Fixes (Broker-free CI)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/apply-signed-fixes-ci.yaml](.github/workflows/apply-signed-fixes-ci.yaml) is the
internal catalogue CI entrypoint for the signed-fix self-tests. Generate it with
`bash .github/scripts/generate-apply-signed-fixes-ci.sh`. It is the complete production workflow
with its display name changed and the `apply-fixes` job's `id-token` grant removed. Pull-request CI
may not grant an OIDC token (`test-ci-idtoken-boundary.sh`), so the two CI self-tests call it, as
does the [Go validation CI projection](#workflow-go-ci). They never reach the signing step.
`test-apply-signed-fixes-ci-projection.sh` compares it with
production independently. Consumers use `apply-signed-fixes.yaml`.

#### Inputs

| Key              | Type            | Default                         | Required | Description                                                       |
|------------------|-----------------|---------------------------------|----------|-------------------------------------------------------------------|
| `artifact-name`  | Input (string)  | `megalinter-fixes`              | No       | Preserved production input                                        |
| `commit-message` | Input (string)  | `chore: Apply megalinter fixes` | No       | Preserved production input; CI callers pass a sentinel            |
| `pr-owner`       | Input (string)  | `""`                            | No       | Preserved production input; one CI caller passes a dependency bot |
| `fixes-created`  | Input (boolean) | `true`                          | No       | Preserved production input; one CI caller sets it false           |

</details>

<a name="workflow-check-installed-skills"></a>

### Check installed skills

Call [check-installed-skills.yaml](.github/workflows/check-installed-skills.yaml) from the consumer's
`pull_request` and `merge_group` checks. It inspects `.agents/skills` and names the source repository
when a pull request edits an imported skill. Local skills, new installations and complete removals work
through the same check.

In a squash merge group, the workflow reads the pull request that GitHub names in the queue branch. It
allows updates from the registered updater branch in the same repository. It fails when the skills
changed and it cannot identify that pull request. Verify the shared check on real updater pull requests in KSail and
Platform before switching either repository's required check.

<a name="workflow-create-release"></a>

### 🎉 Create Release

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/create-release.yaml](.github/workflows/create-release.yaml) is a workflow used to create releases using semantic-release.

The release is published with a GitHub App token from the GitHub token broker ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)), from either botantler App, since the release-tag ruleset lets both create tags. No App key is passed or read: the calling job grants `id-token: write`, and the job proves its identity with an OIDC token. Two trust policies hold the grants, both scoped to the calling repository and admitting only a devantler-tech repository's `main` running this workflow on `main` or at a commit it pins. The organization-required broker policy check proves every such pin is a commit on this repository's `main`. By default the token is [`create-release-with-hooks`](.github/chainguard/create-release-with-hooks.sts.yaml): `contents: write` for tags and releases, plus `issues: write` and `pull-requests: write` for semantic-release's success and fail hooks. Set `disable-issue-side-effects: true` to suppress those hooks and get [`create-release`](.github/chainguard/create-release.sts.yaml) instead, with `contents: write` only.

Npm alignment runs unconditionally. Release runs read requirements from the consumer's `packageManager` field and npm entries under `devEngines.packageManager` after checkout. An exact stable `packageManager` version is installed exactly; integrity-suffixed descriptors fail explicitly because this workflow cannot verify their digest. Otherwise, blocking `devEngines` entries must describe complete npm majors (`11`, `11.x`, `^11.0.0`, or `>=11.0.0 <12.0.0`). Arrays are alternatives: npm entries without a version satisfy the contract, and when no entry matches the final alternative's `onFail` controls the result. Without an exact npm `packageManager` requirement, `warn` and `ignore` keep the current npm; `error` and `download` align to a supported complete-major alternative or fail. Compatible declarations resolve to the exact `packageManager` version, consumers with neither an exact npm `packageManager` requirement nor a blocking npm `devEngines` version keep the bundled npm, and explicit nulls, unknown properties, malformed, contradictory, prerelease, or otherwise unenforceable contracts fail explicitly.

Before updating an existing caller, remove the retired `align-npm-with-consumer-contract` and `protected-release` inputs. Previously published revisions retain their original interfaces. The release API now lives in this catalogue after [the old catalogue retirement](https://github.com/devantler-tech/.github/issues/392).

Release runs for one repository and ref run one at a time, in the order they were queued, and waiting runs are kept (up to GitHub's limit of 100) rather than cancelled. Two merges that land close together therefore produce two sequential release runs instead of racing for the same version. Callers need no `concurrency` block of their own.

This warning is a supported opt-in preference for consumers that maintain explicit `type!:` breaking-change handling. Set `warn-missing-breaking-bang: true` to catch accidental removal. Before releasing, the workflow warns when an explicitly listed `@semantic-release/commit-analyzer` has no nonempty `parserOpts.breakingHeaderPattern`. The check reads JSON from `.releaserc`, `.releaserc.json`, or the `release` key in `package.json`; it never changes files or blocks a release. The default is off, so consumers that have not adopted this convention get no warning noise.

This is a narrow configuration check, not proof that a commit will produce a major release. Default plugins, shared configurations, custom parser configs, presets (including `conventionalcommits`, which may provide their own handling), non-JSON files, and multiple competing config files are left to semantic-release. The guard does not execute configuration or infer which file wins. When restoring a lost parser setting, also verify that the consumer's release rules select a major version for breaking changes.

For catalogue self-tests, set `offline-test: true` together with `dry-run: true`. Catalogue CI calls the generated [broker-free projection](#workflow-create-release-offline) rather than this file, because pull-request CI may not grant `id-token: write`. This independent job requests no repository permissions and retrieves its immutable public catalogue source anonymously. It evaluates the pinned release command and catalogue configuration against disposable local repositories, verifying patch, minor, major, and no-release decisions without changing files or refs. It also honors `warn-missing-breaking-bang`: a missing-pattern fixture emits exactly one warning when enabled, while intact, disabled, unsupported-config and tool-error cases continue without warning or release blockage. Both issue-hook settings are exercised; this does not test live notification delivery. Normal releases and consumer dry-run previews continue to use the consumer's own configuration and the broker's release token.

These offline tests also cover existing stable tags with absent or matching default-channel notes,
using both lightweight and annotated tags. No new release is selected at the tagged commit; a
subsequent fix selects the next patch while preserving all files, tags and notes. This supports
leaving channel notes unchanged for stable/default-branch recovery. It does not prove GitHub
publication, prerelease channels or multiple release branches.

#### Usage

```yaml
jobs:
  release:
    uses: devantler-tech/.github/.github/workflows/create-release.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      id-token: write # the release token comes from the GitHub token broker
    with:
      disable-issue-side-effects: true
```

#### Inputs

| Key                          | Type            | Default | Required | Description                                                                           |
|------------------------------|-----------------|---------|----------|---------------------------------------------------------------------------------------|
| `disable-issue-side-effects` | Input (boolean) | `false` | No       | Disable success/fail hooks and omit issue/pull-request token permissions              |
| `warn-missing-breaking-bang` | Input (boolean) | `false` | No       | Warn about missing explicit breaking-header handling in supported JSON configurations |
| `dry-run`                    | Input (boolean) | `false` | No       | Run semantic-release in dry-run mode (no tags or publishes)                           |
| `offline-test`               | Input (boolean) | `false` | No       | Run secret-free catalogue release-decision fixtures; requires dry-run                 |

The release job blocks outbound hosts outside its allow-list.

</details>

<a name="workflow-create-release-offline"></a>

### 🎉 Create Release (Offline CI)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/create-release-offline.yaml](.github/workflows/create-release-offline.yaml) is
the internal catalogue CI entrypoint for the release self-tests. Generate it with
`bash .github/scripts/generate-create-release-offline.sh`. It is the complete production workflow
with its display name changed and the release job's permissions emptied. So it asks for no
`id-token: write` and can never reach the GitHub token broker.

Pull-request CI may not grant an OIDC token (`test-ci-idtoken-boundary.sh`). GitHub also refuses a
call whose caller grants less than a called job asks for, even when that job never runs. So the two
CI release jobs call this projection with `offline-test: true` to run the release-decision
fixtures. `test-create-release-offline-projection.sh` rejects a restored grant, changed jobs,
and any CI call of the production file. A separate CI job checks the release allow-list in block
mode and tests reachability in audit mode. Consumers use `create-release.yaml`.

#### Inputs

| Key                          | Type            | Default | Required | Description                                           |
|------------------------------|-----------------|---------|----------|-------------------------------------------------------|
| `disable-issue-side-effects` | Input (boolean) | `false` | No       | Preserved production input; CI exercises both states  |
| `warn-missing-breaking-bang` | Input (boolean) | `false` | No       | Preserved production input                            |
| `dry-run`                    | Input (boolean) | `false` | No       | CI callers set it with `offline-test`                 |
| `offline-test`               | Input (boolean) | `false` | No       | CI callers set it to run the credential-free fixtures |

</details>

<a name="workflow-dependency-review"></a>

### 🛡️ Dependency Review

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/dependency-review.yaml](.github/workflows/dependency-review.yaml) scans a pull request's dependency changes for known-vulnerable packages and disallowed licenses using [GitHub Dependency Review](https://github.com/actions/dependency-review-action). It is designed to run as an organization **Required Workflow** as well as via `workflow_call`. In a private repository it skips the review and says so, because GitHub offers it there only with Code Security.

It is **non-blocking by default** (`warn-only: true`, `fail-on-severity: critical`) so it can be required org-wide without blocking existing PRs; set `warn-only: false` to enforce. With `comment-summary-in-pr: never` (the default) the job needs only `contents: read`.

#### Usage

```yaml
jobs:
  dependency-review:
    uses: devantler-tech/.github/.github/workflows/dependency-review.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: read
```

#### Inputs

| Name                    | Description                                                                                                                      | Default    |
|-------------------------|----------------------------------------------------------------------------------------------------------------------------------|------------|
| `fail-on-severity`      | Block on vulnerabilities of this severity or higher (`low`, `moderate`, `high`, `critical`); only when `warn-only` is false.     | `critical` |
| `fail-on-scopes`        | Comma-separated scopes to block on (`runtime`, `development`, `unknown`).                                                        | `runtime`  |
| `allow-licenses`        | Comma-separated SPDX allow-list (empty = not enforced). Mutually exclusive with `deny-licenses`.                                 | `""`       |
| `deny-licenses`         | Comma-separated SPDX deny-list (empty = not enforced). Mutually exclusive with `allow-licenses`.                                 | `""`       |
| `comment-summary-in-pr` | Post the summary as a PR comment (`always`, `on-failure`, `never`); anything but `never` requires the `repo-token` secret below. | `never`    |
| `warn-only`             | Report findings as warnings and always succeed (non-blocking); set `false` to enforce.                                           | `true`     |

#### Secrets

| Name         | Description                                                                                                                                | Required                   |
|--------------|--------------------------------------------------------------------------------------------------------------------------------------------|----------------------------|
| `repo-token` | Repository-scoped token with **Contents: read** and **Pull requests: write**. Required for `always` and `on-failure`; ignored for `never`. | Only when posting comments |

#### Posting a summary comment

The reusable workflow always keeps its job's `GITHUB_TOKEN` at `contents: read`.
Granting the calling job `pull-requests: write` alone cannot enable comments:
[reusable workflows can only retain or reduce the caller's token permissions](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations#supported-keywords-for-jobs-that-call-a-reusable-workflow).
Pass an independent token through the named secret instead. Prefer a short-lived
[GitHub App installation token](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/authenticating-as-a-github-app-installation)
limited to the target repository and the two permissions above; a fine-grained token
with those permissions also works. Do not pass the calling job's `GITHUB_TOKEN` as a
substitute for this independent credential.

```yaml
jobs:
  dependency-review:
    uses: devantler-tech/.github/.github/workflows/dependency-review.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: read
    with:
      comment-summary-in-pr: always # or on-failure
    secrets:
      repo-token: ${{ secrets.DEPENDENCY_REVIEW_COMMENT_TOKEN }}
```

A missing token fails with a specific setup message before dependency review starts;
the API enforces the supplied token's actual permissions. Callers without secrets and
organization-required runs retain the comments-off default. Secrets are unavailable
to fork pull requests, so use the default there and enable comments only in trusted
caller contexts where the independent credential is available.

</details>

<a name="workflow-enable-auto-merge"></a>

### 🔀 Enable Auto-Merge

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/enable-auto-merge.yaml](.github/workflows/enable-auto-merge.yaml) approves pull
requests opened by an allowlist of trusted single-author bots, so routine bot PRs do not need a human
click.

Use `dry-run: true` to exercise the workflow without changing a pull request.
This path runs offline decision fixtures with `contents: read`, needs no token,
and has a separate concurrency lane so it cannot cancel live evaluations.
The catalogue tests use it for default, actor-trust and pending-queue calls, through the
generated [broker-free projection](#workflow-enable-auto-merge-dry-run).
Offline mode starts only the fixture runner and skips live eligibility classification.
Omitted or false inputs retain the unprivileged classifier and explicit successful
reporting for ineligible live and required-workflow events.
Caller permissions still declare the production workflow's static write ceiling,
which GitHub validates even when those jobs are skipped; executed dry-run jobs
receive only read access. `dry-run` defaults to `false`.

Every App token comes from the GitHub token broker
([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md))
from either botantler App, scoped to the pull request's repository. Three trust policies admit only this
workflow from devantler-tech/.github `main`, which is where the required-workflow ruleset runs it:
[`enable-auto-merge`](.github/chainguard/enable-auto-merge.sts.yaml) (contents, pull requests and
workflows write),
[`enable-auto-merge-base`](.github/chainguard/enable-auto-merge-base.sts.yaml) (the fallback,
without workflows), and
[`enable-auto-merge-gates`](.github/chainguard/enable-auto-merge-gates.sts.yaml) (read-only gate
lookups). No App key is read, and the `auto-merge` job asks for `id-token: write`.

So the broker path works only through the organization required-workflow ruleset, which runs the
workflow from `main`. A `workflow_call` pinned to a commit SHA gets no token, so it can approve, arm
or revoke nothing. The policies stay main-only on purpose. They admit `pull_request` subjects, and
the broker policy check's pin proof gates only merging. Admitting commit SHAs would therefore let a
pull request call an unmerged revision of this workflow with a live token.

Cursor Automation PRs are eligible by the exact `cursor[bot]` author identity (`app/cursor` in the
GitHub UI). This author check reads the pull request author; a `cursor[bot]` Bugbot comment or review
does not count as trusted review evidence.

Before approval and again before arming, it reads the current author, head, open/draft state and
complete labels. A `blocked` PR loses both classic auto-merge and any merge-queue entry, regardless
of review-gate mode. An unreadable policy or failed revocation authorizes no approval or arming.
A declined approval cannot authorize later arming; a successful no-op is insufficient.

**By default**, eligible ordinary bot PRs are approved and armed at the checked commit. Renovate
PRs can still receive approval, but this workflow never creates their auto-merge requests: Renovate
owns its resolved package rules and native arming. In default mode, legitimate existing native
Renovate requests are retained. Enforced review-gate mode retains its stricter revocation and
maintenance-agent handoff below.

This decision guard runs when an evaluation reaches the mutation steps. Organization-required
workflows do not deliver label-change events to consumers; this update alone does not implement
label-event revocation, serialize independent callers or reconcile every older arming. A head pin
does not bind labels atomically to GitHub's merge operation. Those native
consumer and rollout outcomes remain tracked in [#822](https://github.com/devantler-tech/.github/issues/822).

**With actor-trust enforcement turned on** — the `enforce-actor-trust` input, or the
`ENFORCE_ACTOR_TRUST` repository/organization variable — every privileged pull-request, review,
or comment trigger on an allowlisted bot-authored PR must come from an allowlisted bot or the
explicit `devantler` maintainer actor. Workflow reruns also require the initiating
`github.triggering_actor` to be allowlisted; a trusted original event cannot be replayed by an
untrusted collaborator. A rejected pull-request lifecycle trigger—or, when review gates are also
enforced, an untrusted dismissal/deletion of trusted review evidence—receives no App token and
actively revokes both classic auto-merge and merge-queue state with the caller's `GITHUB_TOKEN`.
These state-removal runs arbitrate within each caller workflow at run creation, so they cancel an
older privileged run before its jobs can mutate the PR without cancelling another caller's run.
This caller-keyed state lease is acquired only when the reusable auto-merge lane actually executes,
so unrelated or conditionally skipped runs of the surrounding caller workflow cannot suppress
arming. Same-second lifecycle events share the lease, while unrelated title, label, or assignment
edits create no replacement run. Before mutation, a live reopen/ready-for-review/force-push timeline
binding rejects later events (including a head that moves away and returns) and treats any equal-time
sequence it cannot uniquely identify as superseded. Arming and revocation share one mutation lane;
a delayed rejected event preserves only auto-merge state whose authorization time is provably newer
than that rejected run attempt. Default-off review/comment no-ops skip the mutation lane entirely, so
they cannot replace a queued revocation.
Every `workflow_call` invocation that enables actor trust should provide a globally caller-unique,
ref-independent `concurrency-key`. Existing opted-in callers that omit it retain compatibility in a
safe repository-wide actor-trust lane; explicit keys isolate independent callers from one another.
The direct and cross-repository required-workflow paths have a built-in stable source identity.
Legacy default-off callers retain their existing authorization behavior.

Every run retains up to 100 pending evaluations, in arrival order, in non-cancelling workflow runs
and in both approval/revocation jobs, so a waiting evaluation is never replaced. Only a run whose
actor-enforced cancellation supersedes old state uses the single queue, because GitHub forbids a
retained queue with cancellation. The temporary `queue-pending-evaluations` opt-in and the
`QUEUE_PENDING_EVALUATIONS` opt-out are retired
([#277](https://github.com/devantler-tech/.github/issues/277)). The input stays declared and is
ignored, so callers that still pass it keep validating. The variable is no longer read.

GitHub processes queued evaluations in the order they begin waiting, which can
differ from event delivery order; evaluations still read current PR state. Actor-enforced lifecycle
and evidence-removal events keep their intentional workflow-level cancellation of stale runs, using
the compatible `single` queue. Additional arrivals beyond GitHub's 100-pending limit are cancelled.

The catalogue's queue test checks that all three queued jobs complete successfully
in the same run attempt. Its observer retries transient HTTP server failures with
bounded backoff and discards failed responses. Missing pages, duplicate jobs,
stale attempts and unsuccessful slots fail the check; use **Re-run all jobs** to
repeat the burst after a failure.

**Which botantler pull requests qualify.** Both botantler Apps open programmed updates and agents'
work, because the GitHub token broker mints from either App for every caller. So for those two
authors the workflow also checks the branch, on live state, before it approves or arms anything. It
accepts template syncs (`chore/template-sync_*`), the news of a website (`chore/website-news`), Cask
bumps in homebrew-tap (`bump-*`) and agent-plugins' release pull request
(`release-please--branches--main`), from the repository itself and never from a fork. Any other
branch, agents' namespaces included, merges through the green-review
gate instead. So do skill updates (`deps/agent-skills-update*`): they change what our agents are told
to do, so each one is read first. A new updater adds its branch to
`.scripts/is-armable-bot-branch.sh`. Other trusted authors are unaffected.

**With review enforcement turned on** — the `enforce-review-gates` input, or the
`ENFORCE_MERGE_GATES` repository/organization variable — it additionally requires, on the PR's
_current_ commit, both a passing review (CodeRabbit approved, or a clean Codex pass when CodeRabbit
has no blocking result) and a fresh CodeRabbit pre-merge result. This gate fails closed: evidence
that is missing, stale, edited, mixed, or unreadable counts as a failure, and the workflow then
actively withdraws any auto-merge or merge-queue state the PR had.

Enforced runs approve but deliberately **never arm the merge themselves**. GitHub offers no way to
tie mutable review evidence to the merge call atomically, so arming is left to whatever drives the
merge afterwards.

> [!IMPORTANT]
> **Use this workflow through the organization required-workflow ruleset, not `workflow_call`.** Its
> trust policies admit only `job_workflow_ref …/enable-auto-merge.yaml@refs/heads/main`. A caller
> that pins `enable-auto-merge.yaml@<full-commit-sha>` is refused every token. `workflow_call` stays
> declared so existing callers keep validating and `dry-run: true` keeps working, since it needs no
> token.

#### Usage

A repository whose `EnableAutoMerge` custom property is `true` needs no caller workflow. The
organization ruleset
[`require-workflows-auto-merge`](deploy/organization-rulesets/require-workflows-auto-merge.yaml)
requires this workflow from devantler-tech/.github `refs/heads/main` on pull requests to its
default branch. Through the ruleset, GitHub starts it only on pull request and merge-group events:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  merge_group:
```

The workflow also declares `pull_request_review` and `issue_comment` triggers, but those fire only
in devantler-tech/.github, where the file lives. A ruleset never starts it on a review or a comment.
So in a consumer repository, review evidence that lands after the last pull request run is
evaluated on the next pull request event, such as a push or `ready_for_review`, or when the check
is re-run. Enforced runs never arm the merge, so a late review cannot arm anything. Whatever arms
the merge must check the current review state itself.

Turn on the opt-ins with the `ENFORCE_ACTOR_TRUST` and `ENFORCE_MERGE_GATES` repository or
organization variables set to `true`. The `enforce-actor-trust` and `enforce-review-gates` inputs
apply only to `workflow_call` runs.

> **Actor-trust note:** A `workflow_call` caller that enables actor trust must grant
> `actions: read`, `contents: write`, `pull-requests: write` and `id-token: write`, and should pass
> a stable, globally caller-unique `concurrency-key`. An omitted key uses a safe repository-wide
> compatibility lane, which can
> cancel independent actor-trust call sites for the same PR but cannot let stale authority proceed;
> explicit keys avoid that availability tradeoff. Workflow-level arbitration orders lifecycle state
> only for the reusable lane that actually executes; skipped or unrelated caller runs do not
> reauthorize or supersede it.
> Both the original and rerun-triggering actors must be trusted for every privileged event. The
> read scope binds stale-revocation decisions to the rejected run attempt's durable start time; the
> write scopes revoke classic auto-merge or merge-queue state. Rejected events never receive an App
> token. Missing lookup or revoke authority fails the required workflow closed.
>
> **Note:** Actor trust uses its `Actions: read` scope only to bind stale revocation to the
> rejected run attempt's start time. Review enforcement reads its evidence with a separate
> read-only broker token,
> [`enable-auto-merge-gates`](.github/chainguard/enable-auto-merge-gates.sts.yaml): Actions,
> Contents and Pull requests read. It asks for no Checks scope, because neither botantler App holds
> that permission. The gate's freshness floor lists the head commit's check suites, and on a private
> repository that needs **Checks: read**. So enforced gates work on public repositories. On a
> private repository the gate lookup fails closed, so the run disarms and never approves. To fix
> that, grant both Apps Checks: read, then add `checks: read` to the `enable-auto-merge-gates`
> policy and its exact-grants test in the same pull request. Granting the Apps alone is not enough,
> because the token carries only what the policy requests. Adding it to the policy first breaks
> every enforced gate, because the broker cannot mint a scope the Apps do not hold. Any other
> missing scope fails closed the same way, rather than approving or arming on unproven evidence.

#### Inputs

| Key                         | Type  | Default | Required | Description                                                             |
|-----------------------------|-------|---------|----------|-------------------------------------------------------------------------|
| `dry-run`                   | Input | `false` | No       | Run read-only offline decision fixtures without changing a pull request |
| `enforce-actor-trust`       | Input | `false` | No       | Opt-in trusted-trigger enforcement with fail-closed revocation          |
| `enforce-review-gates`      | Input | `false` | No       | Opt-in fail-closed gate before approval; agent arms after live pentad   |
| `queue-pending-evaluations` | Input | `false` | No       | Deprecated and ignored: every run retains pending evaluations           |
| `concurrency-key`           | Input | `""`    | No       | Recommended with actor trust; omitted calls share a safe fallback lane  |

</details>

<a name="workflow-enable-auto-merge-dry-run"></a>

### 🔀 Enable Auto-Merge (Dry-Run CI)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/enable-auto-merge-dry-run.yaml](.github/workflows/enable-auto-merge-dry-run.yaml)
is the internal catalogue CI entrypoint for the auto-merge self-tests. Generate it with
`bash .github/scripts/generate-enable-auto-merge-dry-run.sh`. It is the complete production
workflow with three changes: its display name; only its `workflow_call` trigger, so it never runs on
its own; and the `auto-merge` job's `id-token` grant removed. So it can never reach the GitHub
token broker.

Pull-request CI may not grant an OIDC token (`test-ci-idtoken-boundary.sh`). GitHub also refuses a
call whose caller grants less than a called job asks for, even when that job never runs. So the
three CI auto-merge jobs call this projection with `dry-run: true`, and it runs production's
dry-run job unchanged. `test-enable-auto-merge-dry-run-projection.sh` compares it with production
independently. It rejects a restored grant or trigger, changed jobs, and any CI call of the
production file. Consumers and the required-workflow ruleset use `enable-auto-merge.yaml`.

#### Inputs

| Key                         | Type  | Default | Required | Description                                             |
|-----------------------------|-------|---------|----------|---------------------------------------------------------|
| `dry-run`                   | Input | `false` | No       | CI callers set it to run the offline decision fixtures  |
| `enforce-actor-trust`       | Input | `false` | No       | Preserved production input; one CI caller enables it    |
| `enforce-review-gates`      | Input | `false` | No       | Preserved production input                              |
| `queue-pending-evaluations` | Input | `false` | No       | Preserved deprecated input; one CI caller sets it       |
| `concurrency-key`           | Input | `""`    | No       | Preserved production input; each CI caller sets its own |

</details>

<a name="workflow-scan-todos"></a>

### 📝 Scan for TODO Comments

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/scan-for-todo-comments.yaml](.github/workflows/scan-for-todo-comments.yaml) is a workflow used to scan for TODOs in code and create GitHub issues.

#### Usage

```yaml
jobs:
  todos:
    uses: devantler-tech/.github/.github/workflows/scan-for-todo-comments.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: read
      issues: write
      id-token: write # the project token comes from the GitHub token broker
    with:
      ignore: "^third_party/"
```

#### Inputs

| Key       | Type            | Default                         | Required | Description                                                     |
|-----------|-----------------|---------------------------------|----------|-----------------------------------------------------------------|
| `dry-run` | Input (boolean) | `false`                         | No       | Exercise the action wrapper offline without creating issues     |
| `ignore`  | Input (string)  | `""`                            | No       | Regular expression matching repository-relative paths to ignore |
| `project` | Input (string)  | `organization/devantler-tech/5` | No       | Project selection; set empty to omit integration                |

The organization project token comes from the GitHub token broker
([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md))
through [`.github/chainguard/scan-for-todo-comments.sts.yaml`](.github/chainguard/scan-for-todo-comments.sts.yaml):
any devantler-tech repository's `main`, running this workflow on `main` or at a pinned commit, gets
organization projects write only, scoped to itself, from either botantler App. No App key is read. The calling
job must grant `id-token: write`, even with `dry-run: true`: GitHub checks a called workflow's
permission ceiling when it loads the run, including for jobs that do not run.

With `dry-run: true`, an executed job uses only a contents-read token and a
fail-closed Docker fixture to verify exactly one wrapper invocation and input forwarding. This
does not scan source comments; catalogue CI separately exercises the real scanner image.
The [scanner fixtures](.github/tests/todo-scanner/README.md) verify complete requests and results
for healthy runs and API failures under the owned supervisor. Incomplete reads and failed issue or
project operations fail the action and stop later writes. The scanner runs once; image acquisition
and initial unauthenticated language-rule reads can retry before mutation.
The calling job still needs the static `issues: write` ceiling because GitHub validates the
production job even when it is skipped. Production uses the workflow token for issues and the
broker token for the organization project.

Set `project: ""` to omit project integration and skip the GitHub token broker.
Configured projects require the existing project authorization.

Root `vendor/` and `third_party/` are ignored by default when no custom `ignore`
is supplied. Nested and similarly named paths remain eligible. A nonempty custom
expression overrides this filter unchanged. Set `ignore: '^$'` to scan all paths.
The temporary vendor-filter input has been removed after its completed rollout.

</details>

<a name="workflow-todos-readonly"></a>

### 📝 Scan for TODO Comments (Read-Only)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/scan-for-todo-comments-readonly.yaml](.github/workflows/scan-for-todo-comments-readonly.yaml)
is the internal catalogue smoke entrypoint. Two CI calls use `dry-run: true` to
verify one offline wrapper invocation for default and configured ignore inputs.
A third call exercises the actual production steps with optional integration,
an empty project and every source path excluded. All three grant only
`contents: read` and omit secrets; none can write issues or change a project.

#### Inputs

| Key       | Type            | Default                         | Required | Description                                                          |
|-----------|-----------------|---------------------------------|----------|----------------------------------------------------------------------|
| `dry-run` | Input (boolean) | `false`                         | No       | Catalogue callers explicitly enable offline execution                |
| `ignore`  | Input (string)  | `""`                            | No       | Repository-relative path expression forwarded to the wrapper         |
| `project` | Input (string)  | `organization/devantler-tech/5` | No       | Preserved project selection; the no-project evaluation sets it empty |

Generate it with `bash .github/scripts/generate-todo-readonly.sh`. The complete production
workflow is preserved, with only its display name changed and its issue and `id-token`
permissions removed. Without `id-token`, its callers need no OIDC grant, and it can never reach the
token broker.
Required CI checks compare it independently with production and reject restored caller/callee
write permissions, secrets, input drift or weakened execution. Production consumers continue
using `scan-for-todo-comments.yaml` with their existing authorization. Live project behavior
and optional project-authentication rollout remain tracked separately in #340.

</details>

<a name="workflow-todos-fixture"></a>

### 📝 Scan for TODO Comments (Default Fixture)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/scan-for-todo-comments-default-fixture.yaml](.github/workflows/scan-for-todo-comments-default-fixture.yaml)
is a generated catalogue CI fixture. It retains the production branch and input
defaults while replacing external token generation, checkout and Docker execution
with offline dependencies. GitHub evaluates the original composite conditions.
Required positive and broken-token callers verify default routing, the default
project and exact token forwarding without creating issues or changing projects.
This is wrapper coverage, not live token generation or project-adoption proof.

#### Inputs

| Key                      | Type  | Default                         | Required | Description                                                             |
|--------------------------|-------|---------------------------------|----------|-------------------------------------------------------------------------|
| `dry-run`                | Input | `false`                         | No       | Retained production default; the fixture executes the production branch |
| `ignore`                 | Input | `""`                            | No       | Forwarded scanner exclusion pattern                                     |
| `project`                | Input | `organization/devantler-tech/5` | No       | Retained project default, checked by the offline dependency             |
| `fixture-skip-app-token` | Input | `false`                         | No       | Fixture-only deliberate fault proving missing token output is rejected  |

</details>

<a name="workflow-scan-workflows"></a>

### 🔍 Scan for Workflow Vulnerabilities

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/scan-for-workflow-vulnerabilities.yaml](.github/workflows/scan-for-workflow-vulnerabilities.yaml) is a workflow used to perform static analysis on GitHub Actions workflows using [Zizmor](https://github.com/zizmorcore/zizmor). In a private repository the findings go to the log and fail the check, because code scanning there needs Code Security.

#### Usage

```yaml
jobs:
  zizmor:
    uses: devantler-tech/.github/.github/workflows/scan-for-workflow-vulnerabilities.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: read
      actions: read
      security-events: write
```

</details>

<a name="workflow-github-broker-policies"></a>

### 🔐 Check GitHub Token Broker Policies

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/check-github-broker-policies.yaml](.github/workflows/check-github-broker-policies.yaml) checks every GitHub token broker trust policy (`.github/chainguard/<identity>.sts.yaml`) in a pull request ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)). A policy must name the GitHub Actions issuer exactly, pin its callers to the devantler-tech organization ID (no other caller, customers included, is ever admitted), name its permissions explicitly, name no App, because botantler-1 and botantler-2 are interchangeable and the broker mints from whichever has more rate limit left (only a workflow listed in the check may pin one App, for a permission just that App can serve; none is listed), and grant privileged permissions (`administration`, `members`, `secrets`, `environments`, `dependabot_secrets`, `codespaces_secrets`, `actions_variables`, `organization_*`) only in this repository's policies, for a listed workflow on `main` or a listed shared workflow's callers, with exactly its reviewed set. The one exception is a platform workload (devantler-tech/platform#6606): its policy accepts the cluster's public token issuer, lives in this repository, and must equal the one listed in the check exactly. It also checks that every direct pinned call of a `devantler-tech/.github` or `devantler-tech/update-agent-skills-action` shared workflow (`…@<commit>`) in the repository's own workflows names a commit on that repository's `main`, so those calls cannot use a pin-admitting policy from an unmerged or impostor commit. It reads only the repository's own `jobs.*.uses`, so a third-party workflow that itself calls such a commit is not covered. The organization ruleset [`require-workflows-github-broker-policies`](deploy/organization-rulesets/require-workflows-github-broker-policies.yaml) requires it on every repository's default branch. It is not a reusable workflow: nothing calls it, and it takes no inputs or secrets.

</details>

<a name="workflow-template-sync"></a>

### 🔄 Template Sync

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/template-sync.yaml](.github/workflows/template-sync.yaml) keeps a repository in sync with an upstream template repository via [AndreasAugustin/actions-template-sync](https://github.com/AndreasAugustin/actions-template-sync), opening a PR with any incoming template changes. List the files this repository _owns_ (and that must never be overwritten by the template) in a `.templatesyncignore` file at the repo root — everything else the template ships is kept in sync.

A run passes without a pull request only when this repository is already up to date, or when the template's changes all fall under the ignore file. If the pull from the template fails (the template cannot be reached or signed in to, the branch does not exist, git refuses the merge, or the merge leaves a conflict), the run fails with an annotation naming the cause instead of passing with nothing synced.

With `use-app-token: true`, the sync protects pins in both `devantler-tech/.github` and the retired `devantler-tech/actions` catalogue. Within each repository, it compares commit ancestry: wherever the template pins a shared workflow or action to an older or diverged commit, the sync keeps this repository's line and says so in a warning. It stops without signing instead when it cannot keep that line safely: the template also changed the rest of the line, a file here pins the same component at more than one commit and the template moved one of those lines to the older pin, or an older or unverified replacement moved to another file. Equal pins and upgrades sync as usual.

Migration from `devantler-tech/actions` to `devantler-tech/.github` is allowed without comparing the two repositories' separate histories. Reusable workflows keep their `.github/workflows/` path; public actions move beneath `actions/` in the new catalogue. Once a consumer uses the new location for a component, a template that moves it back to the retired catalogue is refused before signing, including when files are renamed or calls are consolidated across files. Unchanged use of both catalogues and changes that only remove pins remain allowed. Migrating other calls does not permit downgrading a pin already in the new catalogue, including a pin removed from a different file. These cross-file checks examine the final proposed tree after any safe line restorations. If several calls move between files, each replacement must be at least as new as every removed pin for that component; ambiguous changes stop for manual review.

With `use-app-token: true`, a sync that would change no files does not stay open. This happens when the template is behind this repository on a pin: the sync proposes the older pin, the step above keeps this repository's line, and nothing is left to merge. The workflow then closes that pull request with a note instead of signing an empty commit. It keeps the generated branch, moved back onto the base commit, so the same template commit is not proposed again on the next scheduled run; a new template commit gets a new branch and syncs normally. Do not delete that branch while the template still lags, or the next scheduled run proposes the same commit again. It only ever touches the branch the same run generated, at the commit that run pushed.

#### Usage

```yaml
on:
  schedule:
    - cron: "0 6 * * 1"
  workflow_dispatch:

jobs:
  template-sync:
    uses: devantler-tech/.github/.github/workflows/template-sync.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: write
      pull-requests: write
      id-token: write
    with:
      source-repo-path: devantler-tech/application-template
```

Every caller grants `id-token: write`, with or without `use-app-token`. GitHub checks a called
job's permissions when it loads the run, even when the job never asks for a token, so a caller
that grants less fails at startup. The template must be public: the sync token reaches only the
calling repository.

By default the sync PR is opened with `GITHUB_TOKEN`, so GitHub does not trigger
`on: pull_request` or `on: push` workflows for the resulting branch or PR. This
prevents content copied from a compromised or malicious template from reaching a
caller's CI trust boundary before review.

`GITHUB_TOKEN` can never change files under `.github/workflows`, and one such change stops the whole sync.
Set `leave-out-workflow-files: true` to keep those files as they are. The ones the template changed are
listed in a comment on the pull request and in the run summary. Outside devantler-tech this is the only
token available. It needs one setting that GitHub turns off by default: _Settings → Actions → General →
Allow GitHub Actions to create and approve pull requests_.

Set `use-app-token: true` only when CI must run before
the sync PR is reviewed. This opt-in gets a write-scoped botantler App token from the GitHub token
broker ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)),
scoped to the calling repository, and permits
workflow-file updates. The workflow replaces the action's Git-created commit
with an equivalent GitHub API commit made by the App and verifies its signature
before moving the generated branch. The App-authored update also causes the
template-controlled PR content to trigger caller CI. Callers that opt in must
treat the PR as untrusted: do not expose secrets or write-scoped tokens to jobs
that check out or execute its content, including local actions and scripts.

The broker admits the opt-in only from a devantler-tech repository's `main` branch, running this
workflow on `main` or at a pinned commit. A run on another branch, or from another
organization, gets no token, and the sync fails. An opt-in caller sets the input:

```yaml
jobs:
  template-sync:
    uses: devantler-tech/.github/.github/workflows/template-sync.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: write
      pull-requests: write
      id-token: write
    with:
      source-repo-path: devantler-tech/application-template
      use-app-token: true
```

When the caller has its own `.templatesyncignore`, the sync applies that committed
copy and never the template's, so an entry the template adds after the caller was
created does not apply to it by default. Set `merge-template-ignore-entries: true` to fix that: before the
sync, the workflow appends every template entry the caller's list lacks, under a
marked comment, and the sync PR carries the merged list. The caller's own entries
are kept. To keep a single template entry out, add a `!<entry>` line to the caller's
list. With `use-app-token: true`, the merge and the sync are signed as one commit.

Set `preview: true` on a workflow call to inspect the proposed template
changes. The preview runs the shared pull, ignore handling and conflict checks with a
contents-read token. When `use-app-token: true` is selected, it also applies the publishing
job's pin-preservation rules before reporting the diff. The caller still declares the permissions shown above because
GitHub validates every job in the reusable workflow when it loads the run. Use the
separate `dry-run` input for interface checks.

#### Inputs

| Key                              | Type            | Default                                          | Required | Description                                                                   |
|----------------------------------|-----------------|--------------------------------------------------|----------|-------------------------------------------------------------------------------|
| `source-repo-path`               | Input (string)  | -                                                | Yes      | `owner/repo` of the upstream template to sync from                            |
| `upstream-branch`                | Input (string)  | `main`                                           | No       | Branch of the template repository to sync from                                |
| `pr-title`                       | Input (string)  | `chore: sync changes from the upstream template` | No       | Title of the sync PR (Conventional-Commit by default)                         |
| `pr-commit-msg`                  | Input (string)  | `chore: sync changes from the upstream template` | No       | Commit message for the sync PR                                                |
| `pr-labels`                      | Input (string)  | `dependencies,automation`                        | No       | Comma-separated labels for the sync PR                                        |
| `pr-branch-name-prefix`          | Input (string)  | `chore/template-sync`                            | No       | Prefix for the branch the sync PR is opened from                              |
| `template-sync-ignore-file-path` | Input (string)  | `.templatesyncignore`                            | No       | Path to the file listing consumer-owned (non-synced) files                    |
| `merge-template-ignore-entries`  | Input (boolean) | `false`                                          | No       | Add the template's ignore entries this repository's list lacks before syncing |
| `use-app-token`                  | Input (boolean) | `false`                                          | No       | Opt in to a signed App-authored sync PR that triggers the caller's CI         |
| `leave-out-workflow-files`       | Input (boolean) | `false`                                          | No       | Keep this repository's workflow files and list the changed ones on the PR     |
| `dry-run`                        | Input (boolean) | `false`                                          | No       | Skip the sync and PR creation (validate workflow interface only)              |
| `preview`                        | Input (boolean) | `false`                                          | No       | Run the template pull and show its local diff with a contents-read token      |

> **Note:** The calling workflow runs the sync job with `contents: write` and `pull-requests: write` (declared by the reusable workflow).

</details>

<a name="workflow-validate-go"></a>

### ✅ Validate Go Project

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/validate-go-project.yaml](.github/workflows/validate-go-project.yaml) is a workflow used to lint and test Go projects across multiple operating systems.

#### Features

- **Automated Linting**: Runs `golangci-lint` and `mega-linter` to ensure code quality
- **Auto-fix**: Runs fixers in every validation and, when enabled, commits their fixes through the signed-commit workflow. Runs with signed commits disabled fail with the remaining diff instead of discarding it
- **Supply-chain Scanning**: Runs [`govulncheck`](https://go.dev/blog/govulncheck) using a reviewed scanner version and an allowlist evaluator shipped with the workflow to fail the PR on known vulnerabilities your code actually calls (call-graph reachability, so imported-but-unreachable advisories don't block). A consumer can risk-accept a reachable advisory that has no upstream fix (`Fixed in: N/A`) by committing an optional `.govulncheck-allow.txt` in the selected Go module directory (one `GO-YYYY-NNNN  # justification` per line; `#` comments and blank lines ignored); the gate stays strict for everything else. Without an allowlist file the scan is strict. The scanner uses the Go version from the selected module’s `go.mod`; Go 1.25, 1.26, and 1.27 are covered by the compatibility fixtures. Scanner failures and invalid output always fail the check. The packages the scan reads are fetched before the scan with up to three attempts, so a brief module-proxy outage is retried; if every attempt fails, the check fails and says the packages could not be loaded, not that a vulnerability was found. A scan attempt that runs out of time is retried once, so a slow runner cannot leave an unattended dependency pull request stuck on a cancelled check; a finding or any other failure fails the check immediately and is never retried.
- **Code Coverage**: Generates a Cobertura report and uploads it to **GitHub Code Quality** (native PR coverage).
- **Dependency reuse**: The read-only `golangci-lint` job can reuse a module archive for the same operating system, architecture and module on both main and pull requests. Every module restore checks the actual matched key before a tool or writer can use it; a foreign or malformed match is discarded. The default-branch Test job remains the only module-cache writer and starts from an exact dependency key, preventing saved archives from accumulating retired modules. Go still checks requested module versions and checksums.

The organisation-required pull request workflow on KSail pilots the formatter compile check without caller inputs. Reusable callers still opt in with `validate-applied-go-fixes`. The [rollout issue](https://github.com/devantler-tech/.github/issues/1516) tracks the pilot and removal of the temporary flag.

#### Usage

This example disables fixer commits. No App secret is needed either way: the signed-fix jobs get
their token from the GitHub token broker. The public workflow still declares the linter's issue/PR
feedback permissions, the coverage uploader's Code Quality permission and the signed-fix jobs'
`id-token: write`; disabling fixer commits does not make the whole workflow credential-free.

```yaml
jobs:
  go-test:
    uses: devantler-tech/.github/.github/workflows/validate-go-project.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      contents: read
      issues: write # required by the public workflow's linter job
      pull-requests: write # required by the public workflow's linter job
      code-quality: write # required for GitHub Code Quality coverage upload
      id-token: write # required by the signed-fix jobs, even with apply-signed-fixes: false
    with:
      pr-owner: ${{ github.event.pull_request.user.login }} # optional
      apply-signed-fixes: false
      validate-applied-go-fixes: true # opt in to compiling formatter changes
```

> **Note:** The calling workflow must grant `code-quality: write` so coverage can be uploaded to GitHub Code Quality. Coverage requires the repo's **Code Quality** to be enabled (_Settings → Code quality_).
>
> **Note:** The calling job must also grant `id-token: write`. The signed-fix jobs call the [signer](#workflow-applied-fixes), which gets its token from the GitHub token broker ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)). GitHub checks a called job's permissions when the run starts, so a caller that omits the grant fails even with `apply-signed-fixes: false`. The workflow declares no secrets, so a caller that passes an App key fails to start. Catalogue CI calls the generated [broker-free projection](#workflow-go-ci).

#### Inputs

| Key                         | Type            | Default | Required | Description                                                                                                                                                                                                                                                                                                                                                                                                                                               |
|-----------------------------|-----------------|---------|----------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `pr-owner`                  | Input (string)  | -       | No       | Pull request author login. Signed fixes exclude exactly dependabot[bot], dependabot, renovate[bot], renovatebot and renovate                                                                                                                                                                                                                                                                                                                              |
| `apply-signed-fixes`        | Input (boolean) | `true`  | No       | Commit each fixer lane's auto-fixes back to the pull request branch as a signed commit (on by default; the org-required direct run is opted in by its workflow ref). Pass false to keep a caller read-only. Forks, Dependabot/Renovate branches and non-PR events are always read-only and fail with their diff if changes remain; other same-repository automation branches (release, bot-authored) do receive fixer commits like any contributor branch |
| `validate-applied-go-fixes` | Input (boolean) | `false` | No       | Compile the Go packages and tests touched by formatting. A compile error stops the patch export.                                                                                                                                                                                                                                                                                                                                                          |
| `working-directory`         | Input (string)  | `""`    | No       | Tracked module directory. Empty called inputs select the root; input-free required runs prefer a tracked root module, otherwise the sole tracked nested module. Unsafe or ambiguous selection fails.                                                                                                                                                                                                                                                      |
| `enable-test-parallelism`   | Input (boolean) | `false` | No       | Opt in to bounded Go test workers in both Test and race/atomic Coverage.                                                                                                                                                                                                                                                                                                                                                                                  |
| `test-parallelism`          | Input (number)  | `8`     | No       | Worker count from 1 through 8; used only when the parallelism opt-in is true.                                                                                                                                                                                                                                                                                                                                                                             |
| `go-memory-limit`           | Input (string)  | `8GiB`  | No       | Soft Go heap limit for deadcode and vulnerability analysis; lower it for smaller runners. Decimal Go units are accepted up to 8GiB; total runner memory is not capped.                                                                                                                                                                                                                                                                                    |
| `minimum-free-disk-gib`     | Input (number)  | `64`    | No       | Keep the preinstalled toolchains when at least this many GiB (1–1024) are measured free. Low or unknown capacity removes them; 1024 does so below 1 TiB free.                                                                                                                                                                                                                                                                                             |
| `measure-disk-usage`        | Input (boolean) | `false` | No       | Record sampled filesystem headroom around cleanup and during build, test and race coverage; cleanup and Go results stay unchanged.                                                                                                                                                                                                                                                                                                                        |
| `manual-workflow-fixes`     | Input (boolean) | `false` | No       | Opt in to complete workflow-file patches for manual application, including after lint errors; existing upload eligibility still applies                                                                                                                                                                                                                                                                                                                   |
| `test-default-branch`       | Input (boolean) | `true`  | No       | Run the Go test suite on every default-branch run, not just when the diff touched a Go file. On by default: a test can take a non-Go file as its subject, so a diff-only gate leaves the default branch reporting green over a suite it never ran. Set to `false` to accept a default branch that can report green without the suite having run                                                                                                           |

The compile check is available to reusable callers during the trial. The input-free
organization-required workflow will be tested during the [rollout](https://github.com/devantler-tech/.github/issues/1516).

#### Bounded Go test workers

Called workflows pass `enable-test-parallelism: true` and a measured
`test-parallelism` value from 1 through 8. Omitted or false opt-ins preserve Go's
default scheduling, even if the consumer has a declaration.

Input-free organization-required runs opt in by committing a regular
`.go-test-execution.json` beside the selected `go.mod`:

`{"version":1,"parallelism":8}`

This closed schema accepts only these two numeric fields, each exactly once.
Unsupported versions, out-of-range or fractional counts, untracked or modified
files, symlinks and extra keys fail before test execution. A declaration change
selects full Go validation. Without a declaration, scheduling stays unchanged.
Only Go's `-parallel` flag changes: the complete package scope, test deadlines,
race detection, atomic coverage, fixture cache refusal and cleanup are retained.
Measure the complete instrumented suite before adopting a worker count; local
timings do not establish hosted-runner performance.

#### Disposable PostgreSQL integration tests

Commit a regular, tracked `.go-test-fixture.json` beside the selected `go.mod`:

```json
{"kind":"postgresql17","namespace":"example","database":"example_application_test"}
```

Only these three string fields are accepted. Namespace and database identifiers
are bounded ASCII; the database belongs to the namespace and ends in `_test`.
Duplicate keys, additional fields, symlinks, conflicted inventory and untracked
declarations fail. No endpoint, password, image, command or SQL can be supplied.
The declaration alone turns the fixture on, for called workflows and for
organization-required runs. A module without one starts no database. Remove the
retired `enable-postgresql-fixture` input in the same change that updates an
existing caller; removing it earlier turns the fixture off on the old version.
A declaration change selects full Go validation.

Test and Coverage each provision a fresh, fixed digest-pinned PostgreSQL 17 service
and derive separate owner, migrator and runtime roles. Runtime has no superuser,
database-creation, role-creation, inherited or row-security-bypass privileges;
only schema usage is granted until application migrations grant table access.
Before SQL, the provisioner verifies the bound container's fixed image, environment
and state. A cleanly stopped service is started once, then checked for TCP readiness;
failed or unproven states fail without fixture URLs or a replayed SQL batch.
After successful provisioning, tests receive `EXAMPLE_TEST_DATABASE_URL` and
`EXAMPLE_TEST_MIGRATION_DATABASE_URL` for `127.0.0.1:5432`, using the fixture password
supplied by the workflow. Opted-in test runs disable cached verdicts with
`-count=1`, retaining full scope and race/coverage
settings. This is disposable CI infrastructure, never a production connection.

Default-branch maintenance validation runs on Go-changing pushes to the configured
default branch. The temporary `maintenance-default-branch` input is removed;
callers must omit it when adopting this version. Findings fail read-only validation
without committing fixes to the default branch. Pull-request checks remain enabled.
Tidy also preserves checks on other branches; its
default-branch exclusion uses the repository's configured name rather than
assuming `main` or `master`. Go path filtering and merge-queue exclusions still apply.

The tiny CI fixtures request a 32 GiB budget. The default-branch test fixture uses the 64 GiB
default, and the signed-fixes fixture sets 1024 so that the cleanup itself stays tested. The 32 GiB
budget is deliberately conservative for the small module and is not a production default. Choose a consumer budget only after measuring its build and race
coverage, including cache restoration. Cleanup receipts report capacity before the
decision, its outcome and capacity afterwards. Unreadable capacity triggers
cleanup. The [completed Go disk evaluation](docs/go-disk-evaluation.md) records
the four cold KSail build and race coverage runs and the 64 GiB trial budget.
Measure current consumers through the shared Go workflows before choosing
their budgets.

Pass `measure-disk-usage: true` to collect disk headroom before and after runner
cleanup and while the original Go commands run. Cleanup records use the phases
`cleanup-build`, `cleanup-test` and `cleanup-coverage`; the Go records retain
`build`, `test` and `coverage`. Each measured command logs a `GO_DISK_USAGE` JSON record and adds
it to the job summary, with run, attempt, head and workflow identities. Values
use KiB on the working directory's filesystem. The minimum available and maximum
used values are sampled once per second and can miss shorter peaks; unrelated
filesystem activity can also affect them. Any failed or malformed disk read marks
the entire measurement `unknown` and leaves its capacity fields null. Command
failures still fail validation. Measurement does not change the selected cleanup policy;
these observations alone never authorize skipping it. Measurement rollout and
retirement, representative-consumer evidence and cleanup policy remain in [#527](https://github.com/devantler-tech/.github/issues/527).
Rollout and flag retirement are tracked in [#276](https://github.com/devantler-tech/.github/issues/276).

An input-free organization-required Test can separately opt in through the
selected module's tracked `.go-disk-observation.json`, with exactly
`{"version":1,"test":true}`. Reusable callers do not inherit that declaration.
This default-off observer records labelled component/filesystem/inode counters
and actual source, toolchain and cache-restore provenance while preserving the
ordinary command, cleanup and caching. See [ordinary Go Test storage observation](docs/go-storage-observation.md)
for bounds, redaction, incompleteness and native adoption requirements. Quota
limits and cache archive byte identity remain unestablished; #838 remains open.

</details>

<a name="workflow-go-readonly"></a>

### ✅ Validate Go Project (Read-Only)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/validate-go-project-readonly.yaml](.github/workflows/validate-go-project-readonly.yaml)
runs the same lint, fix-export, build, test and coverage steps as Go validation,
without credentials that can mutate repository content, issues or pull requests.
Fixes fail with their diff; no signer is reachable. PR and status reporters are
disabled. Coverage uploads retain their dedicated `code-quality: write` scope.

Callers grant only `contents: read`, `pull-requests: read` and
`code-quality: write`, and forward no secrets. Catalogue CI uses this entrypoint
for ordinary Go fixtures and the isolated PostgreSQL fixture. The ordinary Go workflow retains reporting and signed fixes.

This workflow is generated from the production workflow by
`bash .github/scripts/generate-go-readonly.sh`. Change the production source or
generator and regenerate it; CI checks the complete projection and credential boundary.

#### Inputs

| Key                         | Type            | Default | Required | Description                                                                                                                                                   |
|-----------------------------|-----------------|---------|----------|---------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `pr-owner`                  | Input (string)  | -       | No       | Pull request author login                                                                                                                                     |
| `working-directory`         | Input (string)  | `""`    | No       | Go module directory; empty selects the repository root                                                                                                        |
| `enable-test-parallelism`   | Input (boolean) | `false` | No       | Opt in to bounded Test and Coverage workers                                                                                                                   |
| `test-parallelism`          | Input (number)  | `8`     | No       | Worker count from 1 through 8 when the parallelism opt-in is true                                                                                             |
| `go-memory-limit`           | Input (string)  | `8GiB`  | No       | Soft Go heap limit for analysis; lower it for smaller runners, up to the 8GiB ceiling                                                                         |
| `minimum-free-disk-gib`     | Input (number)  | `64`    | No       | Keep the preinstalled toolchains when at least this many GiB (1–1024) are measured free. Low or unknown capacity removes them; 1024 does so below 1 TiB free. |
| `measure-disk-usage`        | Input (boolean) | `false` | No       | Record sampled filesystem headroom around cleanup and during build, test and race coverage; cleanup is unchanged                                              |
| `apply-signed-fixes`        | Input (boolean) | `false` | No       | Ignored: signed fixes are always disabled                                                                                                                     |
| `validate-applied-go-fixes` | Input (boolean) | `false` | No       | Compile the Go packages and tests touched by formatting before exporting any patch.                                                                           |
| `manual-workflow-fixes`     | Input (boolean) | `false` | No       | Prepare workflow-file fixes even after lint errors; patch upload is disabled and lint errors still fail                                                       |
| `test-default-branch`       | Input (boolean) | `true`  | No       | Run the suite on default-branch invocations                                                                                                                   |

</details>

<a name="workflow-go-ci"></a>

### ✅ Validate Go Project (Broker-free CI)

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/validate-go-project-ci.yaml](.github/workflows/validate-go-project-ci.yaml) is the
internal catalogue CI entrypoint for the [Go validation](#workflow-validate-go) interface self-test.
Generate it with `bash .github/scripts/generate-validate-go-project-ci.sh`. It is the production
workflow's interface with four changes: its display name, no organization-required `pull_request`
or `merge_group` triggers, the three signed-fix jobs calling this commit's
[broker-free signer](#workflow-applied-fixes-ci) without the `id-token` grant, and every other job
keeping only its harden-runner step, then one refusing step, with empty outputs. Pull-request CI may
not grant an OIDC token
(`test-ci-idtoken-boundary.sh`), so the interface self-test calls it. That call passes an empty
`working-directory`, so no job executes, and the copy holds no steps that could check out code.
`test-validate-go-project-ci-projection.sh` compares it with production independently. Consumers
use `validate-go-project.yaml`.

#### Inputs

| Key                         | Type            | Default | Required | Description                                                               |
|-----------------------------|-----------------|---------|----------|---------------------------------------------------------------------------|
| `pr-owner`                  | Input (string)  | -       | No       | Preserved production input                                                |
| `apply-signed-fixes`        | Input (boolean) | `true`  | No       | Preserved production input; the CI caller passes `false`                  |
| `validate-applied-go-fixes` | Input (boolean) | `false` | No       | Preserved production input for the interface check.                       |
| `working-directory`         | Input (string)  | `""`    | No       | Preserved production input; the CI caller passes `""`, so no job executes |
| `enable-test-parallelism`   | Input (boolean) | `false` | No       | Preserved production input                                                |
| `test-parallelism`          | Input (number)  | `8`     | No       | Preserved production input                                                |
| `go-memory-limit`           | Input (string)  | `8GiB`  | No       | Preserved production input                                                |
| `minimum-free-disk-gib`     | Input (number)  | `64`    | No       | Preserved production input                                                |
| `measure-disk-usage`        | Input (boolean) | `false` | No       | Preserved production input                                                |
| `manual-workflow-fixes`     | Input (boolean) | `false` | No       | Preserved production input                                                |
| `test-default-branch`       | Input (boolean) | `true`  | No       | Preserved production input                                                |

</details>

<a name="workflow-validate-megalinter"></a>

### Validate with MegaLinter

<details>
<summary>Purpose, interface and usage</summary>

[validate-megalinter.yaml](.github/workflows/validate-megalinter.yaml) scans the
caller’s complete checkout with the pinned MegaLinter cupcake or Go flavor.
It requires a report from a scan that examined files and found zero errors
and warnings. Configure the applicable linters in the caller’s root
`.mega-linter.yml`.

Pass `download-in-parallel: true` to download the MegaLinter image and the vulnerability database at
the same time. That saves up to a minute where `grype` is the slowest check. If the database download
fails, `grype` repeats it. The rollout is tracked in #1414.

The schema check tries a lost schema download three times. If the download still
fails, the check fails too, because it could not check every file.

The link check fails only for links that are wrong: a page that is gone, a host name
that does not exist, an invalid certificate, or a missing file or heading. A site that
refuses automated visitors, limits them, has a server error or does not answer is not
checked. The run then shows one warning that lists those links.
The same applies to `validate-go-project`. A repository that sets its own
`SPELL_LYCHEE_CLI_EXECUTABLE` keeps it. To use the shared rule there, that command puts
`/github/runner_temp/tolerate-unavailable-sites` first on its `PATH`.

Lychee gets no answer from some sites. The check then asks them once more itself, without
the repository’s own Lychee settings such as headers or a proxy. A command set in a file
named by `EXTENDS` is not seen, so set it in the repository’s own `.mega-linter.yml`.

```yaml
jobs:
  megalinter:
    permissions:
      contents: read
    uses: devantler-tech/.github/.github/workflows/validate-megalinter.yaml@<full-commit-sha> # vX.Y.Z
```

Include the caller job in the required aggregate check.

A repository with old findings can require the scan before all of them are gone. Name the
linters that still have findings in `linters-with-open-findings`, by their MegaLinter key.
Every other linter must be clean, so a new finding there fails the check. The named linters
still run and still show their findings in the log. New findings in a named linter do not
fail the check, and neither does a crash of that linter. So keep the list short and remove a
name as soon as its findings are gone. The check gives a notice when that is the case.

Use `required-linters` to check that specific tools actually scanned files. Each must
appear exactly once with a successful result, a positive whole number of files and no
findings or fixes. A required tool must pass even if it also appears in
`linters-with-open-findings`. This option checks the report. Enable the tools in your
MegaLinter configuration first.

```yaml
    with:
      linters-with-open-findings: COPYPASTE_JSCPD SPELL_CSPELL
      required-linters: BASH_SHELLCHECK
```

#### Inputs

| Key                          | Type            | Default   | Required | Description                                                                                           |
|------------------------------|-----------------|-----------|----------|-------------------------------------------------------------------------------------------------------|
| `flavor`                     | Input (string)  | `cupcake` | No       | Select `cupcake` or `go`.                                                                             |
| `catalogue-fixture`          | Input (boolean) | `false`   | No       | Select the built-in fixture for catalogue CI. Other repositories must use the default.                |
| `validate-workflow-queues`   | Input (boolean) | `false`   | No       | Validate GitHub Actions concurrency queues before applying the bundled actionlint compatibility rule. |
| `use-current-actionlint`     | Input (boolean) | `false`   | No       | Select the pinned actionlint release that supports current GitHub Actions syntax.                     |
| `use-current-zizmor`         | Input (boolean) | `false`   | No       | Select the pinned zizmor release that supports current GitHub Actions syntax.                         |
| `download-in-parallel`       | Input (boolean) | `false`   | No       | Download the scanner image and its vulnerability database at the same time.                           |
| `linters-with-open-findings` | Input (string)  | _(empty)_ | No       | Linters, separated by spaces, that may still report findings. Every other linter must be clean.       |
| `required-linters`           | Input (string)  | _(empty)_ | No       | Space-separated names of linters that must each report one clean scan of at least one file.           |

</details>

<a name="workflow-validate-retired-repo-links"></a>

### Validate retired repository links

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/validate-retired-repo-links.yaml](.github/workflows/validate-retired-repo-links.yaml)
checks the caller's documentation using its `.github/retired-repo-links.json`.
It verifies that the validator rejects retired links in disposable copies of
`README.md` and `AGENTS.md`. The missing-configuration check uses the same
clean documentation root as the normal scan. Use this job when the caller's
existing checks cover those files and reject links to the retired
`devantler-tech/reusable-workflows` repository.

```yaml
jobs:
  retired-repo-links:
    permissions:
      contents: read
    uses: devantler-tech/.github/.github/workflows/validate-retired-repo-links.yaml@<full-commit-sha> # vX.Y.Z
```

Keep the caller's aggregate check dependent on its existing job ID. The
workflow takes no secrets.

#### Inputs

| Key                 | Type            | Default | Required | Description                                                                            |
|---------------------|-----------------|---------|----------|----------------------------------------------------------------------------------------|
| `catalogue-fixture` | Input (boolean) | `false` | No       | Select the built-in fixture for catalogue CI. Other repositories must use the default. |

</details>

<a name="workflow-inspect-recovery"></a>

### Inspect a stranded GitHub release

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/inspect-release-recovery.yaml](.github/workflows/inspect-release-recovery.yaml)
diagnoses an existing stable version tag whose original release run failed. It is read-only and
disabled by default. A missing-publication diagnosis means release-by-tag reports no matching
published GitHub release. It does not inspect draft records, repair the release, verify channel
notes, or authorize a later publication. Recovery delivery
and protected consumer rollout remain tracked in [#587](https://github.com/devantler-tech/.github/issues/587).

For a credential-free first check, start at this repository's root with Go 1.26.9 or newer, Bash,
Mike Farah yq v4 and jq installed:

```bash
bash .github/tests/test-inspect-release-recovery.sh
```

The test exercises the actual inspector against disposable local HTTP servers, including failed,
changed and conflicting observations. It makes no live GitHub requests and publishes nothing.

To inspect a real incident, run this repository-owned workflow manually from the default branch
after supplying the original identities. It is not a reusable workflow. Explicitly set
`enable-inspection: true`. It reads with the job's built-in token, which has Contents and Actions
read on this repository only. The inspector refuses any repository that is not public, active and
exactly named on its first request, and everything it reads after that is public data, so it needs
no token from the GitHub token broker and no App key. The workflow builds its own immutable
inspector in a step that is not given the token, then prints one JSON diagnosis. Omitted enablement
skips inspection; a skipped job is not an inspected release.

This first version accepts only public active `devantler-tech` repositories, stable `vX.Y.Z` tags,
failed push runs on the default branch and immutable original `create-release.yaml` producers from
this catalogue or historical `devantler-tech/actions` references. The latter repository has been
deleted; recognizing its old identity does not make it executable. It reads configuration as data:
only the supported JSON `.releaserc` with the default branch, commit analyzer, release-notes
generator and GitHub publisher is accepted. Analyzer/notes options are limited to the observed
breaking-header pattern and breaking/revert release rules; GitHub publisher options are unsupported.
Tags must point directly to the source commit or through one annotated tag. Other publishers, executable or alternate release
configuration and conflicting or incomplete evidence fail without a diagnosis. It repeats the
evidence reads before returning; that observation is not a lock against later changes.
An existing publication may record the captured source SHA or the default branch as its target;
the independently checked tag remains authoritative for the source in both cases.

#### Secrets and Inputs

| Key                 | Type            | Default | Required     | Description                                                                                                             |
|---------------------|-----------------|---------|--------------|-------------------------------------------------------------------------------------------------------------------------|
| `enable-inspection` | Input (boolean) | `false` | No           | Explicitly run diagnosis without publication authority                                                                  |
| `repository`        | Input (string)  | —       | Yes          | Public target repository, such as `devantler-tech/platform`                                                             |
| `tag`               | Input (string)  | —       | Yes          | Existing stable tag, such as `v1.2.3`                                                                                   |
| `source-sha`        | Input (string)  | —       | Yes          | Original full source commit SHA                                                                                         |
| `run-id`            | Input (string)  | —       | Yes          | Original failed release run ID                                                                                          |
| `run-attempt`       | Input (string)  | —       | Yes          | Original failed run attempt                                                                                             |
| `producer-ref`      | Input (string)  | —       | Yes          | Original catalogue workflow path at its full commit SHA                                                                 |
| `GITHUB_TOKEN`      | Built-in token  | —       | When enabled | The job's own token, with Contents and Actions read on this repository only; no secret, App key or broker token is used |

The manual job prints the JSON diagnosis. Failed or ambiguous reads fail the job and produce
no successful diagnosis. No tags, release records, channel notes or aliases are written.

</details>

<a name="workflow-publish-recovery"></a>

### Publish a stranded GitHub release

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/publish-release-recovery.yaml](.github/workflows/publish-release-recovery.yaml)
publishes this catalogue's missing GitHub release for one stable tag whose original release run
pushed the tag but failed before publishing. It is a repository-owned manual workflow, disabled by
default, not a reusable consumer interface. It shares this repository's normal release queue.
Production consumers own their manual workflow; internal validation does not justify a reusable
consumer interface.

`confirm-publication` is the operator's permanent explicit consent and defaults to false.
Only a confirmed manual dispatch can enter publication. `offline-test: true` selects only
the credential-free build/refusal, even when confirmation is also true. With both inputs
false, neither job runs. The temporary rollout flag was retired after protected recovery proof
under [#603](https://github.com/devantler-tech/.github/issues/603).

The job builds the inspector and publisher from this catalogue's immutable source before any step
exchanges a token. It then admits the incident with a read-only token for that one repository. If a
matching release is already published, it stops there as a verified no-op and never requests a
writer token. Only for a missing release does it request a token with Contents write and Actions
read for that one repository, and run the publisher once. The publisher proves that token has
Contents write using GitHub's [non-persisting release-notes preview](https://docs.github.com/en/rest/releases/releases#generate-release-notes-content-for-a-release).
The preview uses a separate probe tag at the admitted default branch; it saves no release or tag,
and its content is discarded. Repository role metadata alone does not prove a token's permissions.
The publisher then takes two complete release inventories, re-admits the incident and sends at
most one create-release request with `make_latest` set to `"false"`; it never retries a write.
Its JSON result is printed.
The published body is the deterministic recovery receipt, never the preview or reconstructed notes.
An unknown outcome fails; dispatch again to reconcile through fresh reads.

1. Diagnose the incident with [Inspect release recovery](#inspect-a-stranded-github-release), saving the
   exact stable tag, full original source SHA, failed run ID/attempt and immutable producer ref.
2. Open this repository's **Actions → Publish Release Recovery → Run workflow**, selecting `main`.
   Enter those original incident values, not the current main SHA or a replacement tag.
3. Leave `offline-test` false. Enable `confirm-publication` only when you intend to publish.
   The workflow gets both tokens from the GitHub token broker; never paste a credential into inputs.
4. Verify the run's publication readback. A retry uses the same original values; a matching published
   release is a verified no-op, not a second publication.

Other products must own their manual recovery workflow. Do not call this file as a reusable job.
Any future extraction requires real repeated production use and protected rollout evidence.

#### Secrets and Inputs

| Key                   | Type            | Default | Required     | Description                                                                                                                                                                                                                                                                                                                              |
|-----------------------|-----------------|---------|--------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `confirm-publication` | Input (boolean) | `false` | No           | Explicit operator consent; required on every run                                                                                                                                                                                                                                                                                         |
| `offline-test`        | Input (boolean) | `false` | No           | Build the publisher and check its credential refusal without credentials                                                                                                                                                                                                                                                                 |
| `tag`                 | Input (string)  | —       | Yes          | Existing stable tag, such as `v1.2.3`                                                                                                                                                                                                                                                                                                    |
| `source-sha`          | Input (string)  | —       | Yes          | Original full source commit SHA                                                                                                                                                                                                                                                                                                          |
| `run-id`              | Input (string)  | —       | Yes          | Original failed release run ID                                                                                                                                                                                                                                                                                                           |
| `run-attempt`         | Input (string)  | —       | Yes          | Original failed run attempt                                                                                                                                                                                                                                                                                                              |
| `producer-ref`        | Input (string)  | —       | Yes          | Original catalogue workflow path at its full commit SHA                                                                                                                                                                                                                                                                                  |
| `id-token: write`     | Job permission  | —       | When enabled | Proves the job to the GitHub token broker for its two tokens, both scoped to this repository: [`release-recovery-read`](.github/chainguard/release-recovery-read.sts.yaml) (read) and [`release-recovery-publish`](.github/chainguard/release-recovery-publish.sts.yaml) (contents write, from either botantler App); no App key is read |

Run `bash .github/tests/test-publish-release-recovery.sh` after changing the workflow. It checks the
consent, scope, immutable-source and read-before-write boundaries and the exact grants of both
trust policies with negative controls, verifies
the complete internal offline projection, and runs the shipped steps without credentials. It does
not prove a real publication: protected consumer
rollout, the App's observed writer capability and the completed flag decision are recorded in
[#603](https://github.com/devantler-tech/.github/issues/603).

</details>

<a name="workflow-recovery-fixture"></a>

### Internal release-recovery validation

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/release-recovery-offline-fixture.yaml](.github/workflows/release-recovery-offline-fixture.yaml)
is generated by `.github/scripts/generate-release-recovery-fixture.sh` for this repository's two
native CI controls. It retains the production workflow's complete offline build/refusal job, but
contains no publisher job or secret interface. It is not a supported reusable consumer export.
Regenerate it after changing the source; the independent parity and mutation checks reject drift.

#### Inputs

| Key            | Type            | Default | Required | Description                                                           |
|----------------|-----------------|---------|----------|-----------------------------------------------------------------------|
| `offline-test` | Input (boolean) | `false` | No       | Run the real build and credential-refusal control without credentials |

</details>

<a name="workflow-triage-stale-issues"></a>

### 🗂️ Triage Stale Issues

<details>
<summary>Purpose, interface and usage</summary>

[.github/workflows/triage-stale-issues.yaml](.github/workflows/triage-stale-issues.yaml)
provides repeated repository-local issue triage with the
[shared policy and exemptions](actions/triage-stale-issues/README.md).
The caller supplies its daily schedule and repository-scoped token ceiling.
The workflow serializes live passes while previews run independently, uses no checkout or App key,
and leaves pull requests alone.

The temporary `enabled` input has been removed. When upgrading from a rollout
version, update the immutable source pin and remove that argument together. If an
integration previously used `enabled: false`, disable its caller or choose read-only
preview before upgrading. The permanent `dry-run` option is unchanged.

#### Inputs

| Key       | Type            | Default | Required | Description                                                        |
|-----------|-----------------|---------|----------|--------------------------------------------------------------------|
| `dry-run` | Input (boolean) | `false` | No       | Preview with read-only permissions and no issue or cursor mutation |

There are no secrets to forward. The live job uses `issues: write` and
`actions: write` for upstream progress-cache replacement; preview executes
only its issues/actions read job. It requests no contents or PR write authority.

#### Usage

```yaml
name: Triage stale issues
on:
  schedule:
    - cron: "23 4 * * *"
  workflow_dispatch:
    inputs:
      dry-run:
        type: boolean
        default: true
permissions: {}
concurrency:
  group: stale-issues-caller
  cancel-in-progress: false
jobs:
  triage:
    uses: devantler-tech/.github/.github/workflows/triage-stale-issues.yaml@<full-commit-sha> # vX.Y.Z
    permissions:
      issues: write
      actions: write
    with:
      dry-run: ${{ github.event_name == 'workflow_dispatch' && inputs.dry-run }}
```

Replace the example pin with the reviewed published release commit. Manual runs
default to preview; scheduled runs apply the approved policy after caller activation.
Declare and verify `stale`/`keep-open` labels first, and protect intentionally deferred
tracking before activation. Rollout and interface retirement are tracked in
[#806](https://github.com/devantler-tech/.github/issues/806) and [#808](https://github.com/devantler-tech/.github/issues/808).

</details>

## Live admin-team audit

The manual `Repository admin-team audit` workflow checks every active repository
visible to an all-repository App installation, including repositories outside
`deploy/`. It reads effective team permissions and requires exactly one admin
team with the `admins` slug. Archived repositories are excluded. The Admins team
must be secret, matching its declaration and excluding inherited child-team access
beneath it. API failures,
partial pagination, unknown permissions and inventory changes produce an unknown
result rather than a policy pass. Logs contain aggregate counts only.

Known built-in roles use GitHub's documented `permission` field when effective
Boolean metadata is absent. Typed `permissions.admin` metadata supports custom
roles when returned by the API. Unknown custom rights, malformed metadata and
conflicting built-in rights remain UNKNOWN. Both forms use the same canonical
permission join for policy evaluation and repeated-read stability checks.

The input-free manual workflow runs only from reviewed `main`. Its App token requests repository
Metadata and Administration read permissions; missing grants fail token creation.
A short-lived App JWT separately reads the authenticated installation's identity,
all-repository selection and suspension state, binds it to that token's installation
ID, and rechecks it after the audit. The JWT goes only to a fixed GitHub GET endpoint;
the key and request configuration use private temporary files and are removed.
GitHub's [installation read](https://docs.github.com/en/rest/apps/apps#get-an-installation-for-the-authenticated-app)
provides this proof; its [repository-list response](https://docs.github.com/en/rest/apps/installations#list-repositories-accessible-to-the-app-installation)
provides the independent pagination totals. Installation mode requires this reviewed
main workflow context and its unrestricted token mint.
A skipped run is not evidence of compliance. The routine combined workflow also runs
daily and reports only complete outcomes. Legacy maintenance retirement is complete under #84.

An operator with organization-admin visibility can evaluate the shared checker
with `bash scripts/check-repository-admin-teams.sh --organization-admin`.
That explicit mode binds active admin membership to the organization identity
and checks the complete census against independently returned public and private
repository counts. It never substitutes for a failed App read or proves the App's
selection or grants. Every mode repeats the complete team join and inventory read;
changed repository or team identity, visibility or admin permission reports UNKNOWN.

## Contributing

Start with [Contributing](CONTRIBUTING.md) for a safe first change; see
[catalogue conventions](actions/CONTRIBUTING.md) when changing an action or reusable workflow.
