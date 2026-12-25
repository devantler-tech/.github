#!/usr/bin/env bash
# The shared Tidy job runs `go mod tidy` again only when a module download failed in
# transit (devantler-tech/.github#1248). Pin that wiring, then drive the real script;
# only the `go` process is a fixture. test-go-maintenance-findings.sh runs it with real Go.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
action="${1:-$root/.github/actions/tidy-go-module/action.yaml}"
workflow="${2:-$root/.github/workflows/validate-go-project.yaml}"
readonly_workflow="$root/.github/workflows/validate-go-project-readonly.yaml"
fail() {
  echo "FAIL: $*" >&2
  exit 1
}

action_wiring="$(
  cat <<'JQ'
  .runs.steps[0] as $tidy |
  .runs.using == "composite" and (.runs.steps | length == 1) and
  $tidy.shell == "bash" and
  $tidy["working-directory"] == "${{ github.workspace }}" and
  $tidy.run == "bash \"$ACTION_PATH/tidy.sh\" \"$MODULE_DIR\"" and
  $tidy.env.ACTION_PATH == "${{ github.action_path }}" and
  $tidy.env.MODULE_DIR == "${{ inputs.module-directory }}" and
  $tidy.env.TIDY_MAX_ATTEMPTS == "3" and
  $tidy.env.TIDY_BASE_DELAY == "5" and
  ($tidy["continue-on-error"] // false) == false and
  ($tidy.if // null) == null and
  .inputs["module-directory"].required == true
JQ
)"
workflow_wiring="$(
  cat <<'JQ'
  .jobs.tidy.steps as $steps |
  ($steps | map(.id // .name)) as $order |
  ($steps | map(select(.id == "tidy-go-module"))) as $tidy |
  ($tidy | length == 1) and
  $tidy[0].uses == "$/.github/actions/tidy-go-module" and
  $tidy[0].with == {"module-directory": "${{ needs.changes.outputs.module-directory }}"} and
  ($tidy[0]["continue-on-error"] // false) == false and
  ($tidy[0].if // null) == null and
  ($order | index("download-go-modules")) < ($order | index("tidy-go-module")) and
  ($order | index("tidy-go-module")) < ($order | index("fixes")) and
  ($steps | all((.run // "") | contains("go mod tidy") | not))
JQ
)"
yq -o=json . "$action" | jq -e "$action_wiring" >/dev/null ||
  fail 'the action must run one unconditional tidy with at most 3 attempts'
for file in "$workflow" "$readonly_workflow"; do
  yq -o=json . "$file" | jq -e "$workflow_wiring" >/dev/null ||
    fail "$file: the Tidy job must tidy once, through the action, before it reads the changes"
done
echo 'PASS: the Tidy job runs the bounded tidy and cannot skip it'

if (($# > 0)); then exit 0; fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
blocks() { # blocks <label> <action|workflow> <mutation>
  local label="$1" out
  cp "$action" "$work/action.yaml"
  cp "$workflow" "$work/workflow.yaml"
  yq -i "$3" "$work/$2.yaml"
  if out="$(bash "$0" "$work/action.yaml" "$work/workflow.yaml" 2>&1)"; then
    fail "$label: accepted broken wiring"
  fi
  [[ "$out" == FAIL:* ]] || fail "$label: wrong refusal: $out"
  echo "PASS: rejects $label"
}
blocks 'a missing tidy' action '.runs.steps = []'
blocks 'more attempts' action '.runs.steps[0].env.TIDY_MAX_ATTEMPTS = "9"'
blocks 'a tidy that cannot fail the job' action '.runs.steps[0]["continue-on-error"] = true'
blocks 'a skippable tidy' workflow '(.jobs.tidy.steps[] | select(.id == "tidy-go-module") | .if) = "false"'
blocks 'a job that ignores a failed tidy' workflow \
  '(.jobs.tidy.steps[] | select(.id == "tidy-go-module") | ."continue-on-error") = true'
blocks 'a direct tidy without the retry' workflow \
  '.jobs.tidy.steps |= map(select(.id != "tidy-go-module")) + [{"run": "go mod tidy"}]'

# The fixture `go` fails the first FAILURES calls with FAILURE_TEXT, then succeeds.
script="$root/.github/actions/tidy-go-module/tidy.sh"
mkdir -p "$work/bin" "$work/module with spaces"
cat >"$work/bin/go" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s|%s\n' "$PWD" "$*" >>"$CALLS"
if (($(wc -l <"$CALLS") <= FAILURES)); then
  printf '%s\n' "$FAILURE_TEXT" >&2
  exit 7
fi
SH
chmod +x "$work/bin/go"
export PATH="$work/bin:$PATH" CALLS="$work/calls" TIDY_BASE_DELAY=0
TIDY_MAX_ATTEMPTS="$(yq -r '.runs.steps[0].env.TIDY_MAX_ATTEMPTS' "$action")"
export TIDY_MAX_ATTEMPTS
module="$(cd "$work/module with spaces" && pwd -P)"
run() { # run <label> <failures> <failure-text> <want-exit> <want-calls>
  local label="$1" rc=0 out calls logged
  : >"$CALLS"
  out="$(cd "$work" && FAILURES="$2" FAILURE_TEXT="$3" bash "$script" "module with spaces" 2>&1)" || rc=$?
  calls="$(wc -l <"$CALLS")"
  if [[ "$rc" != "$4" ]] || ((calls != $5)); then
    fail "$label: wanted exit $4 after $5 runs; got exit $rc after $calls runs: $out"
  fi
  # Every failed attempt keeps its own error in the log.
  logged="$(grep -cF -- "$3" <<<"$out" || true)"
  ((logged == ($2 < $5 ? $2 : $5))) || fail "$label: $logged errors in the log: $out"
  if grep -vqE "^(/private)?${module#/private}\|mod tidy\$" "$CALLS"; then
    fail "$label: Go ran outside the module or with other arguments: $(cat "$CALLS")"
  fi
  echo "PASS: $label"
}
get='go: example.com/m@v1.0.0: Get "https://proxy.golang.org/example.com/m/@v/v1.0.0.zip"'
read='go: example.com/m@v1.0.0: reading https://proxy.golang.org/example.com/m/@v/v1.0.0.mod'
run 'a tidy that works runs once' 0 'unused' 0 1
for text in \
  "net/http: TLS handshake timeout" "local error: tls: bad record MAC" \
  "read tcp 10.0.0.2:4->142.250.1.1:443: read: connection reset by peer" \
  "dial tcp 142.250.1.1:443: connect: connection refused" "dial tcp 142.250.1.1:443: connect: connection timed out" \
  "dial tcp 142.250.1.1:443: connect: network is unreachable" "dial tcp 142.250.1.1:443: connect: no route to host" \
  "write: broken pipe" "lookup proxy.golang.org: Temporary failure in name resolution" \
  "lookup proxy.golang.org on 127.0.0.53:53: server misbehaving" "http: server closed idle connection" \
  "unexpected EOF" "EOF" "stream error: stream ID 1; INTERNAL_ERROR; received from peer" \
  "http2: client connection lost" "net/http: request canceled (Client.Timeout exceeded while awaiting headers)" \
  "context deadline exceeded" "dial tcp 142.250.1.1:443: i/o timeout"; do
  run "retried: $text" 2 "$get: $text" 0 3
done
for status in "429 Too Many Requests" "500 Internal Server Error" "502 Bad Gateway" "503 Service Unavailable" "504 Gateway Timeout"; do
  run "retried: $status" 1 "$read: $status" 0 2
done
run 'an unreachable proxy fails after 3 attempts with its own exit status' 9 "$get: i/o timeout" 7 3
run 'a checksum mismatch fails at once' 9 'verifying example.com/m@v1.0.0: checksum mismatch' 7 1
run 'a missing version fails at once' 9 "$read: 404 Not Found" 7 1
run 'an unknown revision fails at once' 9 'go: example.com/m@v9.9.9: invalid version: unknown revision v9.9.9' 7 1
run 'invalid module input fails at once' 9 'go: errors parsing go.mod: go.mod:3: unknown directive: nonsense' 7 1
run 'an unfinished string in go.mod fails at once' 9 'go: errors parsing go.mod: go.mod:1:8: unexpected EOF in string' 7 1
run 'an unfinished string in a dependency fails at once' 9 "$get: parsing go.mod: go.mod:1:8: unexpected EOF in string" 7 1
run 'a checksum mismatch beside a transport error fails at once' 9 \
  "$get: i/o timeout; verifying example.com/n@v1.0.0: checksum mismatch" 7 1
echo 'PASS: only a lost download runs go mod tidy again'
