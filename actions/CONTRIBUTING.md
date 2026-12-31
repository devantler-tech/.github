# Contributing

This guide covers composite actions and reusable workflows. For a first documentation change,
checkout, local checks and PR submission, start with the [repository contribution guide](../CONTRIBUTING.md).
Keep this guide for catalogue-specific conventions rather than duplicating that setup.

## Naming Conventions

### Action Directories

Use the `<active-verb>-<purpose>` pattern:

- ✅ `triage-stale-issues`, `setup-ksail-cli`, `validate-naming`
- ❌ `stale-action`, `ksail-setup`, `naming`

### Inputs and Outputs

Use **kebab-case** for all action inputs, including secret-backed ones. Workflow inputs can keep their own conventions:

- ✅ `app-id`, `go-version`, `github-token`, `app-private-key`
- ❌ `app_id`, `goVersion`, `GITHUB_TOKEN`, `APP_PRIVATE_KEY`

## Action Structure

Each action directory must contain:

- `action.yaml` — Action metadata with `name`, `description`, `author: devantler-tech`, inputs, and steps
- `README.md` — Documentation following the [template](#readme-template)

### README Template

```markdown
# <Action Name>

<One-line description>

## Inputs

| Name | Description | Required | Default |
|------|-------------|----------|---------|

## Outputs

| Name | Description |
|------|-------------|

## Usage

### <Scenario>

\`\`\`yaml
steps:
  - uses: devantler-tech/.github/actions/<action-name>@<full-commit-sha> # vX.Y.Z
    with:
      ...
\`\`\`
```

## Action Type

Prefer **composite actions** over JavaScript or Docker actions unless complexity demands otherwise.

## Distribution and Marketplace

The action suite is portfolio-first and publicly reusable by direct path, but it
is intentionally not published as a family of GitHub Marketplace listings in its
current multi-action repository layout. Marketplace publishing requires a root
`action.yml` or `action.yaml`; metadata in subdirectories is not automatically
listed. Do not add `branding:` to nested action metadata as a proxy for
publication.

If an action develops enough independent demand to justify its own repository,
extract it deliberately into an `<action-name>-action` repository with its own branding,
release lifecycle, and Marketplace listing.

## Testing

Every action has a `test-<action-name>` job in the consolidated
[`.github/workflows/ci.yaml`](../.github/workflows/ci.yaml). The job calls the local
action with `uses: ./actions/<action-name>`, starts with SHA-pinned
`step-security/harden-runner` in audit mode, checks out with
`persist-credentials: false`, and verifies its real behavior with safe fixtures.
The read-only workspace fixture calls its native composite before checkout. The
first-step guard verifies its immutable audit and checkout steps and the
fixture's contents-read permissions.
Reusable-workflow scenarios are jobs in that same file and call
`uses: ./.github/workflows/<workflow>.yaml` with non-destructive parameters.

Wire every new job into **both** `ci-required-checks.needs` and the trusted inline
summary step's `JOB_RESULTS` value using `${{ needs.<job-id>.result }}`. A job omitted
from either side is incomplete coverage. The summary runs with `always()` and
`permissions: {}` and executes no checked-out action; it is the sole exception
to harden-runner-first. Run the coverage and script-wiring checks from
[`AGENTS.md`](../AGENTS.md#test-jobs) before opening a PR.

Every `.github/tests/test-*.sh` entrypoint, regardless of executable bit, has an
unconditional dedicated invocation in a blocking CI job, anchored at the
repository root and included in both summary aggregations. Printed commands,
comments and helpers do not count as execution.

## Security

- Run [zizmor](https://github.com/zizmorcore/zizmor) to scan for GitHub Actions vulnerabilities
- Pin every remote action and reusable workflow to a full 40-character commit SHA,
  including `actions/*`, `github/*` and `devantler-tech/*`. Use
  `@<full-commit-sha> # vX.Y.Z` in documentation and replace both placeholders before
  running an example. Local `./` references resolve against the checked-out commit.
- **External action pin comment convention.** Annotate each third-party SHA pin so a
  reader can tell at a glance whether it tracks a tag or a branch:
  - Pinned to a release tag → `# v<version>` (e.g. `# v6.0.2`). This is the default;
    use it whenever the upstream publishes releases.
  - Pinned to a branch commit because the upstream publishes **no tags or releases**
    (main-tracked only) → `# <branch> (no upstream releases)` (e.g.
    `# main (no upstream releases)`). This keeps the comment honest — it names the
    branch and *why* there is no version, so a future re-pin to a newer branch
    commit is not mistaken for a floating branch ref.
- **Every version pin is tracked or listed.** `.github/scripts/version-pin-census.sh`
  lists every pin in workflows, workflow templates, action metadata, Go modules and npm toolchains.
  Dependabot tracks versioned full-SHA actions in covered directories, Go modules in `gomod` entries
  that do not ignore `*`, and locked npm toolchain dependencies in `npm` entries that update the
  whole toolchain directory. Any other pin needs an entry with its refresh path in
  `.github/version-pins.json`. That covers images, which must always carry a digest,
  tool versions in `run:`, `with:` and `env:`, branch-tracked actions and frozen
  fixtures. A Docker action whose metadata runs a floating image tag is called by
  image digest instead (`uses: docker://<image>:<tag>@sha256:<digest>`). The census
  fails on a mutable, untracked or unlisted pin and on a manifest entry that no
  longer matches. Update the entry in the same PR as the pin.
  `bash .github/tests/test-version-pin-census.sh` runs it with its refusal controls.
  Image references are checked under `image:`, `container:`, `docker://`, any
  `*_IMAGE` assignment, `docker run`/`pull`/`create` arguments, joined across continued
  lines, and every digest anywhere. In an expression, each result branch must be
  digest-pinned or empty. The census has four limits. It cannot see inside third-party
  actions, so check a new Docker action's `runs.image` by hand. It does not resolve
  shell variables, other than `*_IMAGE` assignments. A tool version needs a dotted
  number (`pkg@1.2`, not `pkg@1`). And a `#` inside a quoted string ends the scanned
  text.
- **The release toolchain leaves npm out.** `semantic-release` depends on its npm plugin, which
  brings a full copy of npm with its own old libraries inside. The plugin never runs that copy: it
  runs the npm of the repository it releases, or the runner's. The `overrides` entry in
  `.github/toolchains/semantic-release/package.json` therefore puts a tiny package that the set
  already has in its place, so the security scans have nothing old to find there. Remove the entry
  when a published npm passes the scans.

## Reliability

A composite step that performs a **network pull** — a Homebrew tap/install, a
registry login, a tool/toolchain download — can fail a *required* CI check on a
transient registry/network flake (a GHCR 5xx, a DNS/TLS blip) rather than on a
real defect, blocking unrelated PRs across every consumer repo. Wrap such pulls
in the shared bounded-retry helper so infra noise can't masquerade as a failure:

```bash
retry() { bash "${GITHUB_ACTION_PATH}/../../.scripts/retry.sh" "$@"; }
retry brew install <formula>
```

`.scripts/retry.sh` retries with exponential backoff (tunable via
`RETRY_MAX_ATTEMPTS`, `RETRY_BASE_DELAY`, `RETRY_MAX_DELAY`) and exits non-zero
with the command's last status once attempts are exhausted, so a genuine failure
still reds the check. Only wrap the **network** commands — leave local operations
unwrapped. It is used by `setup-ksail-cli` (`gh release download`).
The standalone [setup](https://github.com/devantler-tech/setup-agent-skills-action)
and [update](https://github.com/devantler-tech/update-agent-skills-action) actions
own their installer and registry retry helpers as part of the reliability pillar
(tracked in issue 247 of the former Actions repository).

## Commits

Use [semantic commits](https://www.conventionalcommits.org/):

- `feat:` — New action or feature
- `fix:` — Bug fix
- `docs:` — Documentation changes
- `chore:` — Maintenance tasks
- `ci:` — CI/CD changes
