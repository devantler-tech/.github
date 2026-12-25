# Setup KSail CLI

Install the [KSail](https://github.com/devantler-tech/ksail) CLI in a GitHub Actions job.

The action downloads the release archive for the runner and compares it with the checksum published
in the same release. If they differ, the step fails and nothing is installed. Downloads are retried
a few times, so a brief network error does not fail the job.

Supported runners are Linux (X64 and ARM64) and macOS (ARM64).

## Usage

```yaml
steps:
  - name: Setup KSail CLI
    uses: devantler-tech/.github/actions/setup-ksail-cli@<full-commit-sha> # vX.Y.Z
    with:
      # renovate: datasource=github-releases depName=devantler-tech/ksail extractVersion=^v(?<version>.+)$
      version: "7.224.0"
```

The comment lets Renovate update the version, if your Renovate configuration reads such comments.

## Inputs

| Name      | Description                                                 | Default               |
|-----------|-------------------------------------------------------------|-----------------------|
| `version` | KSail version to install. `latest` installs the newest one. | `latest`              |
| `token`   | Token used to download the public release.                  | `${{ github.token }}` |
