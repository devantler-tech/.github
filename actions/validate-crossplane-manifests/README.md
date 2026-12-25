# Validate Crossplane manifests

Check rendered manifests against the schemas of the Crossplane providers your cluster runs.

A misspelled field renders without an error, merges, and is first rejected by the cluster.
This action reports it on the pull request. It runs the official
`crossplane resource validate` command and needs no cluster and no cloud credentials.

## Inputs

| Name               | Description                                                                             | Required | Default                                           |
|--------------------|-----------------------------------------------------------------------------------------|----------|---------------------------------------------------|
| `manifests`        | Rendered manifests file, relative to `GITHUB_WORKSPACE` or absolute.                    | Yes      | None                                              |
| `schemas`          | Newline-separated schema sources: local files or `https://` addresses.                  | Yes      | None                                              |
| `crossplane-image` | Crossplane image that supplies the built-in schemas. Use the version your cluster runs. | No       | `xpkg.crossplane.io/crossplane/crossplane:v2.4.3` |

A schema source is YAML with at least one of these:

- a `Provider` that names an exact version, optionally with a digest;
- a `CustomResourceDefinition` or a `CompositeResourceDefinition`.

Other documents in the same file are ignored. A `Configuration` is one of them: list the providers and
definitions it installs instead, so that each has an exact version.

If a provider depends on other packages, the Crossplane tool reads the newest version that the
provider allows for them, which can differ from the version in your cluster.

## Outputs

| Name        | Description                                                  |
|-------------|--------------------------------------------------------------|
| `validated` | `true` after every resource passed; empty when unsuccessful. |

## Usage

### Check against the provider file in the same repository

```yaml
permissions:
  contents: read

steps:
  - uses: actions/checkout@<full-commit-sha> # vX.Y.Z
    with:
      persist-credentials: false
  - run: kubectl kustomize deploy > manifests.yaml
  - uses: devantler-tech/.github/actions/validate-crossplane-manifests@<full-commit-sha> # vX.Y.Z
    with:
      manifests: manifests.yaml
      schemas: crossplane/provider.yaml
```

### Check against the versions another repository deploys

Point `schemas` at the files your cluster is built from. A provider upgrade there is then used
here without a second pin.

```yaml
steps:
  - uses: devantler-tech/.github/actions/validate-crossplane-manifests@<full-commit-sha> # vX.Y.Z
    with:
      manifests: manifests.yaml
      schemas: |
        https://raw.githubusercontent.com/example/platform/main/crossplane/provider.yaml
        https://raw.githubusercontent.com/example/platform/main/crds/dnsendpoints.yaml
```

## What fails

- An unknown field, a wrong type or a missing required field.
- A kind that no schema source covers. It is never skipped.
- A source that cannot be read, declares no schema, or uses plain `http://`.
- A package without an exact version, such as `latest`.
- Manifests that hold no resources, or that wrap them in a `List`. Give each resource its own document.

Exit code `1` means a resource is wrong. Exit code `2` means nothing was checked, because an
input, a source or a download was unusable.

## Requirements

Linux runners on x64 or Arm64, and macOS on Apple silicon, with `yq` version 4, which GitHub's
hosted runners include. The action downloads a pinned Crossplane tool and checks its checksum.
Private registries need a `docker login` earlier in the job.
