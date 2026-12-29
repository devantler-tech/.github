#!/usr/bin/env bash
# Exercise the production wrapper with both scanner images loaded by the fixture job.
set -euo pipefail

wrapper=/github/runner_temp/strict-megalinter/jscpd-zero
test "${COPYPASTE_JSCPD_CLI_EXECUTABLE:?}" = "$wrapper"
test -x "$RUNNER_TEMP/strict-megalinter/jscpd-zero"
scratch=$(mktemp -d "$RUNNER_TEMP/jscpd-verdict.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT

mkdir "$scratch/clean" "$scratch/clones" "$scratch/reports"
cat >"$scratch/clean/first.sh" <<'BASH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' 'one' 'two' 'three' 'four'
printf '%s\n' 'calm' 'steadfast' 'loyal' 'bold'
printf '%s\n' 'alpha' 'bravo' 'charlie' 'delta'
printf '%s\n' 'green' 'red' 'yellow' 'violet'
printf '%s\n' 'top' 'left' 'bottom' 'right'
printf '%s\n' 'win' 'draw' 'lose' 'play'
printf '%s\n' 'autumn' 'winter' 'spring' 'summer'
printf '%s\n' 'everyday' 'monday' 'thursday' 'saturday'
printf '%s\n' 'brass' 'leather' 'gold' 'steel'
printf '%s\n' 'reliable' 'consistent' 'accurate' 'legible'
printf '%s\n' 'seagull' 'eagle' 'falcon' 'heron'
BASH
printf '%s\n' '{"threshold":100,"ignore":["**/*.json"]}' >"$scratch/clean/.jscpd.json"
cp "$scratch/clean/.jscpd.json" "$scratch/clones/.jscpd.json"
cp "$scratch/clean/first.sh" "$scratch/clones/first.sh"
cp "$scratch/clean/first.sh" "$scratch/clones/second.sh"

# The verdict goes to standard error. In one file with the rest, another line can land inside it.
scan() {
  local scenario="$1" fixture="$2" executable="$3"
  mkdir "$scratch/reports/$scenario"
  docker run --rm --platform linux/amd64 --pull never --network none \
    -v "$scratch/$fixture:/workspace:ro" \
    -v "$scratch/reports/$scenario:/reports" \
    -v "$RUNNER_TEMP/strict-megalinter:/github/runner_temp/strict-megalinter:ro" \
    -w /workspace --entrypoint "$executable" "$image" \
    --config /workspace/.jscpd.json --reporters json,silent --output /reports -at100 . \
    >"$scratch/$scenario.log" 2>"$scratch/$scenario.err"
}

for flavor in cupcake go; do
  # The two SHA-pinned MegaLinter action steps earlier in this job load these images.
  image=$(docker image inspect "ghcr.io/oxsecurity/megalinter-$flavor:v10.2.0" --format '{{.Id}}')
  scan "$flavor-clean" clean "$wrapper" || {
    cat "$scratch/$flavor-clean".{log,err} >&2
    exit 1
  }
  jq -e '.statistics.total | .sources == 1 and .clones == 0' \
    "$scratch/reports/$flavor-clean/jscpd-report.json" >/dev/null

  scan "$flavor-permissive" clones jscpd || {
    cat "$scratch/$flavor-permissive".{log,err} >&2
    exit 1
  }
  jq -e '.statistics.total | .sources == 2 and .clones > 0' \
    "$scratch/reports/$flavor-permissive/jscpd-report.json" >/dev/null

  result=0
  scan "$flavor-strict" clones "$wrapper" || result=$?
  test "$result" = 1 || {
    cat "$scratch/$flavor-strict".{log,err} >&2
    exit 1
  }
  grep -F 'over threshold (0.0%)' "$scratch/$flavor-strict.err"
  jq -e --slurpfile permissive "$scratch/reports/$flavor-permissive/jscpd-report.json" '
    .statistics.total.sources == 2 and
    .statistics.total.clones == $permissive[0].statistics.total.clones and
    all(.duplicates[]; .firstFile.name | startswith("/workspace/")) and
    .duplicates == $permissive[0].duplicates
  ' "$scratch/reports/$flavor-strict/jscpd-report.json" >/dev/null
done
