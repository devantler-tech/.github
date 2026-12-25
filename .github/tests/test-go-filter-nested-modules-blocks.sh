#!/usr/bin/env bash
# Failing-input counterpart to test-go-filter-nested-modules.sh, per the repo convention
# that a gating self-test carries BOTH a passes-on-good-input and a blocks-on-bad-input
# test (AGENTS.md, "Failure-mode coverage for gating workflows").
#
# Contract: validate-go-project.yaml `go` path-filter covers nested modules
# (actions#1133). Root-only go.mod/go.sum/.golangci.yml|.yaml miss nested
# modules while **/*.go is already recursive. This counterpart proves the
# dedicated guard still bites when any required recursive glob is omitted.
set -euo pipefail

guard="${1:-.github/tests/test-go-filter-nested-modules.sh}"
fixtures="$(mktemp -d "${TMPDIR:-/tmp}/go-filter-nested-modules-blocks.XXXXXX")"
trap 'rm -rf "$fixtures"' EXIT

status=0

write_fixture() {
  local name="$1"
  local go_globs="$2"
  cat >"$fixtures/$name" <<EOF
jobs:
  changes:
    steps:
      - id: filter
        with:
          filters: |
            go:
${go_globs}
            govulncheck:
              - '.govulncheck-allow.txt'
              - '**/.govulncheck-allow.txt'
EOF
}

all_go_globs="              - '**/*.go'
              - 'go.mod'
              - 'go.sum'
              - '.golangci.yml'
              - '.golangci.yaml'
              - '**/go.mod'
              - '**/go.sum'
              - '**/.golangci.yml'
              - '**/.golangci.yaml'"

write_fixture good.yaml "$all_go_globs"

write_fixture missing-nested-gomod.yaml "              - '**/*.go'
              - 'go.mod'
              - 'go.sum'
              - '.golangci.yml'
              - '.golangci.yaml'
              - '**/go.sum'
              - '**/.golangci.yml'
              - '**/.golangci.yaml'"

write_fixture missing-nested-gosum.yaml "              - '**/*.go'
              - 'go.mod'
              - 'go.sum'
              - '.golangci.yml'
              - '.golangci.yaml'
              - '**/go.mod'
              - '**/.golangci.yml'
              - '**/.golangci.yaml'"

write_fixture missing-nested-golangci-yml.yaml "              - '**/*.go'
              - 'go.mod'
              - 'go.sum'
              - '.golangci.yml'
              - '.golangci.yaml'
              - '**/go.mod'
              - '**/go.sum'
              - '**/.golangci.yaml'"

write_fixture missing-nested-golangci-yaml.yaml "              - '**/*.go'
              - 'go.mod'
              - 'go.sum'
              - '.golangci.yml'
              - '.golangci.yaml'
              - '**/go.mod'
              - '**/go.sum'
              - '**/.golangci.yml'"

# shellcheck source=.github/tests/guard-fixture-checks.sh
source "$(dirname "$0")/guard-fixture-checks.sh"

check missing-nested-gomod.yaml "go filter missing '**/go.mod'"
check missing-nested-gosum.yaml "go filter missing '**/go.sum'"
check missing-nested-golangci-yml.yaml "go filter missing '**/.golangci.yml'"
check missing-nested-golangci-yaml.yaml "go filter missing '**/.golangci.yaml'"

passes "the good fixture" "$fixtures/good.yaml"
passes "the real workflow" ".github/workflows/validate-go-project.yaml"

if [[ "$status" -eq 0 ]]; then
  echo "go nested-module filter guard blocks every bad-input fixture and accepts both controls ✅"
fi

exit "$status"
