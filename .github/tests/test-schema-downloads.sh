#!/usr/bin/env bash
# Prove the schema check with the real v8r. The two SHA-pinned MegaLinter steps
# earlier in this job load both scan images.
set -euo pipefail

tests=$(cd "$(dirname "$0")/schema-downloads" && pwd)
wrapper=/github/runner_temp/retry-schema-downloads/v8r-with-retry
test "${JSON_V8R_CLI_EXECUTABLE:?}" = "$wrapper"
test "${YAML_V8R_CLI_EXECUTABLE:?}" = "$wrapper"

run() {
  local flavor=$1 command=$2
  shift 2
  docker run --rm --platform linux/amd64 --pull never --network none \
    -v "$tests:/tests:ro" \
    -v "$RUNNER_TEMP/retry-schema-downloads:/github/runner_temp/retry-schema-downloads:ro" \
    --entrypoint "$command" "ghcr.io/oxsecurity/megalinter-$flavor:v10.2.0" "$@"
}

# Both images ship the same v8r, so testing it in one of them is enough.
version=$(run go "$wrapper" --version)
test -n "$version"
test "$version" = "$(run cupcake "$wrapper" --version)"
run go bash /tests/cases.sh /tests "$wrapper"
