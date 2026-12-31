# AGENTS.md — devantler-tech/.github (GitHub-as-code)

Conventions for AI agents and human contributors working in this repo. This is the **canonical**
instructions file (plain Markdown, read natively by GitHub Copilot — including **Copilot code
review** — Cursor, Codex, … and by Claude Code). It defers to the monorepo's root
[`AGENTS.md`](https://github.com/devantler-tech/monorepo/blob/main/AGENTS.md) for the **shared
engineering contract** (PR/commit conventions, trust gate, guardrails, draft-PR discipline); the
rules below are what's **specific to this repo**.

## What this repo is

Three things share one repo:

1. **The org's public profile** — `profile/README.md` (rendered on the org page), plus the org-wide
   community health files in [`.github/`](.github/) (`CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`,
   `SECURITY.md`, issue/PR templates) and the shared [`workflow-templates/`](workflow-templates/).
2. **The org's declarative GitHub configuration** — [`deploy/`](deploy/), the **source of truth for
   the devantler-tech org's GitHub state**, expressed as [Crossplane](https://crossplane.io) managed
   resources via
   [provider-upjet-github](https://github.com/crossplane-contrib/provider-upjet-github).
3. **The suite's shared CI/CD building blocks** — composite actions and reusable workflows every
   product repository calls. See [Actions catalogue](#actions-catalogue).

On every `v*` tag, [`cd.yaml`](.github/workflows/cd.yaml) publishes `deploy/` as a **cosign-signed
OCI artifact** to `ghcr.io/devantler-tech/github-config/manifests`. The
[platform](https://github.com/devantler-tech/platform) cluster onboards it as the **`github-config`
tenant**, which verifies the signature and then has Flux + Crossplane **reconcile the live GitHub org
to match these manifests — including reverting out-of-band changes made in the GitHub UI or via
`gh api`**. See platform's
[`docs/github-management.md`](https://github.com/devantler-tech/platform/blob/main/docs/github-management.md)
for the architecture, the credentials, and the Observe-first adoption flow.

## Golden rules (repo-specific)

- **Manage GitHub declaratively — never imperatively.** Org / repo / team / label configuration is
  changed **only** by editing `deploy/` and shipping a PR. Do **not** use `gh api` writes or the
  GitHub UI to change managed config: the `github-config` tenant reverts out-of-band drift, so an
  imperative change is at best a no-op and at worst churns against the reconciler. (Reading via
  `gh api` is fine; *writing* managed config is not.) Applying an **existing** label to an issue is
  triage (content, allowed); creating or editing a label **definition** is config (declarative-only).
  Unsupported provider surfaces use reviewed-main reconcilers: Actions execution policies live in
  [`workflow-execution-policies/`](workflow-execution-policies/), and organization custom-property
  schemas in [`custom-properties/`](custom-properties/). Their repository-owned apply workflows
  consume these declarations; change the files, never the live configuration. Repository property
  values remain namespaced Crossplane resources under `deploy/repository-properties/`.
- **Ownership goes to a team, not an individual.** The canonical owner across the suite is the
  `maintainers` team — model access on `Team`/`TeamRepository`, never on individual logins.
- **Observe-first when adopting an existing resource.** A new `Repository`/`IssueLabels`/team CR for
  an already-live object must adopt it without risk of recreate/delete: set the
  `crossplane.io/external-name` annotation to the live name and use a management policy that
  **excludes `Delete`** (observe/late-initialize), per platform's `docs/github-management.md`. Once
  adopted, an active `Repository` normally runs on `Observe`/`Create`/`Update` **without `LateInitialize`**:
  the values late-initialized *during adoption* stay in `forProvider` as provider-owned state, and
  once `LateInitialize` is gone **no newly observed field is ever copied in again** — so a resource
  adopted without a given field never acquires it, and nothing but the config can supply it. A
  field the org already enforces, such as `webCommitSignoffRequired`, must be **declared in
  `forProvider` at the value the org enforces** — never left unset and never seeded through
  the create-only `initProvider`. upjet builds the Terraform configuration from `forProvider`, an
  absent optional bool takes the provider's zero value of `false`, and `false` against a live `true`
  is a permanent diff, so every update PATCH carries `web_commit_signoff_required: false` and GitHub
  rejects the whole request with 422 "Commit signoff is enforced ... and cannot be disabled".
  Declaring the live value removes that field's own diff. The deployed provider-upjet-github
  v0.20.0 embeds terraform-provider-github v6.13.0, whose fix for
  [upstream #2077](https://github.com/integrations/terraform-provider-github/issues/2077) omits the
  unchanged field when another setting needs an update. Active repositories can therefore use
  `Update` while keeping the enforced live value explicit. KSail's Repository resource declares
  the workflow-mode Pages settings for its documentation site. The managed GitHub App has read-only
  Pages access, so KSail declares the deprecated `pages` field exactly as GitHub reports it.
  Declaring the whole list replaces stale provider state and leaves no Pages diff for an update to send (issue #232). KHoist's newly
  bootstrapped site has no observed Pages block, so an enforced declaration instead retries a
  forbidden Pages PUT. Keep only its Pages bootstrap expectation in `initProvider.pages`, retain
  the homepage and repository settings in `forProvider`, and verify the Pages expectation through
  the read-only repository drift check (#614). Do not expand the managed App's Pages permissions.
  After a repository's one-time
  `archived: true` update lands, move it to exactly `Observe`: GitHub makes archived repositories
  read-only, and retaining `Update` or `LateInitialize` lets newly exposed provider fields create a
  permanent update loop. `tests/repository-update-policy.sh` pins both invariants. Verify
  the provider kind/field schema against the authoritative source
  ([crossplane-contrib/provider-upjet-github `package/crds/`](https://github.com/crossplane-contrib/provider-upjet-github)
  and `examples-generated/namespaced/`) — the CRs cannot be schema-validated locally (no cluster; CI
  only runs `kubectl kustomize`).
- **Removing a topic takes two changes in one pull request.** `topics` is a merged set. An entry that the
  provider wrote during adoption stays in the live object after it leaves the file, and the provider then
  puts it back on GitHub (#300). When you remove an entry that may be that old, also give the resource a new
  `metadata.name` and keep its external name, as `deploy/repositories/platform-template.yaml` does. Flux then
  creates a clean object and prunes the old one, which leaves the repository alone because `Delete` is
  omitted. A clean object holds no adopted values, so declare the live value of `visibility`, `isTemplate`,
  `homepageUrl` and every `has*` setting first. The pull request body must acknowledge the removed name.
- **`IssueLabels` is authoritative** (Terraform `github_issue_labels`): it declares a repo's
  **complete** label set and **removes** any undeclared label. Before applying it to a repo with live
  labels, enumerate that repo's existing labels (including Dependabot's `dependencies` /
  `github_actions`, Renovate extras) so the declared set is a superset — or you will delete labels in
  use. The canonical taxonomy lives once in [`deploy/labels/kustomization.yaml`](deploy/labels/)
  (a shared patch appended to every repo); each `deploy/labels/<repo>.yaml` adds **only** that repo's
  automation-specific extras, including dependency/ecosystem labels and lifecycle labels that an
  automation requires to retain state.

## `deploy/` layout

| Path                                        | Contents                                                                                                 |
|---------------------------------------------|----------------------------------------------------------------------------------------------------------|
| `deploy/repositories/<repo>.yaml`           | one `Repository` per managed repo (settings, merge/signoff, metadata)                                    |
| `deploy/teams/`                             | one `Team` per file; includes the active Maintainers and Admins teams                                    |
| `deploy/team-memberships/`                  | one explicit user-to-team membership per file                                                            |
| `deploy/team-repositories/`                 | one team-to-repository permission grant per file                                                         |
| `deploy/labels/<repo>.yaml`                 | one `IssueLabels` per repo; canonical taxonomy in `labels/kustomization.yaml`                            |
| `deploy/environments/`                      | repository deployment environments and their branch policies                                             |
| `deploy/repository-permissions/<repo>.yaml` | one `RepositoryPermissions` per active (non-archived) repo; requires actions pinned to a full commit SHA |
| `deploy/repository-properties/`             | generated explicit values for each active repository; source and ownership in `custom-properties/`       |
| `deploy/actions-variables/`                 | the value and sharing of each Actions variable named in `.github/actions-secrets.yaml`                   |
| `deploy/provider-config.yaml`               | the provider-upjet-github `ProviderConfig` (a token from the GitHub token broker)                        |
| `deploy/kustomization.yaml`                 | top-level kustomization wiring the above + the shared repo-settings patch                                |

## Maintenance

The **roadmap of record** is GitHub Issues — epic [#56](https://github.com/devantler-tech/.github/issues/56)
("declarative GitHub-org-as-code") with native issue types and sub-issue links. Triage incoming issues into that
structure; implementing PRs use `Fixes #N`.

Organization settings not represented by the provider are audited against
[`organization-settings/expected.json`](organization-settings/README.md). The check is read-only:
0 means all declared settings match, 1 means measured drift, and 2 means invalid or incomplete
evidence. Its manual workflow runs only on reviewed main after explicit opt-in, requests read
authority and never changes settings. Keep both observation/failure controls and the workflow
credential-boundary mutations in CI. Provider adoption remains in #85; scheduling and flag
retirement remain in #404.

Routine repository/admin-team monitoring is described in
[`.github/governance-audits.md`](.github/governance-audits.md). Its daily schedule is enabled;
manual execution is input-free and requires reviewed main. Keep admission, private-diagnostic suppression,
complete-outcome reporting and source/credential mutations in required CI. Routine admission has no experimental switches. Natural scheduled observation and
main dispatch prove both full checks and the reporter. Legacy maintenance retirement is complete
(#84). Actions has also been deleted (#240); its temporary coverage exemption is removed, so
an undeclared recreation must fail the coverage audit. Historical signer identities remain data.

The existing organization CodeQL finding rule is imported Observe-only. Run
`bash tests/code-scanning-ruleset.sh` after changing its identity, read-only
lifecycle or CI integration. Full observed selectors, thresholds and bypasses
are required before any managed adoption; see
[`deploy/organization-rulesets/README.md`](deploy/organization-rulesets/README.md)
and the remaining observation and coverage gates in #636. Run
`bash tests/metadata-code-scanning-ruleset.sh` after changing the separate
organization rule for `.github` and `monorepo`; preserve its exact verified scope,
all finding thresholds, no bypasses and non-deleting lifecycle. Native creation
and positive/refusal evidence remain separate delivery gates.

The adopted dependency-review, auto-merge, workflow-scanning and language-selected
.NET rules permit only Observe and Update after complete native observation (#674).
Run `bash tests/legacy-workflow-observation.sh` after changing these rules. It binds
all four rules to their captured native state and permits the maintained workflow
source, required provider encodings, and the language-selected .NET rule's disabled
state with one inert rule after the effective-consumer census (#703).
Native application and ordinary consumer execution remain separate gates under #237.

**Validate before every PR** (the sole required check, `CI - Required Checks`, gates on this):

```sh
kubectl kustomize deploy/ > /dev/null   # must build clean
bash tests/admin-team-policy.sh         # Admins policy invariants
bash tests/declarative-coverage.sh      # every repo declared in every rendered dimension
bash tests/custom-properties.sh        # explicit values, schema ownership and refusal controls
bash tests/declarative-coverage-fail-closed.sh # rendered-label reads fail closed
bash tests/actions-retirement.sh       # retired catalogue has no rendered management
bash tests/repository-update-policy.sh  # active Repository update invariants
bash tests/signing-rule-retirement.sh  # signing-rule identity, safe lifecycle and staged scope
bash tests/release-contract.sh          # deploy/ changes must trigger a release
bash tests/deploy-deletions.sh          # removed deploy/ resources must be acknowledged per resource
bash tests/repository-drift.sh          # declared-vs-live comparison logic
bash tests/repository-coverage.sh       # live-org-vs-deploy/ comparison logic
bash tests/actions-secrets.sh           # declared-vs-live names, against an offline API stand-in
bash tests/apply-actions-secrets.sh     # removing and narrowing names, against an offline API stand-in
bash tests/workflow-execution-inventory.sh # who and what can start each workflow
bash tests/workflow-execution-actors.sh  # live actor IDs/types observed per workflow and event
bash tests/workflow-execution-policies.sh # reviewed execution policies are valid desired state
bash tests/apply-workflow-execution-policies.sh # the policy reconciler, against an offline API stand-in
bash tests/apply-organization-rulesets.sh # the ruleset reconciler, against an offline API stand-in
bash tests/apply-security-configurations.sh # the security configuration reconciler, the same way
```

Those nineteen commands are the baseline checks that `ci.yaml`'s `validate-manifests` and
`test-declared-names` jobs run; the same workflow also runs the catalogue's tests (see [Actions catalogue](#actions-catalogue)). Pull requests additionally pass
their changed paths and title through `scripts/validate-release-contract.sh` and their base/head
renders plus the pull-request body through `scripts/validate-deploy-deletions.sh` (every managed
resource that leaves the render needs its own `Deletion-Acknowledged: <Kind>.<group>/<name>` body line, spelled the way the
failure prints it); merge groups skip those event-specific checks. The deletion check also renders
`deploy/` at the base, so a pull request whose base `main` does not build fails there with kubectl's
exit status.

Both validators are owned by `.github/actions/pr-admission`. The shared required
`repository-pr-admission.yaml` runner executes that implementation from the pull request's immutable
reviewed base and treats candidate manifests, history and metadata only as data. Editing candidate
CI or validators cannot replace it. Keep `tests/deploy-guards-ruleset.sh` and
`tests/repository-admission-ruleset.sh` passing after changing this boundary. The former singleton
organization associations are disabled, inert, non-deleting records after native positive and
tampering proof; the repository-local `deploy-guards.yaml` wrapper remains independently tested.

Shared admission for this catalogue and monorepo requires both organization workflow injection
and a repository-bound executed result; the ordinary source-only skipped result cannot satisfy it.
A broken reviewed source can block its own repair. Only a maintainer may coordinate a temporary
recovery with reconciliation and restore all affected bindings afterward. That procedure must
account for both active bindings, not the retired singleton rule. Agents never automate an
emergency bypass or fall back to a candidate-controlled validator.

Organization-required workflows ignore pull request title/body edits even when their trigger lists
`edited`. The deletion check reads the body when it runs, so re-run the failed admission check after
adding a `Deletion-Acknowledged:` line. `pr-metadata-guards.yaml` provides manually dispatched read-only feedback from reviewed main.
It reads the current open catalogue PR through GitHub's API, binds validators to the workflow's
immutable source revision, and treats the candidate as data only. It refuses fork PRs and other
bases. It has no required-status binding; the existing full CI protection still applies.
Keep `.github/tests/test-ci-metadata-events.sh` passing. Retain catalogue CI's `edited` trigger
until trusted producer, current-head attribution and live enforcement are proven under #250.

`kubectl` (with built-in kustomize) is preinstalled on CI runners. A clean build proves the manifests
are well-formed; the Crossplane CRDs themselves are applied/validated **on-cluster** (the
`github-config` tenant), not in CI — so a green build is necessary but not sufficient, and any new CR
must be schema-checked against the provider's published CRDs (above).

Repo-specific watch-list for the daily engineer:

- **Drift / coverage.** New repos in the org, or org/repo/team settings changed in the UI, mean
  `deploy/` is now behind reality. Bringing them under management (Observe-first) is `roadmap`/
  `enhancement` work — never a UI fix. `repository-coverage-check.yaml` runs
  [`scripts/check-repository-coverage.sh`](scripts/check-repository-coverage.sh) daily at 05:29 UTC
  and on `workflow_dispatch`, and fails on an `UNDECLARED` live, non-archived repository. Its App
  token reads metadata across every installed repository, because scoping it to the declared ones
  would hide an undeclared private repository; it fails closed when the App installation is
  limited to selected repositories or the listing misses a declared one. A failing run on `main` opens the issue *Scheduled repository coverage check is failing on
  main*, and the next passing run closes it.
- **Actions secrets and variables.** Every stored Actions or Dependabot secret and Actions variable in
  the organization is declared in
  [`.github/actions-secrets.yaml`](.github/actions-secrets.yaml) (monorepo ADR 0021): create, move or
  remove one only with a change there. A variable's value and sharing are Crossplane resources in
  `deploy/actions-variables/`, kept in step with that file by `tests/actions-secrets.sh`. `actions-secrets-check.yaml` runs
  [`scripts/check-actions-secrets.sh`](scripts/check-actions-secrets.sh) daily at 05:41 UTC, after a
  change to the file and on `workflow_dispatch`. It fails on undeclared entries, missing required
  entries, inactive readers, or excess sharing. An Actions environment secret with
  `lifecycle: temporary` may be absent between runs and still needs an active workflow reader.
  The check compares names only and changes nothing. The public log prints counts. Run the check
  locally with `--names` to identify findings and keep undeclared names out of public artifacts.
  A failing run on `main` opens the issue
  *Scheduled Actions secrets check is failing on main*, and the next passing run closes it. To remove a
  name the maintainer has confirmed, list it under `remove`: `actions-secrets-apply.yaml` deletes it,
  and takes an organization name away from repositories its entry does not list. Read the header of
  [`scripts/apply-actions-secrets.sh`](scripts/apply-actions-secrets.sh) for what it refuses. A
  variable first loses `Create` in its `deploy/actions-variables/` resource, in a release of its own.
- **Declared settings that never landed.** `repository-drift-check.yaml` runs
  [`scripts/check-repository-drift.sh`](scripts/check-repository-drift.sh) and fails when a
  `forProvider` field disagrees with the live repository. Cluster state cannot answer this alone: a
  `Repository` only PATCHes when it has a pending diff, so an `Observe`-only resource — or one whose
  writes GitHub rejects — reports `Synced=ReconcileSuccess` while its declaration is never applied.
  A `DRIFT` line is a real defect in one of those two shapes; fix the resource, never the live repo.
  It runs daily at 05:17 UTC and on `workflow_dispatch`. The scoped App token reads repository
  settings through REST and fills missing merge-policy fields through GraphQL. Both reads must
  identify the same repository and visibility; missing fields or partial responses fail the check.
  A failing scheduled or dispatched run on `main` opens or updates the issue *Scheduled repository
  drift check is failing on main*, and the next passing run closes it; triage that issue like any
  other breakage. Runs are queued rather than overlapping, so an older result never overwrites a
  newer one. `tests/repository-drift.sh` pins that wiring.
- **Workflow execution policies are applied by a workflow, not Crossplane.**
  `apply-workflow-execution-policies.yaml` runs when a change to `workflow-execution-policies/` or
  its reconciler lands on `main`, daily at 05:43 UTC, and on `workflow_dispatch`. It gets a token
  with organization administration only from the GitHub token broker, through
  `.github/chainguard/apply-workflow-execution-policies.sts.yaml`, makes the live policies match the
  files by name, reads each back, and never deletes one. A red run names the
  policy and prints `FAILED`, `MISMATCH` or `UNKNOWN`; fix the file or the credential, never the
  live policy. Moving these into `deploy/` once the provider supports them is
  [#226](https://github.com/devantler-tech/.github/issues/226). The same workflow applies the
  rulesets in [`organization-rulesets/`](organization-rulesets/README.md), which use a rule the provider
  does not know, and the settings in
  [`organization-security-configurations/`](organization-security-configurations/README.md): every
  security feature of GitHub in every repository.
- **`cd.yaml` is the publish path**, triggered on `v*` tags only; `ci.yaml` produces the PR-time
  required check. A red `cd.yaml` means the org-config OCI artifact didn't republish — investigate
  before assuming the live org is in sync.
- **Agent-file freshness.** Keep this `AGENTS.md` in sync with the actual `deploy/` layout and the
  shared contract. This repo does **not** carry a separate `.github/copilot-instructions.md` — Copilot
  reads `AGENTS.md` directly, so a parallel review-only file would be redundant (per the root contract,
  if one ever appears, delete it and fold anything unique here).

## Actions catalogue

The shared actions and reusable workflows are governed by this core and the topic guides below.
Read each guide before doing the work its row names.

| Guide                                                                      | Read before                                                                        |
|----------------------------------------------------------------------------|------------------------------------------------------------------------------------|
| [Catalogue layout and references](.github/agent-guides/catalogue.md)       | Adding or moving components, self-references, release conventions                  |
| [Workflow and CI contracts](.github/agent-guides/workflows.md)             | Any catalogue implementation, test or workflow change, including feature flags     |
| [Validation and publication contracts](.github/agent-guides/validation.md) | Any catalogue validation, to-do forwarding, publication or release-recovery change |
| [Tested invariants](.github/agent-guides/invariants.md)                    | Any catalogue implementation or test change                                        |

### Layout

The [catalogue layout](.github/agent-guides/catalogue.md#layout) lists component directories and all repository-owned workflows. Catalogue workflows declare `workflow_call`; the others operate this repository.

### Key configuration files

- `.releaserc` — This repository's semantic-release configuration. The `create-release` self-test dry-run reads it too. A `fix(deps)` bump of this repository's own `.github/` or `actions/` pins does not release; it ships with the next real release.
- `.mega-linter.yml` — MegaLinter config (disables SPELL_CSPELL)
- `.yamllint.yml` — YAML linting rules
- `.cspell.json` — Spell-checker config and custom words
- `.markdownlint.json` — Markdown linting rules
- `zizmor.yml` — Zizmor security scanner pinning policies

### Conventions

Full detail in [actions/CONTRIBUTING.md](actions/CONTRIBUTING.md). Key rules:

- **Action directory naming:** `actions/<active-verb>-<purpose>` (e.g., `setup-ksail-cli`, not `ksail-setup`)
- **Inputs/outputs:** kebab-case only (e.g., `app-id`, `github-token`)
- **Action type:** Prefer **composite** over JavaScript/Docker
- **External action pinning:** Pin third-party actions (non-`actions/*`, non-`github/*`, non-`devantler-tech/*`) to commit SHAs with a `# v<version>` comment — enforced by `zizmor.yml`. For a main-tracked dep with no releases, use `# <branch> (no upstream releases)`.
- **`action.yaml`:** Always set `author: devantler-tech`
- **Distribution / Marketplace:** The remaining portfolio-first catalogue is directly reusable and unlisted while it contains multiple subdirectory actions and reusable workflows. Skill maintenance actions live in the standalone `setup-agent-skills-action`, `update-agent-skills-action`, and `guard-installed-skill-edits-action` repositories. Marketplace does not automatically list nested action metadata, so do not add `branding:` blocks here as a proxy for publication.

#### Test jobs

Read the [workflow and CI contracts](.github/agent-guides/workflows.md#test-jobs) before adding or changing a test. Keep the required reducer, credential boundaries and native behavior proofs intact.

**Failure-mode coverage for gating workflows (the convention):** every **gating** reusable workflow — one whose job is to *fail a PR on bad input* — carries **both** a *passes-on-good-input* and a *blocks-on-bad-input* self-test, because a happy-path test alone cannot catch a gate that silently stopped biting. The pattern (per `test-govulncheck-strict-blocks` and `test-zizmor-blocks`): point the gate's **own** action — pinned to the **same SHA**, guarded by a `*-action-lockstep` check — at a deliberately-bad fixture under `.github/tests/`, `continue-on-error`, then assert the run *failed* **and** reported the expected finding (so an operational error can't false-pass). The fixture lives **outside** the gate's own scan scope (e.g. `.github/tests/zizmor-fixture/` is outside `.github/workflows/`) so it never trips the real gate. **Non-gating** workflows (release/publish/deploy dry-runs, `enable-auto-merge`, `template-sync`, `update-agent-skills`, `scan-for-todo-comments`) have no "bad input" to reject, so a happy-path `[Test]` job is complete coverage. Where a clean failure-mode fixture is genuinely impractical, record the reasoned gap rather than forcing a fragile test: the `dependency-review` workflow needs a PR diff introducing a bad dependency, so its blocking path is replayed at the action level by the offline `on-failure-vulnerable` scenario (see *Dependency-review comment coverage*) rather than through the workflow.

### Authentication Patterns

GitHub App tokens (not `GITHUB_TOKEN`) are used for operations that must trigger other workflows or bypass branch protection. They come from the GitHub token broker ([ADR 0020](https://github.com/devantler-tech/monorepo/blob/main/docs/adr/0020-one-github-token-broker.md)): the job proves its identity with an OIDC token, and the broker mints what one reviewed trust policy allows. No workflow here reads an App key:

```yaml
permissions:
  id-token: write # proves this job's identity to the GitHub token broker
steps:
  - name: 🔑 Get a GitHub App token from the token broker
    uses: octo-sts/action@<sha> # <version>
    id: app-token
    with:
      domain: sts.platform.devantler.tech
      scope: devantler-tech
      identity: <identity> # .github/chainguard/<identity>.sts.yaml
```

- **Trust policies** — each `.github/chainguard/<identity>.sts.yaml` names the workflow and callers that may ask, and the permissions and repository scope of the token. Add or widen one only in a reviewed pull request; [`check-github-broker-policies.yaml`](.github/workflows/check-github-broker-policies.yaml) checks every policy.
- **Callers** — a job that calls a shared workflow which gets a broker token grants `id-token: write`, even when that call mints none: GitHub checks a called job's permissions when the run starts. The shared workflows declare no App key secret, so a caller that passes one fails to start.
- **Two App identities** — botantler-1 and botantler-2 are interchangeable. A policy names no App, and the broker mints from whichever has more rate limit left. A pull request cannot be approved by its opener.

### Validation Commands

```bash
# Run yamllint
yamllint .github/workflows/

# Check action/workflow pinning with zizmor
zizmor --config zizmor.yml .github/workflows/

# Lint workflows (if installed)
actionlint
```

### Maintaining the catalogue

The auto-merge workflow's own allow-lists (`TRUSTED_BOT_AUTHORS`, `TRUSTED_TRIGGER_ACTORS` and `TRUSTED_REVIEW_ACTORS` in `.github/workflows/enable-auto-merge.yaml`) decide what that workflow acts on and are maintained only there; they are separate from the agents' trust gate in the monorepo `AGENTS.md`.

**Blast radius first:** a change to a composite action / reusable workflow affects **every consumer repo**. Prefer additive, backward-compatible changes; call out any breaking input/output change prominently in the PR body and treat it as a deliberate decision (keep an alias where feasible). List the consumers first with the monorepo's [`consumer-census.sh`](https://github.com/devantler-tech/monorepo/blob/main/.claude/scripts/consumer-census.sh): from a monorepo checkout, `.claude/scripts/consumer-census.sh "<path inside this repository, such as .github/workflows/<name>.yaml, without owner or ref>"` (that form matches both remote and same-repository callers) prints each caller's `file:line`; read each caller's inputs there, because an input-name search misses callers that rely on a default. An `UNKNOWN` repository was not searched, which is never zero consumers. The output must have a row for `.`, the monorepo itself; a census without that row comes from a checkout older than devantler-tech/monorepo#4925, so update the checkout first. That row searches whatever the checkout calls `origin`, so run the census from a checkout of `devantler-tech/monorepo` itself, never from a fork. The census covers only the default branches of the monorepo and its non-archived submodules: check separately callers on this pull request's branch and other active branches, repositories that are not submodules, and repositories that an organization ruleset makes run a required workflow.

**Validate before any PR:** `actionlint` on every changed workflow/action (else a thorough YAML parse); confirm `uses:` refs resolve and are pinned/aligned; check `inputs`/`outputs`/`shell:` are declared; for reusable workflows keep `on: workflow_call` inputs/secrets backward-compatible. No app build here — YAML correctness + pinning is the gate. Keep all remote actions pinned to full-length commit SHAs. Native `$/` self-references bind to the defining file's repository and exact commit; same-source actions and reusable workflows use this form. Retain source checkouts only where scripts or fixture data still need their files. Deliberately checked-out product-base validators must retain that different source identity. Follow the catalogue guide's self-reference rules; never weaken a security control to pass a check.

Read the [tested invariants](.github/agent-guides/invariants.md) before changing their implementation or self-tests.

The root instruction budget reserves 500 bytes below 32 KiB. Run the required layout check after changing this file, a guide or repository-owned workflow:

```bash
bash .github/tests/test-agent-instructions-layout.sh
```
