# Set up container builder

Set up QEMU and install Docker Buildx on a Linux runner for multi-platform container builds.

## Inputs

| Name             | Description                                                             | Required | Default |
|------------------|-------------------------------------------------------------------------|----------|---------|
| `buildx-version` | Exact Docker Buildx version to install                                  | Yes      |         |
| `cache-binary`   | Use `true` to cache the binary in CI or `false` to install a fresh copy | Yes      |         |

## Usage

### Package publishing

Replace the commit and version placeholders with an immutable catalogue release.

```yaml
steps:
  - uses: devantler-tech/.github/actions/setup-container-builder@<full-commit-sha> # vX.Y.Z
    with:
      buildx-version: "<buildx-version>"
      cache-binary: "false"
```
