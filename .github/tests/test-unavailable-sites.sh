#!/usr/bin/env bash
# Prove the link check with the real Lychee in both MegaLinter images. The two
# SHA-pinned MegaLinter steps earlier in this job load them.
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
wrapper=/github/runner_temp/tolerate-unavailable-sites/lychee
test "${SPELL_LYCHEE_CLI_EXECUTABLE:?}" = "$wrapper"

tests=$(mktemp -d "$RUNNER_TEMP/unavailable-sites.XXXXXX")
trap 'rm -rf -- "$tests"' EXIT
chmod 0755 "$tests"
CGO_ENABLED=0 GOWORK=off GOFLAGS='' \
  go test -C "$root/.github/actions/tolerate-unavailable-sites" -c -o "$tests/cases" .

# The images are independent of each other, so test them at the same time.
pids=()
for flavor in cupcake go; do
  docker run --rm --platform linux/amd64 --pull never --network none \
    -e REQUIRE_LYCHEE=1 -v "$tests:/tests:ro" \
    -v "$RUNNER_TEMP/tolerate-unavailable-sites:/github/runner_temp/tolerate-unavailable-sites:ro" \
    --entrypoint bash "ghcr.io/oxsecurity/megalinter-$flavor:v10.2.0" -euc '
      test "$("$1" --version)" = "$(lychee --version)"
      # A repository can put the wrapper first on its PATH. It must not start itself.
      test "$(PATH="${1%/*}:$PATH" lychee --version)" = "$(lychee --version)"
      /tests/cases -test.v' bash "$wrapper" >"$tests/$flavor.log" 2>&1 &
  pids+=("$!")
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
cat "$tests/cupcake.log" "$tests/go.log"
exit "$status"
