#!/usr/bin/env bash
# The Go validation workflow's catalogue CI projection must be production with only these changes:
# its display name, its org-required pull_request and merge_group triggers removed, each of the
# three signed-fix jobs calling this commit's broker-free signer projection without production's
# id-token grant, and every other job holding only production's harden-runner step, one refusing step
# and empty outputs. Production's signed-fix jobs ask for id-token: write because the signer they call
# reaches the GitHub token broker; pull-request CI may not grant that (test-ci-idtoken-boundary.sh),
# and GitHub refuses a call whose caller grants less than a called job asks for, even when the job
# never runs. So catalogue CI calls the projection for its interface alone. It can never reach the
# broker, and it holds none of production's steps that check out and run the caller's code.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
production="${1:-$root/.github/workflows/validate-go-project.yaml}"
projection="${2:-$root/.github/workflows/validate-go-project-ci.yaml}"
ci="${3:-$root/.github/workflows/ci.yaml}"
signers='["apply-tidy-fixes","apply-golangci-lint-fixes","apply-fixes"]'
inert='[{"name":"Refuse to run the interface copy","run":"echo \"::error::This copy proves the interface only; no job may run.\" && exit 1"}]'
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
yq -o=json '.' "$production" >"$work/production.json"
yq -o=json '.' "$projection" >"$work/projection.json"
yq -o=json '.' "$ci" >"$work/ci.json"
check() {
  # Both sides drop exactly what the projection may change, so any other difference is behaviour.
  # shellcheck disable=SC2016 # $s and $j are jq variables, not shell variables.
  local normalize='del(.name, .on.pull_request, .on.merge_group) |
    reduce $s[] as $j (.; del(.jobs[$j].uses, .jobs[$j].permissions["id-token"])) |
    .jobs |= map_values(del(.steps) | if has("outputs") then .outputs |= map_values("") else . end)'
  jq -S --argjson s "$signers" "$normalize" "$1" >"$work/expected.json"
  jq -S --argjson s "$signers" "$normalize" "$2" >"$work/actual.json"
  cmp -s "$work/expected.json" "$work/actual.json" ||
    {
      echo 'the Go validation projection changed production behaviour; regenerate it'
      return 1
    }
  jq -e --argjson s "$signers" '. as $w |
    ([.jobs | to_entries[] | select(.value | has("uses")) | .key] | sort) == ($s | sort) and
    all($s[]; $w.jobs[.] |
      ((.uses // "") | test("^devantler-tech/\\.github/\\.github/workflows/apply-signed-fixes\\.yaml@[0-9a-f]{40}$")) and
      .permissions == {"contents":"read","id-token":"write"})' "$1" >/dev/null ||
    {
      echo 'the production signed-fix jobs must call the pinned signer and ask for exactly contents read and id-token'
      return 1
    }
  jq -e --slurpfile p "$1" --argjson s "$signers" '. as $w |
    .name == ($p[0].name + " (Broker-free CI)") and
    ((.on | has("pull_request") or has("merge_group")) | not) and
    ([.. | objects | select(has("id-token"))] | length) == 0 and
    all($s[]; $w.jobs[.].uses == "$/.github/workflows/apply-signed-fixes-ci.yaml")' "$2" >/dev/null ||
    {
      echo 'the Go validation projection must keep its own name, hold no id-token grant or org-required trigger, and call only the broker-free signer'
      return 1
    }
  jq -e --slurpfile p "$1" --argjson inert "$inert" 'all(.jobs | to_entries[];
      if ($p[0].jobs[.key] // {} | has("steps"))
      then ($p[0].jobs[.key].steps[0] as $first |
        ($first.uses // "" | test("^step-security/harden-runner@[0-9a-f]{40}$")) and
        $first.with == {"egress-policy":"audit"} and .value.steps == [$first] + $inert) and all(.value.outputs // {} | .[]; . == "")
      else (.value | has("steps") | not) end)' "$2" >/dev/null ||
    {
      echo 'every Go validation projection job with steps must hold only the harden-runner step, the refusing step and empty outputs'
      return 1
    }
  jq -e '[.jobs | to_entries[] | select((.value.uses // "") | test("/\\.github/workflows/validate-go-project(-ci)?\\.yaml"))] |
    (map(.key) | sort) == ["test-validate-go-project-interface"] and
    all(.[]; .value.uses == "$/.github/workflows/validate-go-project-ci.yaml" and (.value.permissions // {} | has("id-token") | not))' "$3" >/dev/null ||
    {
      echo 'catalogue CI must call the Go validation workflow only through its broker-free projection'
      return 1
    }
}
result="$(check "$work/production.json" "$work/projection.json" "$work/ci.json")" || fail "$result"
bash "$root/.github/scripts/generate-validate-go-project-ci.sh" "$production" "$work/generated.yaml"
cmp -s <(yq -o=json '.' "$work/generated.yaml" | jq -S '.') <(jq -S '.' "$work/projection.json") || fail 'the Go validation projection is stale; regenerate it'
count=0
while IFS=$'\t' read -r scope mutation diagnostic; do
  for f in production projection ci; do cp "$work/$f.json" "$work/m-$f.json"; done
  jq "$mutation" "$work/$scope.json" >"$work/m-$scope.json"
  jq -e --slurp '.[0] != .[1]' "$work/$scope.json" "$work/m-$scope.json" >/dev/null || fail "mutation changed nothing: $mutation"
  if result="$(check "$work/m-production.json" "$work/m-projection.json" "$work/m-ci.json")"; then fail "accepted: $mutation"; fi
  grep -qF "$diagnostic" <<<"$result" || fail "wrong reason for $mutation: $result"
  count=$((count + 1))
done <<'CASES'
projection	.jobs["apply-fixes"].permissions["id-token"]="write"	hold no id-token grant
projection	.jobs.test.permissions["id-token"]="write"	changed production behaviour
projection	.on.pull_request=null	org-required trigger
projection	.on.merge_group=null	org-required trigger
projection	.name="✅ Validate Go Project"	keep its own name
projection	.jobs["apply-tidy-fixes"].uses="$/.github/workflows/apply-signed-fixes.yaml"	call only the broker-free signer
projection	.jobs["apply-fixes"].uses="devantler-tech/.github/.github/workflows/apply-signed-fixes-ci.yaml@67d215de27b4dd1dc69cdab6903bda6b56326c41"	call only the broker-free signer
projection	.jobs["apply-golangci-lint-fixes"].with["fixes-created"]=true	changed production behaviour
projection	.jobs["apply-fixes"].secrets={"APP_PRIVATE_KEY":"${{ secrets.APP_PRIVATE_KEY }}"}	changed production behaviour
projection	.jobs.lint.permissions.contents="write"	changed production behaviour
projection	.jobs.extra={uses:"$/.github/workflows/apply-signed-fixes-ci.yaml"}	changed production behaviour
projection	.jobs.test.steps+=[{uses:"actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"}]	the refusing step
projection	del(.jobs.tidy.steps[0])	the refusing step
projection	.jobs.tidy.steps|=reverse	the refusing step
projection	.jobs.tidy.steps[0].with["egress-policy"]="block"	the refusing step
production	del(.jobs.tidy.steps[0])	the refusing step
projection	.jobs.build.steps=[]	the refusing step
projection	del(.jobs.lint.steps)	the refusing step
projection	.jobs.deadcode.steps[1].run="true"	the refusing step
projection	.jobs.changes.outputs.go="true"	the refusing step
projection	.jobs["apply-fixes"].steps=[]	the refusing step
projection	del(.jobs.changes.outputs.go)	changed production behaviour
projection	del(.jobs.changes.if)	changed production behaviour
production	.jobs["apply-fixes"].permissions.contents="write"	changed production behaviour
production	del(.jobs["apply-tidy-fixes"].permissions["id-token"])	exactly contents read and id-token
production	.jobs["apply-golangci-lint-fixes"].uses="devantler-tech/.github/.github/workflows/apply-signed-fixes.yaml@main"	call the pinned signer
production	.jobs["apply-fixes"].uses="$/.github/workflows/apply-signed-fixes.yaml"	call the pinned signer
ci	.jobs["test-validate-go-project-interface"].uses="$/.github/workflows/validate-go-project.yaml"	only through its broker-free projection
ci	.jobs["test-validate-go-project-interface"].permissions["id-token"]="write"	only through its broker-free projection
ci	.jobs.extra={uses:"$/.github/workflows/validate-go-project-ci.yaml"}	only through its broker-free projection
ci	.jobs.extra={uses:"./.github/workflows/validate-go-project.yaml"}	only through its broker-free projection
ci	.jobs.extra={uses:"devantler-tech/.github/.github/workflows/validate-go-project.yaml@67d215de27b4dd1dc69cdab6903bda6b56326c41"}	only through its broker-free projection
CASES
echo "PASS: the Go validation CI projection is production's interface without its broker grant, required triggers or steps, and $count regressions are refused"
