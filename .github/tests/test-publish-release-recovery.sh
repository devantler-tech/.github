#!/usr/bin/env bash
# Guard the default-off release-recovery workflow: consent, scope, immutable source, read token
# before writer token, the exact grants of both broker trust policies, and required CI coverage of
# both offline states. Executes shipped steps.
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
workflow="${1:-$root/.github/workflows/publish-release-recovery.yaml}"
ci="${2:-$root/.github/workflows/ci.yaml}"
work="$(mktemp -d)"
work="$(CDPATH='' cd -- "$work" && pwd -P)"
trap 'rm -rf "$work"' EXIT
fail() { printf 'release recovery: %s\n' "$1" >&2; exit 1; }
[[ -f "$workflow" ]] || fail 'recovery workflow is missing'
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
policy_names='release-recovery'
policy_ref='devantler-tech/.github/.github/workflows/publish-release-recovery.yaml@refs/heads/main'
collect_policies "$root/.github/chainguard" "$policy_names" "$policy_ref" > "$work/policies.json"
# The collector must see every policy shape that could admit the publisher, and only those.
mkdir "$work/chainguard-control"
cat > "$work/chainguard-control/.release-recovery-extra.sts.yaml" <<'YAML'
issuer: https://token.actions.githubusercontent.com
subject: repo:devantler-tech/.github:ref:refs/heads/main
claim_pattern:
  repository_owner_id: "178524219"
  job_workflow_ref: devantler-tech/\.github/\.github/workflows/publish-release-recovery\.yaml@refs/heads/main
permissions:
  contents: write
YAML
sed 's#publish-release-recovery\\.yaml#[a-z-]+\\.yaml#' "$work/chainguard-control/.release-recovery-extra.sts.yaml" > "$work/chainguard-control/generic.sts.yaml"
sed '/job_workflow_ref/d' "$work/chainguard-control/.release-recovery-extra.sts.yaml" > "$work/chainguard-control/unpinned.sts.yaml"
sed 's#publish-release-recovery\\.yaml#create-release\\.yaml#' "$work/chainguard-control/.release-recovery-extra.sts.yaml" > "$work/chainguard-control/other.sts.yaml"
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
[[ "$(collect_policies "$work/chainguard-control" "$policy_names" "$policy_ref" | jq -c 'keys')" == '[".release-recovery-extra","cluster-case","cluster-named","cluster-none","cluster-pattern","cluster-repository-ids-spelled","cluster-slash","cluster-spelled","cluster-two-selectors","generic","unpinned"]' ]] ||
  fail 'the trust policy collector misclassified a policy for the publisher'
yq -o=json '.' "$workflow" > "$work/workflow.json"
yq -o=json '.' "$ci" > "$work/ci.json"
fixture="$root/.github/workflows/release-recovery-offline-fixture.yaml"
[[ -f "$fixture" ]] || fail 'internal recovery fixture is missing'
yq -o=json '.' "$fixture" > "$work/fixture.json"
jq -n --slurpfile w "$work/workflow.json" --slurpfile c "$work/ci.json" --slurpfile f "$work/fixture.json" --slurpfile p "$work/policies.json" \
  '{w:$w[0],c:$c[0],f:$f[0],p:$p[0]}' > "$work/bundle.json"
cat > "$work/guard.jq" <<'JQ'
  .w as $w | .c as $c | $w.jobs.recover as $j | $j.steps as $s | $w.jobs["offline-test"] as $o |
  def ordinary: .if == null and .["continue-on-error"] == null;
  def writer: .if == "steps.read-admission.outputs.missing == 'true'" and .["continue-on-error"] == null;
  def source: .env == {CATALOGUE_REPOSITORY:"${{ github.repository }}",CATALOGUE_SHA:"${{ github.workflow_sha }}"} and
    (.run | contains("[[ \"$CATALOGUE_REPOSITORY\" == devantler-tech/.github && \"$CATALOGUE_SHA\" =~ ^[0-9a-f]{40}$ ]]")) and
    (.run | contains("env -i PATH=\"$PATH\" curl --disable")) and
    (.run | contains("https://codeload.github.com/$CATALOGUE_REPOSITORY/tar.gz/$CATALOGUE_SHA")) and
    (.run | contains("cmd/publish-release-recovery/main.go"));
  def build: .env == {GOWORK:"off",GOFLAGS:"",GOTOOLCHAIN:"local",CGO_ENABLED:"0"} and
    (.run | contains("build -trimpath -o \"$RUNNER_TEMP/publish-release-recovery\" ./cmd/publish-release-recovery"));
  def incident: {REPOSITORY:"${{ github.repository }}",TAG:"${{ inputs.tag }}",SOURCE_SHA:"${{ inputs.source-sha }}",RUN_ID:"${{ inputs.run-id }}",RUN_ATTEMPT:"${{ inputs.run-attempt }}",PRODUCER_REF:"${{ inputs.producer-ref }}"};
  # Both tokens come from the GitHub token broker (devantler-tech/monorepo ADR 0020); their grants live
  # in the trust policy each identity names, pinned exactly below.
  def token($identity): {domain:"sts.platform.devantler.tech",scope:"devantler-tech",identity:$identity};
  def policy($grants): {issuer:"https://token.actions.githubusercontent.com",
    subject:"repo:devantler-tech/.github:ref:refs/heads/main",
    claim_pattern:{repository_owner_id:"178524219",
      job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/publish-release-recovery\\.yaml@refs/heads/main"},
    repositories:[".github"], permissions:$grants};
  # Exactly these two policies may admit this workflow, each with exactly its reviewed grant.
  .p == {"release-recovery-read":policy({actions:"read",contents:"read"}),
    "release-recovery-publish":policy({actions:"read",contents:"write"})} and
  ($w.on | keys) == ["workflow_dispatch"] and $w.permissions == {} and
  ($w.on.workflow_dispatch.inputs | has("enable-recovery") | not) and
  $w.on.workflow_dispatch.inputs["confirm-publication"].type == "boolean" and $w.on.workflow_dispatch.inputs["confirm-publication"].default == false and
  $w.on.workflow_dispatch.inputs["offline-test"].type == "boolean" and $w.on.workflow_dispatch.inputs["offline-test"].default == false and
  ($w.on.workflow_dispatch.inputs | has("repository") | not) and
  $w.on.workflow_dispatch.secrets == null and
  ($w.jobs | keys) == ["offline-test","recover"] and
  $j.if == "inputs.confirm-publication && !inputs.offline-test" and $j.permissions == {"id-token":"write"} and $j.needs == null and
  $j.concurrency == {group:"create-release-${{ github.repository }}-${{ github.ref }}","cancel-in-progress":false,queue:"max"} and
  ($s | length == 9) and ($s[0:7] | all(ordinary)) and ($s[7:9] | all(writer)) and
  ($s[0].uses | test("^step-security/harden-runner@[a-f0-9]{40}$")) and $s[0].with["egress-policy"] == "audit" and
  $s[1].id == "admit" and
  $s[1].env == {EVENT_NAME:"${{ github.event_name }}",CONFIRMATION:"${{ inputs.confirm-publication }}",REPOSITORY:"${{ github.repository }}",PRIVATE:"${{ github.event.repository.private }}",CURRENT_REF:"${{ github.ref }}",DEFAULT_BRANCH:"${{ github.event.repository.default_branch }}"} and
  ($s[2] | source) and
  ($s[3].uses | test("^actions/setup-go@[a-f0-9]{40}$")) and $s[3].with.cache == false and
  ($s[4] | build) and
  ($s[5].uses | test("^octo-sts/action@[a-f0-9]{40}$")) and $s[5].id == "read-token" and $s[5].with == token("release-recovery-read") and
  $s[6].id == "read-admission" and $s[6].env == ({GH_TOKEN:"${{ steps.read-token.outputs.token }}"} + incident) and
  ($s[6].run | contains("\"$RUNNER_TEMP/inspect-release-recovery\"")) and
  ($s[7].uses | test("^octo-sts/action@[a-f0-9]{40}$")) and $s[7].id == "write-token" and $s[7].with == token("release-recovery-publish") and
  $s[8].id == "publish" and $s[8].env == ({GH_TOKEN:"${{ steps.write-token.outputs.token }}"} + incident) and
  ($s[8].run | contains("\"$RUNNER_TEMP/publish-release-recovery\"")) and
  ([$s[] | select(.env.GH_TOKEN != null) | .id] == ["read-admission","publish"]) and
  $o.if == "inputs.offline-test" and $o.permissions == {} and
  ($o.steps | length == 5 and all(ordinary)) and
  ($o.steps[0].uses | test("^step-security/harden-runner@[a-f0-9]{40}$")) and
  ($o.steps[1] | source) and ($o.steps[3] | build) and
  ([$o.steps[] | tostring | select(test("secrets\\.|outputs\\.token|github\\.token"))] | length == 0) and ([$o.steps[] | select(.env.GH_TOKEN != null)] | length == 0) and
  ($o.steps[4].run | contains("unset GH_TOKEN GITHUB_TOKEN")) and
  .f == {name:"Internal release-recovery offline fixture",permissions:{},
    on:{workflow_call:{inputs:($w.on.workflow_dispatch.inputs|with_entries(select(.key=="offline-test")))}},
    jobs:{"offline-test":$o}} and
  ($c.jobs["test-publish-release-recovery"] | .uses == "$/.github/workflows/release-recovery-offline-fixture.yaml" and .permissions == {} and .secrets == null and
    .with == {"offline-test":true}) and
  ($c.jobs["test-publish-release-recovery-disabled"] | .uses == "$/.github/workflows/release-recovery-offline-fixture.yaml" and .permissions == {} and .secrets == null and
    .with == null) and
  (["test-publish-release-recovery","test-publish-release-recovery-disabled"] | all(. as $job |
    ($c.jobs["ci-required-checks"].needs | index($job) != null) and
    ($c.jobs["ci-required-checks"].steps | any((.env.JOB_RESULTS // "") | contains("needs." + $job + ".result"))))) and
  ($c.jobs["test-create-release-config"].steps | any(.run == "bash .github/tests/test-publish-release-recovery.sh" and ordinary))
JQ
jq -e -f "$work/guard.jq" "$work/bundle.json" >/dev/null || fail 'workflow authority, provenance or required coverage is unsafe'
# Exercise the generator too; the independent parsed equality above is the oracle.
bash "$root/.github/scripts/generate-release-recovery-fixture.sh" "$workflow" "$work/regenerated.yaml"
yq -o=json '.' "$work/regenerated.yaml" | jq -S . > "$work/regenerated.json"
jq -S . "$work/fixture.json" > "$work/checked.json"
cmp -s "$work/regenerated.json" "$work/checked.json" || fail 'internal recovery fixture needs regeneration'
jq -S . "$work/bundle.json" > "$work/bundle-sorted.json"
# shellcheck disable=SC2016 # Keep GitHub expressions literal in refusal controls.
for mutation in \
  '.w.on.workflow_call={}' \
  '.w.on.workflow_dispatch.inputs["enable-recovery"]={type:"boolean",default:false}' \
  '.w.on.workflow_dispatch.inputs["confirm-publication"].default=true' \
  '.w.on.workflow_dispatch.inputs.repository={type:"string"}' \
  '.w.on.workflow_dispatch.inputs["offline-test"].default=true' \
  '.w.jobs.recover.if="inputs.confirm-publication"' \
  '.w.jobs.recover.if="!inputs.offline-test"' \
  '.w.jobs.recover.permissions.contents="write"' \
  '.w.jobs.recover.concurrency["cancel-in-progress"]=true' \
  '.w.jobs.recover.concurrency.group="recovery-${{ github.repository }}"' \
  '.w.jobs.recover.steps[1].if="false"' \
  '.w.jobs.recover.steps[1].env.CONFIRMATION="true"' \
  '.w.jobs.recover.steps[2].env.CATALOGUE_SHA="main"' \
  '.w.jobs.recover.steps[3].with.cache=true' \
  '.w.jobs.recover.steps[4].env.GOFLAGS="-toolexec=untrusted"' \
  '.w.jobs.recover.steps |= [.[0],.[1],.[2],.[3],.[5],.[4],.[6],.[7],.[8]]' \
  '.w.jobs.recover.steps |= [.[0],.[1],.[2],.[3],.[4],.[7],.[6],.[5],.[8]]' \
  '.w.jobs.recover.steps[5].with.identity="release-recovery-publish"' \
  '.w.jobs.recover.steps[5].with.domain="sts.example.invalid"' \
  '.w.jobs.recover.steps[6].env.GH_TOKEN="${{ steps.write-token.outputs.token }}"' \
  '.w.jobs.recover.steps[7].if=null' \
  '.w.jobs.recover.steps[7].with.identity="create-release"' \
  '.w.jobs.recover.steps[7].uses="actions/create-github-app-token@f418cff399f7aef4c2f0ad47e25ca7a6abbdd6fc"' \
  '.w.jobs.recover.steps[7].with["private-key"]="${{ secrets.APP_PRIVATE_KEY }}"' \
  '.w.jobs.recover.steps[8].env.GH_TOKEN="${{ github.token }}"' \
  '.w.jobs.recover.permissions.contents="read"' \
  '.w.jobs["offline-test"].permissions["id-token"]="write"' \
  '.p["release-recovery-read"].permissions.contents="write"' \
  '.p["release-recovery-read"].permissions.actions="write"' \
  '.p["release-recovery-publish"].permissions.actions="write"' \
  '.p["release-recovery-read"] |= del(.repositories)' \
  '.p["release-recovery-publish"] |= del(.repositories)' \
  '.p["release-recovery-publish"].repositories += ["platform"]' \
  '.p["release-recovery-read"].permissions.issues="read"' \
  '.p["release-recovery-publish"].permissions.pull_requests="write"' \
  '.p["release-recovery-publish"].subject="repo:devantler-tech/platform:ref:refs/heads/main"' \
  '.p["release-recovery-publish"].claim_pattern.job_workflow_ref="devantler-tech/\\.github/\\.github/workflows/.*"' \
  '.p["release-recovery-read"].issuer="https://example.invalid"' \
  '.p["release-recovery-publish"].app="botantler-2"' \
  '.p["release-recovery-inspect"]=.p["release-recovery-read"]' \
  '.p |= del(.["release-recovery-read"])' \
  '.w.jobs.recover.steps[8].env.REPOSITORY="${{ inputs.tag }}"' \
  '.w.jobs["offline-test"].if="inputs.offline-test || inputs.confirm-publication"' \
  '.w.jobs["offline-test"].steps[4].env={GH_TOKEN:"${{ secrets.APP_PRIVATE_KEY }}"}' \
  '.c.jobs["test-publish-release-recovery"].secrets="inherit"' \
  '.c.jobs["test-publish-release-recovery"].with["offline-test"]=false' \
  '.c.jobs["test-publish-release-recovery-disabled"].with={"offline-test":true}' \
  '.c.jobs["ci-required-checks"].needs |= map(select(. != "test-publish-release-recovery"))' \
  '.c.jobs["ci-required-checks"].steps |= map(if .env.JOB_RESULTS then .env.JOB_RESULTS |= sub("needs.test-publish-release-recovery-disabled.result"; "") else . end)' \
  '.c.jobs["test-create-release-config"].steps |= map(select(.run != "bash .github/tests/test-publish-release-recovery.sh"))' \
  '.f.jobs.recover=.w.jobs.recover' \
  '.f.on.workflow_call.secrets.APP_PRIVATE_KEY={required:false}' \
  '.f.jobs["offline-test"].permissions.contents="write"' \
  '.f.jobs["offline-test"].steps[1].env.CATALOGUE_SHA="main"' \
  '.f.jobs["offline-test"].steps |= del(.[3])' \
  '.f.jobs["offline-test"].steps[4].if="false"' \
  '.f.on.workflow_call.inputs["offline-test"].default=true' \
  '.c.jobs["test-publish-release-recovery"].uses="./.github/workflows/publish-release-recovery.yaml"'; do
  jq -S "$mutation" "$work/bundle.json" > "$work/mutated.json"
  if cmp -s "$work/bundle-sorted.json" "$work/mutated.json"; then fail "mutation changed nothing: $mutation"; fi
  if jq -e -f "$work/guard.jq" "$work/mutated.json" >/dev/null; then fail "accepted mutation: $mutation"; fi
done
# The exact predicates above admit only this closed boolean routing table. The
# offline request always wins; confirmation alone never starts both jobs.
while read -r confirmation offline expected; do
  selected=none
  if [[ "$confirmation" == true && "$offline" == false ]]; then selected=recover; fi
  if [[ "$offline" == true ]]; then
    [[ "$selected" == none ]] || fail 'offline and publication selected together'
    selected=offline
  fi
  [[ "$selected" == "$expected" ]] || fail 'confirmation/offline routing changed'
  printf 'PASS: confirmation=%s offline=%s selects %s\n' "$confirmation" "$offline" "$selected"
done <<'ROUTING'
false false none
false true offline
true false recover
true true offline
ROUTING
# Run the shipped admission block: only a confirmed manual dispatch on the default branch of one
# public portfolio repository may continue.
yq -r '.jobs.recover.steps[1].run' "$workflow" > "$work/admit.sh"
admit() {
  local confirmation="$2" private="$4"
  [[ "$confirmation" != EMPTY ]] || confirmation=""
  [[ "$private" != EMPTY ]] || private=""
  rm -f "$work/output"
  EVENT_NAME="$1" CONFIRMATION="$confirmation" REPOSITORY="$3" PRIVATE="$private" CURRENT_REF="$5" DEFAULT_BRANCH=main \
    GITHUB_OUTPUT="$work/output" bash -euo pipefail "$work/admit.sh" >/dev/null 2>&1
}
admit workflow_dispatch true devantler-tech/platform false refs/heads/main || fail 'confirmed recovery refused'
[[ "$(cat "$work/output")" == name=platform ]] || fail 'repository scope was not derived exactly'
while read -r event confirmation repository private ref; do
  if admit "$event" "$confirmation" "$repository" "$private" "$ref"; then
    fail "unsafe invocation admitted: $event $confirmation $repository $private $ref"
  fi
  [[ ! -e "$work/output" ]] || fail 'rejected admission emitted a repository scope'
done <<'CASES'
workflow_dispatch false devantler-tech/platform false refs/heads/main
workflow_dispatch EMPTY devantler-tech/platform false refs/heads/main
push true devantler-tech/platform false refs/heads/main
schedule true devantler-tech/platform false refs/heads/main
workflow_dispatch true devantler-tech/platform true refs/heads/main
workflow_dispatch true devantler-tech/platform EMPTY refs/heads/main
workflow_dispatch true devantler-tech/platform false refs/heads/feature
workflow_dispatch true devantler-tech/platform false refs/tags/v1.2.3
workflow_dispatch true other/platform false refs/heads/main
workflow_dispatch true devantler-tech/.. false refs/heads/main
workflow_dispatch true devantler-tech/../platform false refs/heads/main
CASES
# Run the shipped read admission against a stand-in inspector: only a missing release asks for
# the writer token; a present release is a verified no-op; anything else fails.
yq -r '.jobs.recover.steps[6].run' "$workflow" > "$work/read-admission.sh"
read_admission() {
  printf '#!/usr/bin/env bash\nprintf %%s %q\nexit %s\n' "$1" "$2" > "$work/runner/inspect-release-recovery"
  chmod +x "$work/runner/inspect-release-recovery"
  rm -f "$work/output"
  RUNNER_TEMP="$work/runner" GITHUB_OUTPUT="$work/output" REPOSITORY=devantler-tech/platform TAG=v1.2.3 \
    SOURCE_SHA=a RUN_ID=1 RUN_ATTEMPT=1 PRODUCER_REF=b bash -euo pipefail "$work/read-admission.sh" >/dev/null 2>&1
}
mkdir -p "$work/runner"
read_admission '{"diagnosis":"missing-github-release"}' 0 || fail 'missing release was not admitted'
grep -qx 'missing=true' "$work/output" || fail 'missing release did not request publication'
read_admission '{"diagnosis":"github-release-present"}' 0 || fail 'present release was not a no-op'
grep -qx 'missing=false' "$work/output" || fail 'present release requested a writer token'
for refused in '{"diagnosis":"other"}:0' '{}:0' 'not json:0' '{"diagnosis":"missing-github-release"}:1'; do
  if read_admission "${refused%:*}" "${refused##*:}"; then fail "unsafe read admission accepted: $refused"; fi
  if [[ -e "$work/output" ]] && grep -q '^missing=true$' "$work/output"; then fail "refused admission requested publication: $refused"; fi
done
# Execute the shipped source retrieval with only the HTTP transport replaced. Ambient
# credentials must not cross the anonymous immutable-source boundary.
yq -r '.jobs.recover.steps[2].run' "$workflow" > "$work/download.sh"
yq -r '.jobs["offline-test"].steps[1].run' "$workflow" > "$work/offline-download.sh"
cmp -s "$work/download.sh" "$work/offline-download.sh" || fail 'offline and production source retrieval differ'
[[ "$(yq -r '.jobs.recover.steps[4].run' "$workflow")" == "$(yq -r '.jobs["offline-test"].steps[3].run' "$workflow")" ]] ||
  fail 'offline and production builds differ'
source_dir="$work/archive/catalogue/.github/scripts/inspect-release-recovery"
mkdir -p "$work/bin" "$source_dir/cmd/publish-release-recovery"
printf 'module fixture\n\ngo 1.23.0\n' > "$source_dir/go.mod"
printf 'package main\nfunc main() {}\n' > "$source_dir/main.go"
printf 'package main\nfunc main() {}\n' > "$source_dir/cmd/publish-release-recovery/main.go"
tar -czf "$work/payload.tar.gz" -C "$work/archive" catalogue
cat > "$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
fixture="$(cd "$(dirname "$0")/.." && pwd -P)"
printf 'request\n' >> "$fixture/transport-used"
[[ -z "${GH_TOKEN-}${GITHUB_TOKEN-}${CURL_HOME-}${HTTPS_PROXY-}" ]]
expected=(--disable --fail --silent --show-error --location
  --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 3
  --output "$fixture/runner/recovery.tar.gz"
  'https://codeload.github.com/devantler-tech/.github/tar.gz/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')
[[ "$#" == "${#expected[@]}" ]]
index=0
for arg in "$@"; do [[ "$arg" == "${expected[index]}" ]]; index=$((index+1)); done
cp "$fixture/payload.tar.gz" "$fixture/runner/recovery.tar.gz"
CURL
chmod +x "$work/bin/curl"
download() {
  rm -rf "$work/download" && mkdir "$work/download"
  (
    cd "$work/download"
    PATH="$work/bin:$PATH" RUNNER_TEMP="$work/runner" CATALOGUE_REPOSITORY="$1" CATALOGUE_SHA="$2" \
      GH_TOKEN=must-not-forward CURL_HOME=must-not-forward HTTPS_PROXY=must-not-forward \
      bash -euo pipefail "$work/download.sh" >/dev/null 2>&1
  )
}
download devantler-tech/.github aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa || fail 'immutable source was not retrieved'
[[ -f "$work/download/.devantler-tech-recovery/.github/scripts/inspect-release-recovery/cmd/publish-release-recovery/main.go" ]] ||
  fail 'publisher source was not retrieved'
rm "$work/transport-used"
for invalid in 'devantler-tech/.github main' 'other/catalogue aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; do
  # shellcheck disable=SC2086 # Split the fixture pair into repository and revision.
  if download $invalid; then fail "untrusted recovery source accepted: $invalid"; fi
  [[ ! -e "$work/transport-used" ]] || fail 'invalid catalogue source reached the network'
done
rm "$source_dir/cmd/publish-release-recovery/main.go"
tar -czf "$work/payload.tar.gz" -C "$work/archive" catalogue
if download devantler-tech/.github aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; then fail 'incomplete recovery source accepted'; fi
[[ "${3:-}" != --guard-only ]] || exit 0
# Build the real publisher and run the shipped offline refusal step against it.
GOWORK=off GOFLAGS='' GOTOOLCHAIN=local CGO_ENABLED=0 go -C "$root/.github/scripts/inspect-release-recovery" \
  build -trimpath -o "$work/runner/publish-release-recovery" ./cmd/publish-release-recovery
yq -r '.jobs["offline-test"].steps[4].run' "$workflow" > "$work/refuse.sh"
RUNNER_TEMP="$work/runner" GH_TOKEN=must-be-unset bash -euo pipefail "$work/refuse.sh" >/dev/null 2>&1 ||
  fail 'offline credential refusal failed against the real publisher'
printf '%s\n' 'PASS: default-off confirmed recovery, scoped read-then-write authority, exact trust policies, immutable source and offline refusal'
