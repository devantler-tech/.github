# Prepare Read-Only Workspace

Start runner auditing and check out the workflow revision without persisting Git credentials.

## Usage

Run this action as the first step of a GitHub-hosted job. Give the job the permissions its later steps need. The checkout needs `contents: read`.

```yaml
permissions:
  contents: read
steps:
  - uses: devantler-tech/.github/actions/prepare-read-only-workspace@<full-commit-sha> # vX.Y.Z
  - run: make test
```

The action takes no inputs. Harden Runner uses audit mode and checkout uses the revision selected by the workflow event.
