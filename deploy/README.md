# `deploy/` — declarative GitHub state

This directory is the source of truth for the devantler-tech org's GitHub
configuration, expressed as [Crossplane](https://crossplane.io) managed
resources (via
[provider-upjet-github](https://github.com/crossplane-contrib/provider-upjet-github)).

On every `v*` tag, [`cd.yaml`](../.github/workflows/cd.yaml) publishes this
directory as a **cosign-signed OCI artifact** to
`ghcr.io/devantler-tech/github-config/manifests`. The
[platform](https://github.com/devantler-tech/platform) cluster onboards it as
the **`github-config` tenant**: it verifies the signature, then Flux + Crossplane
reconcile the live GitHub org to match these manifests — including reverting
out-of-band changes made in the GitHub UI.

- `repositories/` — one `Repository` per managed repo.
- `repositories/ksail.yaml` tracks the Pages settings for KSail's documentation
  site. The managed GitHub App has read-only Pages access, so this declaration
  mirrors GitHub's reported fields
  ([#232](https://github.com/devantler-tech/.github/issues/232)).
- `archived-repositories/` — one `Repository` per archived (or archival-bound)
  repo, outside the shared merge-policy patch; see the archive lifecycle below.
- `teams/` — one `Team` per file. `maintainers` is Observe-adopted; the
  separate `admins` policy actively manages explicit repository-admin grants.
- `team-memberships/` — one `TeamMembership` per file (`add-<user>-to-<team>.yaml`).
- `team-repositories/` — one `TeamRepository` per file (`grant-<team>-on-<repo>.yaml`),
  each granting a team a permission on a repo. The active policy grants
  `maintain` to Maintainers and `admin` to Admins without claiming Delete.
- `labels/` — one `IssueLabels` per managed repo. The canonical org label
  taxonomy has fifteen cross-cutting/lifecycle labels and lives once in
  `labels/kustomization.yaml` (a shared patch appended to every repo). Native
  issue types own classification; duplicate type-labels are retired (#747).
  Each `<repo>.yaml` adds only that repo's automation-specific
  extras, including dependency/ecosystem and lifecycle labels. Authoritative —
  out-of-band label drift is reverted. This is
  the Crossplane replacement for the old EndBug/label-sync workflow.
- `organization-rulesets/` — one `OrganizationRuleset` per file (org-wide branch/tag
  protection). Imported rulesets with identity-only declarations use **Observe-only**. The signing
  rule keeps only Observe/Update and its full fields, and enforces on agent branches in stages.
  Managed rules cover `v*` tag protection, shared reviewed admission and metadata code scanning.
  Earlier product-specific workflow records remain declared but disabled after native replacement
  proof, with their identities, selectors and non-deleting lifecycle preserved.
  Unadopted org rulesets remain outside managed updates;
  schema-supported adoption work is distinct from remaining provider gaps — see
  [`organization-rulesets/README.md`](organization-rulesets/README.md) for the full
  matrix of importable resources and the push/tag/Actions-policy analysis.
- `repository-rulesets/` — one `RepositoryRuleset` per file (`<verb>-on-<repo>.yaml`),
  each a repo-scoped rule adopted Observe-first.
- `environments/` — repository deployment environments and their branch policies.
  FleetDM's `fleet-production` and Platform's `stage` admit only `main`.
- `repository-permissions/` — one `RepositoryPermissions` per active (non-archived) managed repo enforcing
  **Require actions to be pinned to a full-length commit SHA**
  (`sha_pinning_required`). The policy is asserted once via a shared patch in
  `repository-permissions/kustomization.yaml`; scope is **every active managed repo**, and
  `tests/declarative-coverage.sh` fails when one is missing. Local `./` and
  self-repository `$/` references stay allowed; reusable workflows can still be
  referenced by tag.
- `actions-variables/` — one `ActionsVariable` or `OrganizationActionsVariable` per
  Actions variable, holding its value and, at organization level, the repositories
  it is shared with. `.github/actions-secrets.yaml` still names each one with its
  readers (monorepo ADR 0021), and `tests/actions-secrets.sh` fails when the two
  disagree. Delete is left out: the names file's `remove` list deletes a variable.
  Take `Create` out of the resource's policy in a release before that, or the
  resource still deployed creates the variable again; the directory's
  `kustomization.yaml` gives both steps.

## Repository code scanning and Code Quality

The provider's `Repository` resource can manage Code Security and secret scanning
settings. GitHub keeps each repository's scanning and quality setup in separate
interfaces. The [v0.20.0 provider catalogue](https://marketplace.upbound.io/providers/crossplane-contrib/provider-upjet-github/v0.20.0)
and the [v0.24.0 provider catalogue](https://marketplace.upbound.io/providers/crossplane-contrib/provider-upjet-github/v0.24.0)
have the same coverage for these settings.

| Setting | Crossplane coverage | GitHub readback |
| --- | --- | --- |
| Code scanning default setup state, query suite, schedule and languages | No managed resource | [Get code scanning default setup](https://docs.github.com/en/rest/code-scanning/code-scanning#get-a-code-scanning-default-setup-configuration) |
| Code Quality setup and languages | No managed resource | [Get Code Quality setup](https://docs.github.com/en/rest/code-quality/code-quality#get-a-code-quality-setup-configuration) |
| Code Security, secret scanning and push protection | `Repository.spec.forProvider.securityAndAnalysis` | [Repository provider reference](https://registry.terraform.io/providers/integrations/github/latest/docs/resources/repository#security_and_analysis) |

For a new repository, finish choosing its languages before checking setup in
GitHub. If the repository declares its own CodeQL workflow, verify that GitHub
reports default setup as unconfigured and that the workflow supplies the required
results. Check Code Quality separately and keep paid AI findings off. The
[shared security configurations](../organization-security-configurations/README.md)
and [branch rules](../organization-rulesets/README.md) cover organization policy
and required results. The per-repository setup check is tracked in
[#1491](https://github.com/devantler-tech/.github/issues/1491).

A scheduled comparison needs successful reads from both setup endpoints before
it can record a baseline. Use the existing audit convention for an incomplete
read and report the setting as unknown. Compare the expected values with GitHub in
read-only mode once an approved reader is in place.

## Skills source retirement

The maintained skills belong to `agent-plugins` under monorepo#4742. All eight managed
identities for the former standalone skills source were withdrawn without `Delete`
authority. The maintainer subsequently authorized deletion of the native repository.
The completed migration no longer needs repository-specific retirement cases; normal
declarative coverage continues to govern the maintained portfolio.

## Legacy Actions retirement

The legacy `actions` repository has no managed Repository, labels, permissions or
team grants in this render. Its former resources did not claim `Delete`, so
withdrawing their manifests leaves the hosted objects in place until the separately
authorized repository deletion. `tests/actions-retirement.sh` checks the actual
render, rejects reintroduced management and proves incomplete reads fail closed.

This configuration change does not itself delete the repository or prove its last
publisher migrated. [#240](https://github.com/devantler-tech/.github/issues/240)
requires protected consumer migration, signed publication, observed GitOps
withdrawal and a private recovery backup before deletion. The live-coverage
exemption remains only while the repository is present; remove it after authenticated
post-delete checks. Drift, complete-census and deletion-acknowledgement gates stay enabled.

## Roadmap

GitHub Issues are the roadmap of record. Epic
[#56](https://github.com/devantler-tech/.github/issues/56) tracks the current
GitHub-as-code programme in three phases:

1. **Foundation** — publish the signed artifact and Observe-adopt repositories,
   teams, and provider credentials without assuming delete ownership (landed).
2. **Coverage** — extend the declarative source of truth across labels,
   rulesets, team access, repository metadata, and remaining org settings
   through the epic's linked children (active).
3. **Enforcement** — move each supported object from observation to active
   reconciliation only after its live state matches the manifest; retain the
   no-`Delete` policy until deletion is explicitly designed and reviewed.

## Credentials & refresh behavior

The provider authenticates with a GitHub App installation token from the
[token broker](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md).
Neither the provider nor what fetches the token holds an App key: a refresher in the
platform cluster proves who it is with its service-account token, gets a one-hour token
under [`crossplane-github.sts.yaml`](../.github/chainguard/crossplane-github.sts.yaml)
every five minutes, and writes it to the `brokered-github-credentials` Secret that
[`provider-config.yaml`](provider-config.yaml) names. Platform manages the
[token refresher](https://github.com/devantler-tech/platform/tree/main/k8s/bases/infrastructure/github-credentials/runtime/tokens/crossplane-github)
and the [credential Secret and its write grant](https://github.com/devantler-tech/platform/tree/main/k8s/bases/infrastructure/github-credentials/crossplane).
Three operational consequences:

- **What the provider may do is that policy.** `check-github-broker-policies.yaml` lists
  it in full, and both botantler Apps must hold every permission in it: the broker picks
  either, and GitHub refuses a token with a permission the App does not hold.
- **The provider keeps a client for up to 30 minutes** after it read the Secret, by the
  ProviderConfig's name. A change of the ProviderConfig takes up to that long to take
  effect.
- **A broker that gives no token does not break reconciliation immediately.** The last
  token stays in the Secret, and the refresher's pod turns unready 25 minutes after it
  was written. Once the token has expired, the managed resources report
  `Synced=False` and nothing is written. After a new one arrives, that can last up to
  30 minutes more, until the provider builds a new client.

## Authoring changes

The authoring conventions live in the repo's [`AGENTS.md`](../AGENTS.md) (the
canonical instructions file, for humans and AI agents alike) — in short:
declarative-only (never `gh api` writes or UI changes to managed config),
**Observe-first** adoption of live objects (`crossplane.io/external-name` +
a management policy excluding `Delete`), team-based ownership, and
`IssueLabels` declared as a complete superset of a repo's live labels. Validate
the following credential-free local checkpoint from the repository root:

```sh
kubectl kustomize deploy/ > /dev/null
bash tests/admin-team-policy.sh
bash tests/declarative-coverage.sh
```

These commands render manifests and check two policy invariants; they do not apply resources or
prove live reconciliation. They require `kubectl`, Bash and Mike Farah's `yq` v4. The
[CI workflow](../.github/workflows/ci.yaml) runs additional governance, release, deletion and
credential-boundary regressions; this is not its full matrix. For checkout and submission, use the
[repository contribution guide](../CONTRIBUTING.md).

See the platform repo's
[`docs/github-management.md`](https://github.com/devantler-tech/platform/blob/main/docs/github-management.md)
for the architecture, the credentials, and the **Observe-first**
adoption flow for bringing an existing repository under management without any
risk of recreating or deleting it.

## Admins policy

Issue [#95](https://github.com/devantler-tech/.github/issues/95) and PR
[#96](https://github.com/devantler-tech/.github/pull/96) defined and validated
the separate `Admins` team, its explicit maintainer membership, and its
repository grants in both disabled and enabled states. The policy covers the
active repositories listed in the [Admins policy test](../tests/admin-team-policy.sh).
Issue [#102](https://github.com/devantler-tech/.github/issues/102) records its activation.

An archive stays outside the active shared merge-policy patch, in
`archived-repositories/`, and becomes Observe-only once archived. That directory's
`kustomization.yaml` documents the three steps: withdraw the repository's active
management, make one Observe and Update change that sets `archived: true` with every
other setting that can take a default declared at its live value (the provider would otherwise
send each omitted one as its default), then return to Observe-only once GitHub
reports the repository archived. `tests/repository-update-policy.sh` admits that
update only for the repositories it lists as being archived, bound to their external
names. `go-template` and `dotnet-template` (ADR 0018, devantler-tech/monorepo#5062),
`zitadel` and `provider-upjet-zitadel` (devantler-tech/monorepo#5328) were archived
this way, and then deleted on 2026-12-08. `fleet-gitops` (devantler-tech/monorepo#5509) was
archived this way on 2026-12-19 and withdrawn for deletion, so no repository is archived now.

Archived repository mirrors are withdrawn before explicit repository deletion
([#679](https://github.com/devantler-tech/.github/issues/679)). Removing a mirror
does not delete its GitHub repository: its management policy excludes `Delete`.
Required CI exercises the refusal boundary, the archive exception and the
legitimate zero-archive state.

The active policy is fully declarative and omits both `Delete` management and
external names, so it cannot delete teams, memberships, or grants. Validate the
production render and policy invariants with:

```sh
kubectl kustomize deploy/ > /dev/null
bash tests/admin-team-policy.sh
bash tests/declarative-coverage.sh
```

`declarative-coverage.sh` reads the **rendered** output, so it also catches a
manifest that exists on disk but was never wired into its directory's
`kustomization.yaml` — that file renders to nothing and never reconciles.
