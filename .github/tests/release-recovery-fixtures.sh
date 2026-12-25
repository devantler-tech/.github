#!/usr/bin/env bash
# Shared by the release inspection and release recovery tests: the broker trust policy collector,
# the policy shapes that prove it, and the offline stand-in for the source download.
# Sourced; the caller defines fail().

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

# Write to the new directory $1 every policy shape the collector must judge for the workflow file
# $3.yaml. The policy that pins that workflow is named $2 and grants contents: $4.
write_policy_controls() {
  local dir="$1" pinned="$1/$2.sts.yaml" cluster="$1/cluster.sts.yaml"
  mkdir "$dir"
  cat >"$pinned" <<YAML
issuer: https://token.actions.githubusercontent.com
subject: repo:devantler-tech/.github:ref:refs/heads/main
claim_pattern:
  repository_owner_id: "178524219"
  job_workflow_ref: devantler-tech/\\.github/\\.github/workflows/$3\\.yaml@refs/heads/main
permissions:
  contents: $4
YAML
  sed "s#$3\\\\.yaml#[a-z-]+\\\\.yaml#" "$pinned" >"$dir/generic.sts.yaml"
  sed '/job_workflow_ref/d' "$pinned" >"$dir/unpinned.sts.yaml"
  sed "s#$3\\\\.yaml#create-release\\\\.yaml#" "$pinned" >"$dir/other.sts.yaml"
  # A policy for the cluster's own tokens cannot admit a workflow. It counts once its name or content
  # matches, its issuer is spelled in any other way, or it has any field but these three and the list of
  # repositories its token is for: the broker reads field names in any case.
  cat >"$cluster" <<'YAML'
issuer: https://oidc.platform.devantler.tech
subject: system:serviceaccount:example:example
permissions:
  contents: read
YAML
  sed 's#:example$#:release-recovery-inspect#' "$cluster" >"$dir/cluster-named.sts.yaml"
  sed 's#^issuer: .*#&/#' "$cluster" >"$dir/cluster-slash.sts.yaml"
  {
    cat "$cluster"
    echo 'issuer_pattern: .*'
  } >"$dir/cluster-pattern.sts.yaml"
  {
    cat "$cluster"
    echo 'Issuer_Pattern: .*'
  } >"$dir/cluster-case.sts.yaml"
  sed '/^issuer:/d' "$cluster" >"$dir/cluster-none.sts.yaml"
  {
    cat "$cluster"
    printf 'repositories:\n  - example\n'
  } >"$dir/cluster-repositories.sts.yaml"
  {
    cat "$cluster"
    printf 'Repositories:\n  - example\n'
  } >"$dir/cluster-spelled.sts.yaml"
  {
    cat "$cluster"
    printf 'repository_ids:\n  - 123\n'
  } >"$dir/cluster-repository-ids.sts.yaml"
  {
    cat "$cluster"
    printf 'Repository_Ids:\n  - 123\n'
  } >"$dir/cluster-repository-ids-spelled.sts.yaml"
  {
    cat "$dir/cluster-repositories.sts.yaml"
    printf 'repository_ids:\n  - 123\n'
  } >"$dir/cluster-two-selectors.sts.yaml"
}

# Install in $1/bin an offline curl that accepts only the anonymous, pinned source request and
# answers it with $1/payload.tar.gz, saved as $1/runner/$2.
write_source_curl() {
  {
    printf '#!/usr/bin/env bash\narchive=%q\n' "$2"
    cat <<'CURL'
set -euo pipefail
fixture="$(cd "$(dirname "$0")/.." && pwd -P)"
printf 'request\n' >> "$fixture/transport-used"
[[ -z "${GH_TOKEN-}${GITHUB_TOKEN-}${CURL_HOME-}${HTTPS_PROXY-}" ]]
expected=(--disable --fail --silent --show-error --location
  --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 120 --retry 3
  --output "$fixture/runner/$archive"
  'https://codeload.github.com/devantler-tech/.github/tar.gz/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')
[[ "$#" == "${#expected[@]}" ]]
index=0
for arg in "$@"; do [[ "$arg" == "${expected[index]}" ]]; index=$((index+1)); done
cp "$fixture/payload.tar.gz" "$fixture/runner/$archive"
CURL
  } >"$1/bin/curl"
  chmod +x "$1/bin/curl"
}
