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
[ "$status" = 0 ] || exit "$status"

# MegaLinter hides what a passing check prints. So a link that nobody could check must still
# pass here, and the step after the scan must show it.
run="$tests/run"
mkdir -p "$run/tolerate-unavailable-sites" "$tests/workspace"
cp "$RUNNER_TEMP/tolerate-unavailable-sites/lychee" "$run/tolerate-unavailable-sites/lychee"
chmod 0755 "$run" "$run/tolerate-unavailable-sites" "$tests/workspace"
printf '# Links\n\n<http://127.0.0.1:1/100%%25/page>\n' >"$tests/workspace/links.md"
if ! docker run --rm --platform linux/amd64 --pull never --network none \
  -e ENABLE_LINTERS=SPELL_LYCHEE -e SPELL_LYCHEE_CLI_EXECUTABLE="$wrapper" \
  -e VALIDATE_ALL_CODEBASE=true -e REPORT_OUTPUT_FOLDER=none \
  -v "$tests/workspace:/tmp/lint" -v "$run:/github/runner_temp" \
  ghcr.io/oxsecurity/megalinter-cupcake:v10.2.0 >"$tests/scan.log" 2>&1; then
  cat "$tests/scan.log"
  echo 'FAIL: a site that does not answer failed the scan' >&2
  exit 1
fi
yq -er '.runs.steps[0].run' "$root/.github/actions/show-unchecked-links/action.yaml" >"$tests/show.sh"
RUNNER_TEMP="$run" bash -euo pipefail "$tests/show.sh" >"$tests/shown.log"
if ! grep -Fq '::warning title=Links not checked::Nobody could check these links (1),' "$tests/shown.log" ||
  ! grep -Fq 'http://127.0.0.1:1/100%2525/page' "$tests/shown.log" ||
  ! grep -Fq -- '- Link not checked: "http://127.0.0.1:1/100%25/page"' "$tests/shown.log"; then
  cat "$tests/scan.log" "$tests/shown.log"
  echo 'FAIL: the link that was not checked is not shown' >&2
  exit 1
fi

# Many links stay one short warning, and a line cannot start a workflow command.
seq 1 25 | sed 's/^/::error::link ##[error]##[error]/' >"$run/unchecked"
mv -f "$run/unchecked" "$run/tolerate-unavailable-sites/unchecked-links" 2>/dev/null ||
  sudo mv -f "$run/unchecked" "$run/tolerate-unavailable-sites/unchecked-links"
RUNNER_TEMP="$run" bash -euo pipefail "$tests/show.sh" >"$tests/shown.log"
test "$(grep -c '^::' "$tests/shown.log")" = 1
test "$(grep -o '%0A::error::link' "$tests/shown.log" | wc -l | tr -d ' ')" = 20
test "$(grep -c '^- ::error::link' "$tests/shown.log")" = 25
if grep -F '##[' "$tests/shown.log"; then
  echo 'FAIL: a link can start a workflow command' >&2
  exit 1
fi

# Nothing to show gives no warning.
RUNNER_TEMP="$tests/workspace" bash -euo pipefail "$tests/show.sh" >"$tests/shown.log"
test ! -s "$tests/shown.log"
echo 'Links that nobody could check pass the scan and are shown.'
