# `organization-rulesets/` — org rulesets as code

Declarative management of the devantler-tech org's **`OrganizationRuleset`** resources
(org-wide branch/tag protection and policies) as Crossplane managed resources, via
[provider-upjet-github](https://github.com/crossplane-contrib/provider-upjet-github)
(from the `integrations/github` Terraform provider). Repo-scoped `RepositoryRuleset`
resources live in the sibling [`../repository-rulesets/`](../repository-rulesets/).
Reconciled by the platform `github-config` tenant like the rest of `deploy/`.

## How adoption works

- **Observe-first (read-only).** The eight Observe-only org imports are bound with
  `managementPolicies: ["Observe"]` — Crossplane mirrors live GitHub state into
  `status.atProvider` and **never writes, reverts, or deletes**. This is pure GitOps
  *visibility*, with zero behaviour change (the same flow `repositories/` and `teams/`
  used). The [signing rule](#signing-rule-record), the retired branch-name rule, and
  five fully adopted workflow rules use only Observe and Update. The broker policy rule, adopted by its ID after
  Crossplane had created it, also keeps Create and LateInitialize.
  The signing rule keeps its identity and enforces in stages; the workflow rules use the maintained catalogue. `Delete` is
  omitted everywhere, so a CR/Flux prune can never delete a real ruleset.
- **external-name = the numeric ruleset id**, for both Kinds — `OrganizationRuleset`
  (`gh api orgs/devantler-tech/rulesets`) and `RepositoryRuleset`
  (`gh api repos/devantler-tech/<repo>/rulesets`) alike. Terraform's
  `<repo>:<ruleset_id>` is the **import** id, not the stored external-name: the provider
  parses this annotation with `strconv.ParseInt`, so a `<repo>:`-prefixed value never
  observes. (The composite `<team_id>:<repository>` form in `../team-repositories/` is a
  different Kind and genuinely does take two parts — do not generalise it to rulesets.)
- **forProvider is identity-only** on the Observe imports (`name`/`target`/
  `enforcement`). ⚠️ **Do not** promote an import past `Observe` without first
  backfilling its full `rules`/`conditions`/`bypassActors` from the observed
  `status.atProvider` — the provider's round-trip is lossy, so a partial `forProvider`
  under `Update` would wipe live rules.

## What is managed here

**One `OrganizationRuleset` per file**, named after the rule it enforces (an active
verb — e.g. `require-pull-request.yaml`). Repo-scoped rulesets live next door in
[`../repository-rulesets/`](../repository-rulesets/) as `<verb>-on-<repo>.yaml`.

| Files                                                                 | Rulesets                                                                         | Policy                                                                                                                                                                                                                         |
|-----------------------------------------------------------------------|----------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| 7 `OrganizationRuleset` files                                         | the imported org rulesets without a managed policy in this table                 | Observe (read-only import)                                                                                                                                                                                                     |
| `require-signed-commits.yaml`                                         | **Require signed commits** (existing, staged)                                    | Observe + Update — enforce on agent branches in monorepo (#929); never create or delete                                                                                                                                        |
| `restrict-branch-names.yaml`                                          | **Restrict branch names** (retired)                                              | Observe + Update — disabled with one inert rule after GitHub branch-creation evaluations omitted the Enterprise-only name pattern on Team                                                                                      |
| `restrict-commit-metadata.yaml`                                       | **Restrict commit metadata** (retired)                                           | Observe + Update — disabled with one inert rule because default-branch evaluations on Team omit the Enterprise-only message pattern                                                                                            |
| `require-workflows-go.yaml`                                           | **Require workflows to pass before merging for Go** (existing, adopted)          | Observe + Update — preserve the complete observed policy and require the maintained Go workflow; never create or delete                                                                                                        |
| `require-workflows-go-by-property.yaml`                               | **Require workflows to pass before merging for opted-in Go projects** (net-new)  | Managed (Create) — the same Go workflow and policy for repositories that set `AlwaysValidateGoProject`; never delete                                                                                                           |
| 3 `require-workflows-*.yaml` imports                                  | **DependencyReview**, **EnableAutoMerge** and **ScanGitHubActions**              | Observe + Update — preserve the observed policy and maintained source; never create or delete                                                                                                                                  |
| `require-workflows-dotnet.yaml`                                       | language-selected **.NET** (retired)                                             | Observe + Update — disabled with one inert rule (no required workflow; the provider requires a rules block) after a complete effective-policy census found no consumers; retain identity and selectors, never create or delete |
| `protect-release-tags.yaml`                                           | **Protect release tags**                                                         | Managed (Create) — reconcile the declared protection against tag deletion and force moves for every actor                                                                                                                      |
| `restrict-release-tag-creation.yaml`                                  | **Restrict release tag creation** (net-new)                                      | Managed (Create) — only the release Apps and organization admins create `v*` tags, in every repository                                                                                                                         |
| `require-world-at-ruin-trusted-regressions.yaml`                      | **Require workflow - World at Ruin trusted regressions** (retired)               | Managed (Create), non-deleting — disabled with one inert rule and no workflow association after native shared-admission proof                                                                                                  |
| `require-monorepo-ci-aggregate-contract.yaml`                         | **Require workflow - Monorepo CI aggregate contract** (retired)                  | Managed (Create), non-deleting — disabled with one inert rule and no workflow association after native shared-admission proof                                                                                                  |
| `require-repository-pr-admission.yaml`                                | **Require workflow - Repository PR admission**                                   | Managed (Create) — target monorepo, this catalogue and World at Ruin; trusted shared source runs each product-owned base-revision action, with a repository-bound executed result required for each                            |
| `require-workflows-github-broker-policies.yaml`                       | **Require workflow - GitHub token broker policies** (net-new, adopted by its ID) | Managed (Create) — every repository's default branch must pass `check-github-broker-policies.yaml`: each token broker trust policy pins its callers and names no App; organization admin bypass only, no repository opt-out    |
| `require-current-ci.yaml`                                             | **Require CI on the current base**                                               | Managed (Create) — require current-base GitHub Actions CI on active default branches with direct pull request merges                                                                                                           |
| `require-dotgithub-deploy-guards.yaml`                                | **Require workflow - .github deploy guards** (retired)                           | Managed (Create), non-deleting — disabled with one inert rule and no workflow association after native shared-admission proof                                                                                                  |
| `require-metadata-code-scanning-results.yaml`                         | **Require code scanning results - Metadata** (net-new)                           | Managed (Create) — centrally require CodeQL with both finding thresholds at all on `.github` and `monorepo`; no bypass actors                                                                                                  |
| (in `../repository-rulesets/`) `require-merge-queue-on-platform.yaml` | `platform` "Require merge queue"                                                 | Observe + Update (managed import, full ruleset backfilled)                                                                                                                                                                     |

The 15 imported org rulesets: Block force pushes · Require a pull request before
merging · Require conversation resolution before merging · Require code scanning results · Require linear history ·
Require signed commits · Require status checks to pass · Restrict deletions · Restrict
branch names · Restrict commit metadata · Require workflows (DependencyReview) · Require workflows (Go) ·
Require workflows (EnableAutoMerge) · Require workflows (ScanGitHubActions) · Require workflows (.NET).

The **Require code quality results** ruleset uses a rule the provider does not know, so it is declared in
[`organization-rulesets/`](../../organization-rulesets/README.md) and applied by a workflow.

### Current-base CI

The rule requires the existing GitHub Actions `CI - Required Checks` context on a
branch that includes the current default branch. Platform and Agent Plugins validate
merge candidates in their queues. Healthchecks uses its repository-level rule.
The monorepo, business-site and KHoist have both this rule and a queue.
`tests/current-base-ci-ruleset.sh` checks the organization rule's repository scope
against the rendered catalogue, so a repository adoption or protection change updates
the selection in the same pull request.

### Legacy required-workflow source migration

The four imported rules were observed completely
before this source migration. Their original default-branch selectors, repository
selectors, bypasses and creation behavior remain unchanged. Required workflows move
from the legacy catalogue to repository `933213756`, preserving each path and
`refs/heads/main`. The imports permit only Observe and Update.

The complete pre-migration snapshots are integrity-bound in
`tests/fixtures/legacy-workflow-rulesets-observed.jsonl`. They are native policy
evidence, not repository-inherited API projections, which omit organization selectors.

Run `bash tests/legacy-workflow-observation.sh` from the repository root. It renders
the real configuration, compares every policy field with those observations and
allows the reviewed source switch, provider-required encodings and the
language-selected .NET retirement. Its 77
rejection controls cover policy drift, excess authority, duplicate adoption,
incomplete input, additional legacy sources and weakened required CI invocation. Native readback and actual
ordinary consumer executions remain separate delivery gates under #237.

The language-selected .NET policy has no consumer in the effective-policy census
and declares one inert rule with no workflow association. Its retirement is tracked
in [#703](https://github.com/devantler-tech/.github/issues/703). The retired starter
templates' rulesets and Actions policies are tracked in [#1128](https://github.com/devantler-tech/.github/issues/1128).

### Shared admission rollout

The shared runner enrolls monorepo, this configuration catalogue and World at Ruin. All three repositories also require
`Run reviewed product admission` from GitHub Actions. The source-only `Admission not selected`
result does not satisfy that requirement. Product validators and budgets come from their immutable
reviewed bases, never from candidate actions. All three former singleton organization associations
are disabled inert records, without workflow associations or deletion authority. Their identity
and narrow target selectors remain declared; the common workflow and all three repository result
bindings stay active without bypasses.

World's event and engine repairs ([#1550](https://github.com/devantler-tech/world-at-ruin/pull/1550),
[#1552](https://github.com/devantler-tech/world-at-ruin/pull/1552)) passed full CI and review and merged.
[Restoration #757](https://github.com/devantler-tech/.github/pull/757) was signed, published and
independently verified in the live reconciler and native policies before fresh controls:
the [opened event](https://github.com/devantler-tech/world-at-ruin/actions/runs/40199676030) and
[synchronized event](https://github.com/devantler-tech/world-at-ruin/actions/runs/40199849830)
each passed all 187 trusted scenes. The [deliberately tampered candidate](https://github.com/devantler-tech/world-at-ruin/actions/runs/40203805764)
was refused by the reviewed action during contained import, after immutable identity and engine setup
succeeded; its no-op candidate action could not supply a green result. The established gate remained
active throughout that overlap. Its retired record now preserves the original selector, identity and
non-deleting lifecycle without a workflow association. Read back this retirement's signed publication,
live application and native policies, then repeat positive and refusal controls with the old gate
inactive before claiming the cutover complete. Enrollment alone does not prove execution or protection.

Read back released native enforcement before exercising a product's real positive and tampering
controls. Those controls must pass for that product before its old association is retired. Per-product
acceptance and source cutovers are tracked in [#693](https://github.com/devantler-tech/.github/issues/693).
If a reviewed source blocks its own repair, use the maintainer-owned recovery procedure in
[Maintenance](../../AGENTS.md#maintenance), never candidate code or an automatic protection bypass.

### Organization Go workflow policy

`require-workflows-go.yaml` adopts existing rule `10320335` after its complete
Observe-only readback. It retains active enforcement, the system `language: Go`
repository selector, default branches, the existing OrganizationAdmin bypass and
`doNotEnforceOnCreate`. Its required workflow now comes from this maintained
catalogue, repository `933213756`, at the same path and `refs/heads/main`.

The complete policy is backfilled before permitting Update; Create, Delete and
LateInitialize remain excluded. ID-less OrganizationAdmin actors omit `actorId`
as required by the provider schema. `tests/go-workflow-observation.sh` compares
the rendered policy with an integrity-bound pre-migration snapshot. The comparison
allows the catalogue source, the opt-in exclusion, and the provider's required
encodings. It rejects selector, bypass, workflow and authority drift, as well as
duplicate adoption.

Native inherited-rule and qualifying consumer CI readback remain on
[#645](https://github.com/devantler-tech/.github/issues/645). Source adoption alone
does not prove a runtime improvement or sustained cache budget. The managed CodeQL
writer and remaining migration families stay separate under #237/#565.

The language selector alone cannot hold a repository whose Go and Shell byte counts
are close: GitHub moves it in and out of the rule as ordinary changes land
([platform#5852](https://github.com/devantler-tech/platform/issues/5852)).
`require-workflows-go-by-property.yaml` requires the same workflow, with the same
enforcement, bypass and creation behaviour, on the default branch of every repository
whose `AlwaysValidateGoProject` property is `true`. Only Platform opts in. The property
defaults to `false`. [Repository properties](../../custom-properties/README.md)

The language rule selects Go repositories outside this explicit enrollment. The
selectors give opted-in repositories one organization rule for the shared Go
workflow regardless of their detected language. `tests/go-workflow-property-ruleset.sh`
checks the selector split and the workflow required by both rules. Verify effective
protection in GitHub before removing Platform's local call in
[platform#6204](https://github.com/devantler-tech/platform/issues/6204).

### Organization CodeQL observation

`require-code-scanning-results.yaml` imports the existing organization rule
`6455804` with Observe only. Reconciliation exposed its complete repository-property
selector: Type is Application, Library, Marketplace or Infrastructure. Its default-branch
selector, CodeQL thresholds at `all` and existing OrganizationAdmin bypass are observed.
The import remains identity-only and read-only; it does not round-trip the policy.
`tests/code-scanning-ruleset.sh` preserves that boundary in required CI.

`.github` and `monorepo` have Type Metadata and successful default-branch CodeQL
analysis. The new `require-metadata-code-scanning-results.yaml` complements the
existing policy **at organization scope**, targeting just those stable repository IDs and
the default branch. Both finding thresholds are `all`, with no bypass actors and no
Delete permission. Stable repository IDs preserve coverage across renames without
adding a rename restriction. It does not enable a scanner, license or optional AI feature.
The whole Metadata category is not selected: category membership alone does not
prove applicable source and current analysis. New applicable repositories must be included in adoption-drift checks.

Issue #636 retains provider creation, native organization-rule and inherited-scope
readback, plus current-head positive and qualifying-finding refusal verification.
A merged manifest alone does not prove effective protection. The existing organization
Code Quality rule remains separate and is not round-tripped through this provider's
unsupported schema. No repository duplicate is introduced.

### Signing-rule record

`require-signed-commits.yaml` keeps ruleset `5397812` and enforces signed commits in
stages ([#929](https://github.com/devantler-tech/.github/issues/929)). Stage 1 covers only
the `claude/**`, `codex/**` and `kagent/**` branches in `monorepo`. Agents sign every commit
they push there, and nothing squash-merges into those branches. The complete selectors, bypass
list and rule fields are declared before `Update`; `Create`, `Delete` and `LateInitialize`
remain excluded.

The effective pull-request, required-status-check and linear-history controls
remain separate. GitHub-created signed squash commits are outcome evidence, not
native signature enforcement. GitHub's
[signed-commit rules](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits)
restrict squash merging another author's pull request when signatures are required.
Default branches stay out of scope until the bot and contributor merge paths are proven
compatible. The earlier retirement decision and evidence are tracked in
[#132](https://github.com/devantler-tech/.github/issues/132).

## Provider capability and adoption gates

The reviewed [v0.20.0 OrganizationRuleset schema](https://github.com/crossplane-contrib/provider-upjet-github/blob/a211e095e2fe49c477836acec2ad4a28aa60e030/package/crds/enterprise.github.m.upbound.io_organizationrulesets.yaml)
has Git blob `566bb7e5736b64f4e60920e2f52e986c26a53ce4` and SHA-256
`f50cfddb37f198f32ed950172fbf1c7891ca70806b379aa325098e85c5dacfad`.
The same bytes appear at upstream main `0609e5fcca24d0f737c8cd9c6b4a39439f51f3ba`.
Schema support determines what can be declared; it does not prove adoption,
reconciliation or effective protection. Each adoption still needs Observe-first
inventory, a reviewed full resource and live readback.

| Capability                         | Reviewed schema                                                          | Remaining gate                                                                                                                                                                    |
|------------------------------------|--------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Custom-property scoping            | `conditions.repositoryProperty` is present                               | Existing workflow-rule observation and adoption are recorded in [#674](https://github.com/devantler-tech/.github/issues/674); new rules still require their own selector readback |
| Copilot review                     | `rules.copilotCodeReview` is present                                     | Not adopted: the maintainer's standing direction excludes Copilot review requests                                                                                                 |
| Push-file restrictions             | All four restriction types and target `push` are present                 | Not adopted for public repositories; an eligible private/internal policy needs a separate scoped decision                                                                         |
| Required status checks             | `doNotEnforceOnCreate` is a typed Boolean                                | Runtime create/reconcile evidence remains necessary; retain each resource's documented management policy                                                                          |
| Enterprise-owner bypass            | `EnterpriseOwner` is present                                             | Declare the exact approved bypass list during adoption                                                                                                                            |
| Code-quality rule                  | `codeQuality` is absent                                                  | Provider support remains in [#69](https://github.com/devantler-tech/.github/issues/69)                                                                                            |
| Repository name and transfer rules | Target `repository` and `repositoryTransfer` are absent                  | Provider support; an available bypass actor does not supply the missing rule                                                                                                      |
| Secret-scanning alert resolution   | `require_secret_scanning_alert_resolution` and its parameters are absent | [#194](https://github.com/devantler-tech/.github/issues/194): provider support or an approved adapter, plus real merge-blocking controls                                          |

The [release's complete CRD tree](https://github.com/crossplane-contrib/provider-upjet-github/tree/a211e095e2fe49c477836acec2ad4a28aa60e030/package/crds)
also contains organization and repository Actions
permissions with `shaPinningRequired`, and `RepositoryCollaboratorSet`. Schema
availability does not require adopting every resource. The decisions and completed
rollout are recorded in [#121](https://github.com/devantler-tech/.github/issues/121).

### Adoption decisions — 2026-10-28

- **Actions SHA pinning is delivered.** Per-repository `RepositoryPermissions`
  resources remain the authoritative owner. The complete dated organization
  readback covers 26 active repositories: all declare SHA pinning, report Ready
  and Synced, and independently return `sha_pinning_required: true` through
  GitHub's API. This is a dated acceptance snapshot; routine coverage and drift
  audits remain responsible for later changes.
- **Copilot review stays unadopted.** An automatic review ruleset would conflict
  with the maintainer's standing instruction against requesting Copilot reviews.
  This decision does not change unrelated Copilot features.
- **Push rulesets are not a public-repository control.** GitHub restricts their
  applicability to [private/internal repositories and their fork networks](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/about-rulesets#push-rulesets).
  There is no approved private-repository restriction policy to implement here.
  Reconsider only for a concrete eligible scope, with its own reviewed policy and
  native positive/refusal controls. This is not a claim that eligible private
  repositories lack plan support.
- **Keep the existing collaborator owners.** `RepositoryCollaboratorSet` supports
  teams as well as users, but its wrapped Terraform resource is authoritative and
  [conflicts with `github_team_repository`](https://github.com/integrations/terraform-provider-github/blob/v6.13.0/docs/resources/repository_collaborators.md).
  This deployment already manages grants through `TeamRepository`; introducing a
  second authority would create competing reconcilers. No such adoption is
  planned. A future replacement would need a complete, separately reviewed
  ownership migration.
- **Organization settings remain owned by [#85](https://github.com/devantler-tech/.github/issues/85).**
  Follow the [maintainer's upstream-support direction](https://github.com/devantler-tech/.github/issues/85#issuecomment-4919334722),
  retaining the existing read-only observer. The released provider has no general
  organization-settings resource. The upstream path is provider generation for
  Terraform's [supported settings](https://github.com/integrations/terraform-provider-github/blob/v6.13.0/docs/resources/organization_settings.md),
  plus separate Terraform support for the absent `two_factor_requirement_enabled`
  setting. No custom write adapter is introduced; #85's implementation and live
  enforcement remain unfinished. External contributions require their separate
  authorization.

Actor/event workflow execution protection also has no generated resource in that
release tree. Actions permissions and SHA pinning cannot stand in for those distinct
policies. These non-adoption decisions install no additional protection or bypass.

There is no current ruleset census in this schema inspection. Do not derive a
remaining-rule count from the earlier inventory or from an admin-team audit PASS.
Team assignment coverage, ruleset adoption and maintenance retirement are separate
gates; a team audit cannot clear the latter two.

## Push / tag / Actions-policy considerations

- **Push rulesets** — retain the non-adoption decision above. Any future eligible
  private/internal proposal remains issue-driven in [#69](https://github.com/devantler-tech/.github/issues/69);
  schema support alone neither creates a policy nor proves its live coverage.
- **Tag rulesets** — `protect-release-tags.yaml` blocks deletion and force moves across
  the organization. GitHub evaluates organization tag-name patterns on Enterprise plans.
  [GitHub ruleset metadata restrictions](https://docs.github.com/en/enterprise-cloud@latest/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#metadata-restrictions)
- **Release tag creation** — see [below](#release-tag-creation).
- **Required-workflow source pins** — v0.20.0 exposes the source repository, path and a
  branch/tag `ref`, but not GitHub's immutable workflow `sha` selector. The World at Ruin
  rule therefore binds the external trusted source to `devantler-tech/.github` on
  `refs/heads/main`; Actions review and merge gates own source changes until the provider
  exposes `sha`.
- **Actions policies** — the 2026-06-18
  [workflow execution protections](https://github.blog/changelog/2026-06-18-control-who-and-what-triggers-github-actions-workflows/)
  (actor + event allow-lists controlling who/what triggers workflows, delivered as org
  rulesets scoped by **custom properties**) have no generated provider resource.
  Custom-property scoping is supported; the execution-policy resource remains the
  distinct gap. Tracked in [#69](https://github.com/devantler-tech/.github/issues/69);
  revisit when the provider catches up. Until then they are declared in
  [`workflow-execution-policies/`](../../workflow-execution-policies/) and applied by a workflow;
  moving them here is [#226](https://github.com/devantler-tech/.github/issues/226).

## Release tag creation

Under ADR 0017 a product signs its releases from a release tag, so who may create a `v*`
tag is part of the trust boundary ([#924](https://github.com/devantler-tech/.github/issues/924)).
One ruleset restricts creation of tags matching `refs/tags/v*` (and `refs/tags/v*/**/*`,
because `*` stops at `/`), in every repository. A bypass actor bypasses every rule in its
ruleset, so it is separate from `protect-release-tags.yaml`, which keeps no bypass actors.
No release may create its tag with the workflow token: GitHub refuses the built-in GitHub
Actions integration as a bypass actor in an organization ruleset.

| Who may create a `v*` tag                                   | How each one creates it today                                                                                                                                                                                                                                                                                                                         |
|-------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| botantler-1 (App `1025824`) and botantler-2 (App `4126012`) | `create-release.yaml` in every repository (ksail included since ksail-bot was deleted), and agent-plugins' `release-please.yaml`. The two Apps are interchangeable: the GitHub token broker mints from whichever has more rate limit left ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)) |
| Organization admins                                         | A release cut by hand                                                                                                                                                                                                                                                                                                                                 |

Other tag names that existing workflows create are not release tags and are not restricted.

**Cutting a release by hand.** First start the repository's release workflow on `main`
(`gh workflow run <release workflow> --ref main`): it computes the version and tags as the
release identity above, so no admin bypass is used. When that cannot work, an organization
admin pushes the tag with their own credentials, for example
`git tag vX.Y.Z <commit on main> && git push origin vX.Y.Z`. Push the tag rather than
creating the release first: in ksail and bookkeeper the tag-triggered
workflow creates the release itself.

**What this does not stop.** A bypass trusts an identity, not the branch it runs from. A
release App whose key is an ordinary Actions secret can be used by a workflow on any branch,
and a GitHub Actions bypass applies to every job that has `contents: write`. The second
layer is the signing check in [#925](https://github.com/devantler-tech/.github/issues/925),
which refuses a tag whose commit is not on the default branch. A dedicated release App with its
key in `main`-only `release` environments was tried and retired
([#933](https://github.com/devantler-tech/.github/issues/933)): the maintainer trusts the
organization Apps, and App tokens are to come from a hosted token service with its own guards.

`tests/release-tag-creation-ruleset.sh` pins both rulesets and the empty bypass list of
`protect-release-tags.yaml`.

### GitHub token broker policies

[`require-workflows-github-broker-policies.yaml`](require-workflows-github-broker-policies.yaml) makes every pull
request to every default branch pass the [broker policy check](../../.github/workflows/check-github-broker-policies.yaml)
([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md), #1001).
The check reads each `.github/chainguard/*.sts.yaml` and refuses a policy that:

- names any issuer but GitHub Actions (see the exception below), or uses `issuer_pattern` or `app_pattern`;
- does not pin its callers to the devantler-tech organization ID (`repository_owner_id`); no other
  caller is ever admitted, customers included;
- names no permissions (GitHub can read an empty set as every permission the App holds);
- names an App. The two botantler Apps are interchangeable, so the broker mints from whichever has
  more rate limit left. Only a workflow listed in the check may pin one App, for a permission just
  that App can serve; none is listed;
- grants a privileged permission (`administration`, `members` or any `organization_*`) unless it is
  one of this repository's own policies, for a listed workflow on `main`, or a listed shared
  workflow's caller policy (any devantler-tech `main`, scoped to the caller, naming no App), with
  exactly that workflow's reviewed set.

The one exception to these rules is a platform workload (devantler-tech/platform#6606). Its policy
accepts the cluster's public token issuer, `https://oidc.platform.devantler.tech`, lives in this
repository, and must equal the one listed in the check exactly: identity, subject and permissions, with
nothing added.

It also refuses a pull request whose workflows pin a `devantler-tech/.github` or
`devantler-tech/update-agent-skills-action` shared workflow at a commit (`…@<sha>`) that is not on
that repository's `main`. Callers pin shared workflows by commit,
so their policies admit pinned commits, and GitHub would otherwise also resolve an unmerged commit or
one pushed to a fork (an impostor commit). Calls are read through YAML and matched regardless of
case, and a commit it cannot look up fails the check. It reads only each repository's own direct calls (`jobs.*.uses`): a third-party reusable workflow that itself calls a `devantler-tech/.github` workflow at an unmerged commit is outside what it can see.

The rules live in the workflow on this repository's `main` branch, so the pull request under review
cannot change them. The broker's own caller gate refuses outside callers at run time; this check keeps
each grant inside that boundary least-privileged. `tests/github-broker-policies-ruleset.sh` pins the
ruleset, and `.github/tests/test-check-github-broker-policies.sh` exercises every rule.
