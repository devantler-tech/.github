#!/usr/bin/env bash
# Exercise the read-only workflow boundary and the native HTTP inspector.
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
workflow="${1:-$root/.github/workflows/inspect-release-recovery.yaml}"
ci="${2:-$root/.github/workflows/ci.yaml}"
work="$(mktemp -d)"
work="$(CDPATH='' cd -- "$work" && pwd -P)"
trap 'rm -rf "$work"' EXIT
fail() { printf 'release inspection: %s\n' "$1" >&2; exit 1; }
[[ -f "$workflow" ]] || fail 'read-only workflow is missing'
# Collect, keyed by identity, every broker trust policy in $1 that could admit the workflow ref $3:
# one whose name or content matches $2, one whose job_workflow_ref (anchored, as the broker matches
# it) admits $3, or one with no job_workflow_ref at all. A policy whose one issuer is the platform
# cluster is judged by its name and content alone, since that issuer never signs a workflow token. The
# broker reads <identity>.sts.yaml for any identity, dot-prefixed ones included.
collect_policies() {
  local policy found=()
  shopt -s nullglob dotglob
  found=("$1"/*.sts.yaml)
  shopt -u nullglob dotglob
  ((${#found[@]} > 0)) || fail "no broker trust policies found in $1"
  for policy in "${found[@]}"; do
    yq -o=json -I=0 '.' "$policy" | jq -c --arg identity "$(basename "$policy" .sts.yaml)" '{($identity): .}'
  done | jq -s --arg names "$2" --arg ref "$3" '
    def cluster:
      .issuer == "https://oidc.platform.devantler.tech" and
      (keys as $fields | [
        ["issuer","permissions","subject"],
        ["issuer","permissions","repositories","subject"],
        ["issuer","permissions","repository_ids","subject"]
      ] | any(.[]; . == $fields));
    def admits: (cluster | not) and ((.claim_pattern.job_workflow_ref // null) as $p | $p == null or ($ref | test("^(?:" + $p + ")$")));
    add | with_entries(select((.key + (.value | tostring) | test($names)) or (.value | admits)))'
}
policy_names='inspect-release-recovery|release-recovery-inspect'
policy_ref='devantler-tech/.github/.github/workflows/inspect-release-recovery.yaml@refs/heads/main'
collect_policies "$root/.github/chainguard" "$policy_names" "$policy_ref" > "$work/policies.json"
# The collector must see every policy shape that could admit the inspector, and only those.
mkdir "$work/chainguard-control"
cat > "$work/chainguard-control/.release-recovery-inspect.sts.yaml" <<'YAML'
issuer: https://token.actions.githubusercontent.com
subject: repo:devantler-tech/.github:ref:refs/heads/main
claim_pattern:
  repository_owner_id: "178524219"
  job_workflow_ref: devantler-tech/\.github/\.github/workflows/inspect-release-recovery\.yaml@refs/heads/main
permissions:
  contents: read
YAML
sed 's#inspect-release-recovery\\.yaml#[a-z-]+\\.yaml#' "$work/chainguard-control/.release-recovery-inspect.sts.yaml" > "$work/chainguard-control/generic.sts.yaml"
sed '/job_workflow_ref/d' "$work/chainguard-control/.release-recovery-inspect.sts.yaml" > "$work/chainguard-control/unpinned.sts.yaml"
sed 's#inspect-release-recovery\\.yaml#create-release\\.yaml#' "$work/chainguard-control/.release-recovery-inspect.sts.yaml" > "$work/chainguard-control/other.sts.yaml"
# A policy for the cluster's own tokens cannot admit a workflow. It counts once its name or content
# matches, its issuer is spelled in any other way, or it has any field but these three and the list of
# repositories its token is for: the broker reads field names in any case.
cat > "$work/chainguard-control/cluster.sts.yaml" <<'YAML'
issuer: https://oidc.platform.devantler.tech
subject: system:serviceaccount:example:example
permissions:
  contents: read
YAML
sed 's#:example$#:release-recovery-inspect#' "$work/chainguard-control/cluster.sts.yaml" > "$work/chainguard-control/cluster-named.sts.yaml"
sed 's#^issuer: .*#&/#' "$work/chainguard-control/cluster.sts.yaml" > "$work/chainguard-control/cluster-slash.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; echo 'issuer_pattern: .*'; } > "$work/chainguard-control/cluster-pattern.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; echo 'Issuer_Pattern: .*'; } > "$work/chainguard-control/cluster-case.sts.yaml"
sed '/^issuer:/d' "$work/chainguard-control/cluster.sts.yaml" > "$work/chainguard-control/cluster-none.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; printf 'repositories:\n  - example\n'; } > "$work/chainguard-control/cluster-repositories.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; printf 'Repositories:\n  - example\n'; } > "$work/chainguard-control/cluster-spelled.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; printf 'repository_ids:\n  - 123\n'; } > "$work/chainguard-control/cluster-repository-ids.sts.yaml"
{ cat "$work/chainguard-control/cluster.sts.yaml"; printf 'Repository_Ids:\n  - 123\n'; } > "$work/chainguard-control/cluster-repository-ids-spelled.sts.yaml"
{ cat "$work/chainguard-control/cluster-repositories.sts.yaml"; printf 'repository_ids:\n  - 123\n'; } > "$work/chainguard-control/cluster-two-selectors.sts.yaml"
[[ "$(collect_policies "$work/chainguard-control" "$policy_names" "$policy_ref" | jq -c 'keys')" == '[".release-recovery-inspect","cluster-case","cluster-named","cluster-none","cluster-pattern","cluster-repository-ids-spelled","cluster-slash","cluster-spelled","cluster-two-selectors","generic","unpinned"]' ]] ||
  fail 'the trust policy collector misclassified a policy for the inspector'
yq -o=json '.' "$workflow" > "$work/workflow.json"
yq -o=json '.' "$ci" > "$work/ci.json"
jq -n --slurpfile w "$work/workflow.json" --slurpfile c "$work/ci.json" --slurpfile p "$work/policies.json" '{w:$w[0],c:$c[0],p:$p[0]}' > "$work/bundle.json"
cat > "$work/guard.jq" <<'JQ'
  .w as $w | .c as $c | $w.jobs.inspect as $j | $j.steps as $s |
  def ordinary: .if == null and .["continue-on-error"] == null;
  # The inspector reads only public data, so the job's built-in token is enough: read-only, on this
  # repository alone, and no OIDC token to exchange with the GitHub token broker.
  ($w.permissions == {} and $j.permissions == {actions:"read",contents:"read"} and $j.if == "inputs.enable-inspection" and $j.needs == null and $j["continue-on-error"] == null) and
  ($w | tostring | test("secrets\\.|outputs\\.token|octo-sts|create-github-app-token|id-token") | not) and
  ($w.on | keys) == ["workflow_dispatch"] and
  $w.on.workflow_dispatch.inputs["enable-inspection"].default == false and
  $w.on.workflow_dispatch.inputs["enable-inspection"].type == "boolean" and
  (["repository","tag","source-sha","run-id","run-attempt","producer-ref"] | all(. as $name |
    $w.on.workflow_dispatch.inputs[$name].type == "string" and $w.on.workflow_dispatch.inputs[$name].required == true)) and
  ($s | length == 6 and all(ordinary)) and
  ($s[0].uses | test("^step-security/harden-runner@[a-f0-9]{40}$")) and $s[0].with["egress-policy"] == "audit" and
  $s[1].id == "admit" and
  $s[1].env.REPOSITORY == "${{ inputs.repository }}" and
  $s[1].env.CURRENT_REF == "${{ github.ref }}" and
  $s[1].env.DEFAULT_BRANCH == "${{ github.event.repository.default_branch }}" and
  ($s[1].run | contains("refs/heads/$DEFAULT_BRANCH")) and
  $s[2].id == "source" and
  $s[2].env.CATALOGUE_REPOSITORY == "${{ github.repository }}" and
  $s[2].env.CATALOGUE_SHA == "${{ github.workflow_sha }}" and
  ($s[2].run | contains("[[ \"$CATALOGUE_REPOSITORY\" == devantler-tech/.github && \"$CATALOGUE_SHA\" =~ ^[0-9a-f]{40}$ ]]")) and
  ($s[2].run | contains("env -i PATH=\"$PATH\" curl --disable")) and
  ($s[2].run | contains("https://codeload.github.com/$CATALOGUE_REPOSITORY/tar.gz/$CATALOGUE_SHA")) and
  ($s[3].uses | test("^actions/setup-go@[a-f0-9]{40}$")) and
  $s[3].with.cache == false and
  $s[4].id == "build" and
  $s[4].env == {GOWORK:"off",GOFLAGS:"",GOTOOLCHAIN:"local",CGO_ENABLED:"0"} and
  $s[4].run == "go -C .devantler-tech-inspector/.github/scripts/inspect-release-recovery build -trimpath -o \"$RUNNER_TEMP/inspect-release-recovery\" ." and
  $s[5].id == "diagnosis" and
  $s[5].env == {GH_TOKEN:"${{ github.token }}",REPOSITORY:"${{ inputs.repository }}",TAG:"${{ inputs.tag }}",SOURCE_SHA:"${{ inputs.source-sha }}",RUN_ID:"${{ inputs.run-id }}",RUN_ATTEMPT:"${{ inputs.run-attempt }}",PRODUCER_REF:"${{ inputs.producer-ref }}"} and
  ([$s[] | select(tostring | test("github\\.token")) | .id] == ["diagnosis"]) and
  ($s[5].run | contains("\"$RUNNER_TEMP/inspect-release-recovery\"")) and
  ($s[5].run | contains("--repository \"$REPOSITORY\" --tag \"$TAG\" --source-sha \"$SOURCE_SHA\"")) and
  ($s[5].run | contains("--run-id \"$RUN_ID\" --run-attempt \"$RUN_ATTEMPT\" --producer-ref \"$PRODUCER_REF\"")) and
  ($s[5].run | contains("set -euo pipefail")) and
  # No broker trust policy admits this workflow: its token is the built-in one.
  (.p | length == 0) and
  ($c.jobs | has("test-inspect-release-recovery-disabled") | not) and
  ($c.jobs["ci-required-checks"].needs | index("test-inspect-release-recovery-disabled") == null) and
  ($c.jobs["ci-required-checks"].steps | all((.env.JOB_RESULTS // "") | contains("needs.test-inspect-release-recovery-disabled.result") | not)) and
  ($c.jobs["test-create-release-config"].steps | any(.run == "bash .github/tests/test-inspect-release-recovery.sh" and ordinary)) and
  ($c.jobs["ci-required-checks"].needs | index("test-create-release-config") != null)
JQ
jq -e -f "$work/guard.jq" "$work/bundle.json" >/dev/null || fail 'workflow authority, provenance or required coverage is unsafe'
jq -S . "$work/bundle.json" > "$work/bundle-sorted.json"
# shellcheck disable=SC2016 # Keep GitHub expressions literal in refusal controls.
for mutation in \
  '.w.on.workflow_call={}' \
  '.w.on.workflow_dispatch.inputs["enable-inspection"].default=true' \
  '.w.on.pull_request={}' \
  '.w.jobs.inspect.if=null' \
  '.w.permissions={contents:"read"}' \
  '.w.jobs.inspect.permissions.contents="write"' \
  '.w.jobs.inspect.permissions.actions="write"' \
  '.w.jobs.inspect.permissions["id-token"]="write"' \
  '.w.jobs.inspect.permissions.issues="read"' \
  '.w.jobs.inspect.steps[1].if="false"' \
  '.w.jobs.inspect.steps[2].env.CATALOGUE_SHA="main"' \
  '.w.jobs.inspect.steps[3].with.cache=true' \
  '.w.jobs.inspect.steps[4].env.GOFLAGS="-toolexec=untrusted"' \
  '.w.jobs.inspect.steps[4].env.GH_TOKEN="${{ github.token }}"' \
  '.w.jobs.inspect.steps |= [.[0],.[1],.[2],.[3],.[5],.[4]]' \
  '.w.jobs.inspect.steps[5].env.GH_TOKEN="${{ secrets.APP_PRIVATE_KEY }}"' \
  '.w.jobs.inspect.steps[5].env.GH_TOKEN="${{ steps.read-token.outputs.token }}"' \
  '.w.jobs.inspect.steps |= .[0:5] + [{name:"Obtain token",id:"read-token",uses:"octo-sts/action@f603d3be9d8dd9871a265776e625a27b00effe05",with:{domain:"sts.platform.devantler.tech",scope:"devantler-tech",identity:"release-recovery-inspect"}}] + .[5:]' \
  '.w.on.workflow_dispatch.inputs.repository.required=false' \
  '.p["release-recovery-inspect"]={issuer:"https://token.actions.githubusercontent.com",subject:"repo:devantler-tech/.github:ref:refs/heads/main",claim_pattern:{repository_owner_id:"178524219",job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/inspect-release-recovery\\.yaml@refs/heads/main"},permissions:{actions:"read",contents:"read"}}' \
  '.c.jobs["test-create-release-config"].steps |= map(select(.run != "bash .github/tests/test-inspect-release-recovery.sh"))'; do
  jq -S "$mutation" "$work/bundle.json" > "$work/mutated.json"
  if cmp -s "$work/bundle-sorted.json" "$work/mutated.json"; then fail "mutation changed nothing: $mutation"; fi
  if jq -e -f "$work/guard.jq" "$work/mutated.json" >/dev/null; then fail "accepted mutation: $mutation"; fi
done
# Run the actual admission block with disabled shell expansion of workflow inputs.
yq -r '.jobs.inspect.steps[1].run' "$workflow" > "$work/admit.sh"
CURRENT_REF=refs/heads/main DEFAULT_BRANCH=main REPOSITORY=devantler-tech/platform GITHUB_OUTPUT="$work/output" bash -euo pipefail "$work/admit.sh"
[[ "$(cat "$work/output")" == name=platform ]] || fail 'repository scope was not derived exactly'
for repository in 'other/repository' 'devantler-tech/.' 'devantler-tech/..' 'devantler-tech/../platform' 'devantler-tech/platform,ksail' $'devantler-tech/platform\nksail'; do
  if CURRENT_REF=refs/heads/main DEFAULT_BRANCH=main REPOSITORY="$repository" GITHUB_OUTPUT="$work/refused" bash -euo pipefail "$work/admit.sh" >/dev/null 2>&1; then fail 'unsafe repository admitted'; fi
done
if CURRENT_REF=refs/tags/v1.2.3 DEFAULT_BRANCH=main REPOSITORY=devantler-tech/platform GITHUB_OUTPUT="$work/refused" bash -euo pipefail "$work/admit.sh" >/dev/null 2>&1; then fail 'unreviewed invocation admitted'; fi
[[ ! -e "$work/refused" ]] || fail 'rejected admission emitted a repository scope'
# Execute the shipped source retrieval with a native archive and only the HTTP
# transport replaced. Ambient credentials and curl configuration must not cross
# the anonymous immutable-source boundary.
yq -r '.jobs.inspect.steps[2].run' "$workflow" > "$work/download.sh"
mkdir -p "$work/bin" "$work/archive/catalogue/.github/scripts/inspect-release-recovery" "$work/runner"
printf 'module fixture\n\ngo 1.23.0\n' > "$work/archive/catalogue/.github/scripts/inspect-release-recovery/go.mod"
printf 'package main\nfunc main() {}\n' > "$work/archive/catalogue/.github/scripts/inspect-release-recovery/main.go"
tar -czf "$work/valid.tar.gz" -C "$work/archive" catalogue
cat > "$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
fixture="$(cd "$(dirname "$0")/.." && pwd -P)"
printf 'request\n' >> "$fixture/transport-used"
[[ -z "${GH_TOKEN-}${GITHUB_TOKEN-}${CURL_HOME-}${HTTPS_PROXY-}" ]]
expected=(--disable --fail --silent --show-error --location
  --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 3
  --output "$fixture/runner/inspector.tar.gz"
  'https://codeload.github.com/devantler-tech/.github/tar.gz/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')
[[ "$#" == "${#expected[@]}" ]]
index=0
for arg in "$@"; do [[ "$arg" == "${expected[index]}" ]]; index=$((index+1)); done
cp "$fixture/payload.tar.gz" "$fixture/runner/inspector.tar.gz"
CURL
chmod +x "$work/bin/curl"
cp "$work/valid.tar.gz" "$work/payload.tar.gz"
mkdir "$work/download"
(
  cd "$work/download"
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/runner" CATALOGUE_REPOSITORY=devantler-tech/.github \
    CATALOGUE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa GH_TOKEN=must-not-forward \
    CURL_HOME=must-not-forward HTTPS_PROXY=must-not-forward bash -euo pipefail "$work/download.sh"
)
[[ -f "$work/download/.devantler-tech-inspector/.github/scripts/inspect-release-recovery/main.go" ]] || fail 'inspector was not retrieved'
rm "$work/transport-used"
for invalid in source repository; do
  mkdir "$work/invalid-$invalid"
  catalogue_repository=devantler-tech/.github catalogue_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  if [[ "$invalid" == source ]]; then catalogue_sha=main; else catalogue_repository=other/catalogue; fi
  if (
    cd "$work/invalid-$invalid"
    PATH="$work/bin:$PATH" RUNNER_TEMP="$work/runner" CATALOGUE_REPOSITORY="$catalogue_repository" \
      CATALOGUE_SHA="$catalogue_sha" bash -euo pipefail "$work/download.sh" > "$work/refused-source" 2>&1
  ); then fail 'untrusted inspector source accepted'; fi
  [[ ! -e "$work/transport-used" ]] || fail 'invalid catalogue source reached the network'
done
rm "$work/archive/catalogue/.github/scripts/inspect-release-recovery/main.go"
tar -czf "$work/payload.tar.gz" -C "$work/archive" catalogue
mkdir "$work/incomplete"
if (
  cd "$work/incomplete"
  PATH="$work/bin:$PATH" RUNNER_TEMP="$work/runner" CATALOGUE_REPOSITORY=devantler-tech/.github \
    CATALOGUE_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa bash -euo pipefail "$work/download.sh" > "$work/refused-download" 2>&1
); then fail 'incomplete immutable source accepted'; fi
[[ "${3:-}" != --guard-only ]] || exit 0
GOWORK=off GOFLAGS='' GOTOOLCHAIN=local go -C "$root/.github/scripts/inspect-release-recovery" test -race -count=1 ./...
GOWORK=off GOFLAGS='' GOTOOLCHAIN=local go -C "$root/.github/scripts/inspect-release-recovery" vet ./...
printf '%s\n' 'PASS: default-off read-only inspection, built-in read-only token, no broker policy, immutable source and native HTTP refusals'
