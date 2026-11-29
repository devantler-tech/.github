#!/usr/bin/env bash
# Runs the real secrets check against an offline stand-in for GitHub's API: what matches passes, every
# kind of difference fails for its own reason, anything unreadable is UNKNOWN, and no name is printed.
# Also pins the workflow and the broker policy that give it a token that can only read names.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
cases=0
mkdir -p "$work/bin" "$work/api"
# The stand-in answers exactly the requests the check makes. A missing fixture is a 404, and a file
# named <fixture>.fail is an API error that repeats a name, which must never reach the output.
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api ]] || exit 81
shift
jq_filter=''
path=''
while (($# > 0)); do
  case "$1" in
  --method | -H) shift 2 ;;
  --paginate | --slurp) shift ;;
  --jq) jq_filter="$2" && shift 2 ;;
  *) path="${1%%\?*}" && shift ;;
  esac
done
case "$path" in
repos/*/contents/* | repos/*/actions/workflows/*) want=read ;;
*) want=names ;;
esac
[[ "$GH_TOKEN" == "fixture-$want" ]] || { echo "wrong token for $path" >&2; exit 82; }
file="$FIXTURES/$(printf '%s' "$path" | tr '/' '~')"
[[ ! -e "$file.fail" ]] || { echo 'gh: LEAKED_NAME is forbidden (HTTP 403)' >&2; exit 1; }
[[ -e "$file" ]] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
if [[ -n "$jq_filter" ]]; then jq -r "$jq_filter" "$file"; else cat "$file"; fi
STUB
chmod +x "$work/bin/gh"
put() { cat >"$work/api/$(printf '%s' "$1" | tr '/' '~')"; }
path_of() { printf '%s/%s' "$work/api" "$(printf '%s' "$1" | tr '/' '~')"; }
listing() { jq -n --arg field "$1" --args '[{total_count: ($ARGS.positional | length), ($field): [$ARGS.positional[] | {name: .}]}]' "${@:2}"; }
# Ten of the repositories deploy/ declares, plus one archived leftover that is never read.
mkdir -p "$work/manifests"
printf '%s\n' .github cloudflare fleet-gitops homebrew-tap khoist ksail monorepo platform unifi wedding-app >"$work/names"
while IFS= read -r name; do
  printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' "    name: $name" >"$work/manifests/$name.yaml"
done <"$work/names"
mv "$work/manifests/.github.yaml" "$work/manifests/dot-github.yaml"
reset() {
  rm -rf "$work/api"
  cp -R "$work/api.base" "$work/api"
  cp "$work/declared.base" "$work/declared.yaml"
}
base() {
  jq -Rn '[inputs | {name: ., owner: {login: "devantler-tech"}, archived: false, private: (. == "fleet-gitops" or . == "client-orders")}] +
    [{name: "archived-fixture", owner: {login: "devantler-tech"}, archived: true, private: false}] |
    [{total_count: length, repositories: .[0:5]}, {total_count: length, repositories: .[5:]}]' "$work/names" | put installation/repositories
  while IFS= read -r name; do
    for store in actions dependabot; do
      listing secrets | put "repos/devantler-tech/$name/$store/secrets"
    done
    listing environments | put "repos/devantler-tech/$name/environments"
  done <"$work/names"
  listing environments prod 'pre view' | put repos/devantler-tech/platform/environments
  listing secrets DEPLOY_KEY | put repos/devantler-tech/platform/environments/prod/secrets
  listing secrets | put repos/devantler-tech/platform/environments/pre%20view/secrets
  listing secrets DNS_TOKEN | put repos/devantler-tech/cloudflare/actions/secrets
  listing secrets REGISTRY_TOKEN | put repos/devantler-tech/ksail/dependabot/secrets
  jq -n '[{total_count: 1, secrets: [{name: "SHARED_TOKEN", visibility: "selected"}]}]' | put orgs/devantler-tech/actions/secrets
  listing repositories ksail platform | put orgs/devantler-tech/actions/secrets/SHARED_TOKEN/repositories
  listing secrets | put orgs/devantler-tech/dependabot/secrets
  printf '%s\n' 'jobs:' '  a:' '    environment: prod' '    env:' "      KEY: \${{ secrets.DEPLOY_KEY }}" "      TOKEN: \${{ secrets.SHARED_TOKEN }}" |
    put repos/devantler-tech/platform/contents/.github/workflows/deploy.yaml
  echo '{"state": "active"}' | put repos/devantler-tech/platform/actions/workflows/deploy.yaml
  printf '%s\n' 'jobs:' '  a:' '    env:' "      TOKEN: \${{ secrets.DNS_TOKEN }}" |
    put repos/devantler-tech/cloudflare/contents/.github/workflows/dns.yaml
  echo '{"state": "active"}' | put repos/devantler-tech/cloudflare/actions/workflows/dns.yaml
  printf '%s\n' 'jobs:' '  a:' '    env:' "      TOKEN: \${{ secrets.SHARED_TOKEN }}" |
    put repos/devantler-tech/ksail/contents/.github/workflows/release.yaml
  echo '{"state": "active"}' | put repos/devantler-tech/ksail/actions/workflows/release.yaml
  printf '%s\n' 'registries:' '  one:' "    password: \${{secrets.REGISTRY_TOKEN}}" |
    put repos/devantler-tech/ksail/contents/.github/dependabot.yaml
  cat >"$work/declared.yaml" <<'YAML'
secrets:
  - name: DEPLOY_KEY
    level: environment
    store: actions
    repository: platform
    environment: prod
    readers: [platform/.github/workflows/deploy.yaml]
    why: The deploy reaches the cluster.
    replace: Create a new one.
  - name: DNS_TOKEN
    level: repository
    store: actions
    repository: cloudflare
    readers: [cloudflare/.github/workflows/dns.yaml]
    why: DNS is applied before the platform starts.
    replace: Create a new one.
  - name: REGISTRY_TOKEN
    level: repository
    store: dependabot
    repository: ksail
    readers: [ksail/.github/dependabot.yaml]
    why: Dependabot reads a private registry.
    replace: Create a new one.
  - name: SHARED_TOKEN
    level: organization
    store: actions
    repositories: [ksail, platform]
    readers: [platform/.github/workflows/deploy.yaml, ksail/.github/workflows/release.yaml]
    why: Two repositories publish with it.
    replace: Create a new one.
YAML
}
# check <exit status> <line the output must have> <case> [extra arguments]
check() {
  local status=0
  PATH="$work/bin:$PATH" FIXTURES="$work/api" GH_TOKEN=fixture-names READ_TOKEN=fixture-read GITHUB_ACTIONS=true \
    ACTIONS_SECRETS_DECLARED="$work/declared.yaml" ACTIONS_SECRETS_MANIFESTS="$work/manifests" "${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" "${@:4}" \
    >"$work/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || { cat "$work/out" >&2; fail "$3: expected exit $1, got $status"; }
  grep -Fxq -- "$2" "$work/out" || { cat "$work/out" >&2; fail "$3: missing '$2'"; }
  if grep -Eq 'DEPLOY_KEY|DNS_TOKEN|REGISTRY_TOKEN|SHARED_TOKEN|STRAGGLER|LEAKED_NAME' "$work/out"; then
    cat "$work/out" >&2
    fail "$3: printed a secret's name"
  fi
  if [[ "$status" != 0 ]] && grep -q 'are declared, exist and are read' "$work/out"; then
    fail "$3: reported success with status $status"
  fi
  cases=$((cases + 1))
}
edit() { yq -i "$1" "$work/declared.yaml"; }
change() {
  jq "$2" "$(path_of "$1")" >"$work/change.json"
  mv "$work/change.json" "$(path_of "$1")"
}
base
mv "$work/api" "$work/api.base"
mv "$work/declared.yaml" "$work/declared.base"
repositories="$(wc -l <"$work/names" | tr -d ' ')"
unknown='actions-secrets: UNKNOWN, the check did not finish'

reset
check 0 "actions-secrets: all 4 secrets in $repositories active repositories are declared, exist and are read" 'everything matches'

# An undeclared secret, wherever it is.
for where in actions dependabot; do
  reset
  listing secrets STRAGGLER | put "repos/devantler-tech/wedding-app/$where/secrets"
  check 1 'actions-secrets: undeclared 1' "an undeclared repository $where secret"
  reset
  jq -n '[{total_count: 1, secrets: [{name: "STRAGGLER", visibility: "all"}]}]' >"$work/one.json"
  if [[ "$where" == actions ]]; then
    jq '.[0].secrets += [{name: "STRAGGLER", visibility: "all"}] | .[0].total_count = 2' \
      "$(path_of orgs/devantler-tech/actions/secrets)" >"$work/one.json"
  fi
  put "orgs/devantler-tech/$where/secrets" <"$work/one.json"
  check 1 'actions-secrets: undeclared 1' "an undeclared organization $where secret"
done
reset
listing secrets STRAGGLER | put repos/devantler-tech/platform/environments/pre%20view/secrets
check 1 'actions-secrets: undeclared 1' 'an undeclared environment secret'
reset
listing secrets STRAGGLER | put repos/devantler-tech/fleet-gitops/actions/secrets
check 1 'actions-secrets: undeclared 1' 'an undeclared secret in a private repository'
reset
jq -n '[{total_count: 2, secrets: [{name: "DNS_TOKEN"}]}, {total_count: 2, secrets: [{name: "STRAGGLER"}]}]' |
  put repos/devantler-tech/cloudflare/actions/secrets
check 1 'actions-secrets: undeclared 1' 'an undeclared secret on a second page'
reset
listing secrets DEPLOY_KEY | put repos/devantler-tech/platform/actions/secrets
check 1 'actions-secrets: undeclared 1' 'a declared name at another level'
reset
listing secrets DEPLOY_KEY DEPLOY_KEY_2 | put repos/devantler-tech/platform/environments/prod/secrets
sed -i.bak 's/DEPLOY_KEY }}/DEPLOY_KEY_2 }}/' "$(path_of repos/devantler-tech/platform/contents/.github/workflows/deploy.yaml)"
check 1 'actions-secrets: unread 1' 'a longer name is another secret'

# A declared secret that does not exist.
reset
listing secrets | put repos/devantler-tech/cloudflare/actions/secrets
check 1 'actions-secrets: missing 1' 'a declared secret that does not exist'

# A reader that no longer reads the name.
dns=repos/devantler-tech/cloudflare/contents/.github/workflows/dns.yaml
reset
rm "$(path_of "$dns")"
check 1 'actions-secrets: unread 1' 'a reader that is gone'
reset
printf '%s\n' 'jobs: {}' | put "$dns"
check 1 'actions-secrets: unread 1' 'a reader that reads nothing'
reset
printf '%s\n' '# secrets.DNS_TOKEN' 'jobs: {}' | put "$dns"
check 1 'actions-secrets: unread 1' 'a name in a comment'
reset
printf '%s\n' 'jobs:' '  a:' '    env:' "      TOKEN: \${{ secrets.DNS_TOKEN_OLD }}" | put "$dns"
check 1 'actions-secrets: unread 1' 'a longer name in the reader'
# One reader form per case: what reads the DNS token, and what does not.
read_as() {
  reset
  printf '%s\n' 'jobs:' '  a:' '    steps:' "      - run: $1" | put "$dns"
}
while IFS= read -r form; do
  read_as "$form"
  check 0 "actions-secrets: all 4 secrets in $repositories active repositories are declared, exist and are read" "a reader with $form"
done <<'FORMS'
${{ secrets.DNS_TOKEN }}
"${{secrets.dns_token}}"
"${{ secrets['DNS_TOKEN'] }}"
"${{ secrets[ 'dns_token' ] || '' }}"
"a ${{ github.ref }} b ${{ secrets.DNS_TOKEN }}"
"${{ format('}}{0}', secrets.DNS_TOKEN) }}"
"${{ format('it''s {0}', secrets.DNS_TOKEN) }}"
FORMS
while IFS= read -r form; do
  read_as "$form"
  check 1 'actions-secrets: unread 1' "a reader with $form"
done <<'FORMS'
"documentation: secrets.DNS_TOKEN"
"${{ 'secrets.DNS_TOKEN' }}"
"${{ secrets['DNS_TOKEN_OLD'] }}"
"${{ secrets.OLD_DNS_TOKEN }}"
"${{ secrets.DNS_TOKEN-OLD }}"
"${{ my_secrets.DNS_TOKEN }}"
"${{ inputs.secrets.DNS_TOKEN }}"
"${{ format('}} secrets.DNS_TOKEN') }}"
"${{ github.ref }} secrets.DNS_TOKEN ${{ github.sha }}"
FORMS
deploy="repos/devantler-tech/platform/contents/.github/workflows/deploy.yaml"
# An environment secret is read only by a job that selects that environment.
# shellcheck disable=SC2016 # the expression is data
for environment in '    environment: preview' '    environment: "${{ inputs.environment }}"' '    name: no environment'; do
  reset
  printf '%s\n' 'jobs:' '  a:' "$environment" '    env:' "      KEY: \${{ secrets.DEPLOY_KEY }}" "      TOKEN: \${{ secrets.SHARED_TOKEN }}" | put "$deploy"
  check 1 'actions-secrets: unread 1' "an environment secret read by a job with '$environment'"
done
reset
printf '%s\n' 'env:' "  KEY: \${{ secrets.DEPLOY_KEY }}" 'jobs:' '  a:' '    environment: prod' '    env:' "      TOKEN: \${{ secrets.SHARED_TOKEN }}" | put "$deploy"
check 1 'actions-secrets: unread 1' 'an environment secret read outside every job'
for environment in PROD Prod; do
  reset
  printf '%s\n' 'jobs:' '  a:' "    environment: $environment" '    env:' "      KEY: \${{ secrets.DEPLOY_KEY }}" "      TOKEN: \${{ secrets.SHARED_TOKEN }}" | put "$deploy"
  check 0 "actions-secrets: all 4 secrets in $repositories active repositories are declared, exist and are read" "an environment spelled $environment"
done
reset
printf '%s\n' 'jobs:' '  a:' '    environment:' '      name: prod' '    env:' "      KEY: \${{ secrets.DEPLOY_KEY }}" "      TOKEN: \${{ secrets.SHARED_TOKEN }}" | put "$deploy"
check 0 "actions-secrets: all 4 secrets in $repositories active repositories are declared, exist and are read" 'an environment given by name'
for state in disabled_manually disabled_inactivity deleted; do
  reset
  echo "{\"state\": \"$state\"}" | put repos/devantler-tech/cloudflare/actions/workflows/dns.yaml
  check 1 'actions-secrets: unread 1' "a reader that is $state"
done
reset
rm "$(path_of repos/devantler-tech/cloudflare/actions/workflows/dns.yaml)"
check 1 'actions-secrets: unread 1' 'a reader with no workflow'
reset
rm "$(path_of repos/devantler-tech/ksail/contents/.github/dependabot.yaml)"
check 1 'actions-secrets: unread 1' 'a Dependabot configuration that is gone'
reset
change installation/repositories '(.[].repositories[] | select(.name == "cloudflare")).private = true'
check 1 'actions-secrets: unread 1' 'a reader in a private repository'

# An organization secret that reaches other repositories than declared.
sharing=orgs/devantler-tech/actions/secrets/SHARED_TOKEN/repositories
reset
listing repositories ksail platform wedding-app | put "$sharing"
check 1 'actions-secrets: shared 1' 'shared with one repository more'
reset
listing repositories platform | put "$sharing"
check 1 'actions-secrets: shared 1' 'shared with one repository fewer'
for visibility in all private; do
  reset
  change orgs/devantler-tech/actions/secrets ".[0].secrets[0].visibility = \"$visibility\""
  check 1 'actions-secrets: shared 1' "shared with $visibility repositories"
done

# Anything that cannot be read in full is UNKNOWN, never a pass.
for path in installation/repositories repos/devantler-tech/ksail/actions/secrets repos/devantler-tech/ksail/dependabot/secrets \
  repos/devantler-tech/ksail/environments repos/devantler-tech/platform/environments/prod/secrets \
  orgs/devantler-tech/actions/secrets orgs/devantler-tech/dependabot/secrets "$sharing" "$dns" \
  repos/devantler-tech/cloudflare/actions/workflows/dns.yaml; do
  reset
  touch "$(path_of "$path").fail"
  check 2 "$unknown" "an unreadable $path"
done
for path in installation/repositories repos/devantler-tech/ksail/actions/secrets repos/devantler-tech/platform/environments/prod/secrets \
  orgs/devantler-tech/actions/secrets "$sharing"; do
  reset
  change "$path" '.[0].total_count += 1'
  check 2 "$unknown" "an incomplete $path"
  reset
  echo '[]' | put "$path"
  check 2 "$unknown" "an empty answer for $path"
  reset
  echo 'not json' | put "$path"
  check 2 "$unknown" "an unusable answer for $path"
done
reset
jq -n '[{total_count: 2, secrets: [{name: "DNS_TOKEN"}]}, {total_count: 2, secrets: [{name: "DNS_TOKEN"}]}]' |
  put repos/devantler-tech/cloudflare/actions/secrets
check 2 "$unknown" 'a name listed twice, so another one may be missing'
reset
touch "$(path_of repos/devantler-tech/platform/environments/prod/secrets).fail"
check 2 'actions-secrets: a listing could not be read: repos/environments/secrets (HTTP 403)' 'a refusal names its kind and status only'
reset
touch "$(path_of "$sharing").fail"
check 2 'actions-secrets: a listing could not be read: orgs/actions/secrets/repositories (HTTP 403)' 'a refused sharing list names no secret'
reset
change installation/repositories 'map(.repositories |= map(select(.name != "unifi"))) | map(.total_count -= 1)'
check 2 "$unknown" 'a listing that misses a declared repository'
reset
change installation/repositories '(.[].repositories[] | select(.name == "unifi")).owner.login = "outside"'
check 2 "$unknown" 'a repository of another owner'
reset
change orgs/devantler-tech/actions/secrets '.[0].secrets[0].visibility = "new"'
check 2 "$unknown" 'an unknown visibility'
reset
printf '%s\n' 'jobs: [' | put "$dns"
check 2 "$unknown" 'a reader that is not valid YAML'
reset
check 2 'actions-secrets: --names prints names and never runs in GitHub Actions' 'names in GitHub Actions' --names
reset
rm "$work/manifests/unifi.yaml"
check 2 "$unknown" 'too few repository manifests'
printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' '    name: unifi' >"$work/manifests/unifi.yaml"

# Locally, the same comparison prints names. It lists organization secrets through the repositories that
# see them, and says so when it cannot compare organization Dependabot secrets.
locally() {
  local status=0
  PATH="$work/bin:$PATH" FIXTURES="$work/api" GH_TOKEN=fixture-names READ_TOKEN=fixture-read GITHUB_ACTIONS='' \
    ACTIONS_SECRETS_DECLARED="$work/declared.yaml" ACTIONS_SECRETS_MANIFESTS="$work/manifests" \
    "${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" --names >"$work/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || { cat "$work/out" >&2; fail "$3: expected exit $1, got $status"; }
  grep -Fq -- "$2" "$work/out" || { cat "$work/out" >&2; fail "$3: missing '$2'"; }
  cases=$((cases + 1))
}
local_base() {
  reset
  jq '[[.[].repositories[]]]' "$(path_of installation/repositories)" | put orgs/devantler-tech/repos
  while IFS= read -r name; do
    listing secrets | put "repos/devantler-tech/$name/actions/organization-secrets"
  done <"$work/names"
  for name in ksail platform; do
    listing secrets SHARED_TOKEN | put "repos/devantler-tech/$name/actions/organization-secrets"
  done
}
local_base
locally 0 'are declared, exist and are read' 'a local run that matches'
local_base
listing secrets STRAGGLER | put repos/devantler-tech/platform/actions/secrets
locally 1 '"name":"STRAGGLER"' 'a local run names an undeclared secret'
local_base
listing secrets SHARED_TOKEN | put repos/devantler-tech/unifi/actions/organization-secrets
locally 1 'actions-secrets: shared 1' 'a local run sees wider sharing'
local_base
jq -n '[{total_count: 1, secrets: [{name: "STRAGGLER", visibility: "all"}]}]' | put orgs/devantler-tech/dependabot/secrets
locally 1 '"name":"STRAGGLER"' 'a local run by an owner names an organization Dependabot secret'
local_base
touch "$(path_of orgs/devantler-tech/dependabot/secrets).fail"
locally 2 'UNKNOWN, the organization Dependabot secrets were not compared' 'a local run without an owner never reports a match'
listing secrets STRAGGLER | put repos/devantler-tech/platform/actions/secrets
locally 1 '"name":"STRAGGLER"' 'a local run without an owner still reports what it found'

# The declared file has exactly the reviewed shape.
shape() {
  reset
  edit "$1"
  check 2 "$unknown" "$2"
}
shape '.secrets[0].value = "x"' 'a field that could hold a value'
shape '.secrets[0].readers = []' 'no reader'
shape 'del(.secrets[0].readers)' 'no readers field'
shape 'del(.secrets[0].why)' 'no reason'
shape 'del(.secrets[0].replace)' 'no way back'
shape '.secrets[0].why = "x"' 'an empty reason'
shape '.secrets[0].store = "codespaces"' 'another store'
shape '.secrets[0].store = "dependabot"' 'an environment secret in the Dependabot store'
shape '.secrets[0].level = "enterprise"' 'another level'
shape '.secrets[0].name = "lower"' 'a lower-case name'
shape '.secrets[0].name = "GITHUB_TOKEN"' 'a reserved name'
shape '.secrets[0].repository = "../x"' 'a path as a repository'
shape '.secrets[0].readers[0] = "cloudflare/.github/workflows/dns.yaml"' 'a reader in another repository'
shape '.secrets[0].readers[0] = "platform/.github/workflows/../x.yaml"' 'a reader outside the workflows folder'
shape '.secrets[0].readers[0] = "platform/scripts/x.sh"' 'a reader that is not a workflow'
shape '.secrets[3].readers[0] = "cloudflare/.github/workflows/dns.yaml"' 'a reader the secret is not shared with'
shape '.secrets[3].readers = ["platform/.github/workflows/deploy.yaml"]' 'an organization secret shared with a repository that has no reader'
shape '.secrets[0].name = "SHARED_TOKEN"' 'an environment secret that hides an organization secret'
shape '.secrets[1].name = "DEPLOY_KEY" | .secrets[1].repository = "platform" | .secrets[1].readers = ["platform/.github/workflows/deploy.yaml"]' 'an environment secret that hides a repository secret'
shape '.secrets[3].repositories = ["platform"] | .secrets[3].readers = ["platform/.github/workflows/deploy.yaml"]' 'an organization secret for one repository without a reason'
shape '.secrets[3].one_repository = "It moves when it is rotated."' 'a one-repository reason on a shared secret'
shape '.secrets += [.secrets[0]]' 'a secret declared twice'
shape '.other = 1' 'another top-level field'
shape '.secrets = []' 'no secrets'
reset
printf '%s\n' '---' 'secrets: []' >>"$work/declared.yaml"
check 2 "$unknown" 'two documents'
reset
sed -i.bak 's/^    why: DNS is applied/    why: \&a DNS is applied/' "$work/declared.yaml"
check 2 "$unknown" 'an anchor'
reset
rm "$work/declared.yaml"
check 2 "$unknown" 'no declared file'
reset
edit '.secrets[3].repositories = ["platform"] | .secrets[3].readers = ["platform/.github/workflows/deploy.yaml"] | .secrets[3].one_repository = "It moves when it is rotated."'
listing repositories platform | put "$sharing"
check 0 "actions-secrets: all 4 secrets in $repositories active repositories are declared, exist and are read" 'an organization secret for one repository with a reason'

# The committed file has the reviewed shape, and needs no API to prove it.
"${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" --validate >/dev/null || fail 'the declared file is not valid'

# --- The workflow and its token ------------------------------------------------------
yq -o=json '.' "$root/.github/workflows/actions-secrets-check.yaml" >"$work/workflow.json"
verify() {
  jq -e '
    def normalized: gsub("\\s+";" ") | sub(" $";"");
    (.on | keys == ["push","schedule","workflow_dispatch"]) and .on.push.branches == ["main"] and
    (.on.push | keys == ["branches","paths"]) and .permissions == {} and
    (.jobs | keys == ["actions-secrets-check","report-actions-secrets-check"]) and
    (.jobs["actions-secrets-check"] as $check |
    ($check.if | normalized) == "github.repository == '\''devantler-tech/.github'\'' && github.ref == '\''refs/heads/main'\''" and
    $check.permissions == {contents:"read","id-token":"write"} and
    ($check.steps | length) == 3 and
    $check.steps[0].with == {ref:"${{ github.workflow_sha }}","persist-credentials":false} and
    ($check.steps[1].uses | test("^octo-sts/action@[0-9a-f]{40}$")) and
    $check.steps[1].with == {domain:"sts.platform.devantler.tech",scope:"devantler-tech",identity:"actions-secrets-check"} and
    $check.steps[2].env == {GH_TOKEN:"${{ steps.app-token.outputs.token }}",READ_TOKEN:"${{ github.token }}"} and
    $check.steps[2].run == "bash scripts/check-actions-secrets.sh" and
    all($check.steps[]; .if == null and .["continue-on-error"] == null)) and
    (.jobs["report-actions-secrets-check"].permissions == {contents:"read",issues:"write"}) and
    (.jobs["report-actions-secrets-check"].if | normalized) ==
      "!cancelled() && github.run_attempt == 1 && github.repository == '\''devantler-tech/.github'\'' && github.ref == '\''refs/heads/main'\''" and
    ([.. | strings | select(test("\\{\\{[^}]*secrets *[.\\[]"; "i"))] | length) == 0
  ' "$1" >/dev/null 2>&1
}
verify "$work/workflow.json" || fail 'the workflow lost its reviewed boundary'
while IFS=$'\t' read -r name mutation; do
  jq "$mutation" "$work/workflow.json" >"$work/mutated.json"
  if verify "$work/mutated.json"; then fail "accepted $name"; fi
  cases=$((cases + 1))
done <<'CASES'
any branch	.jobs["actions-secrets-check"].if="true"
a pull request trigger	.on.pull_request={}
pushes to any branch	.on.push={"paths":["x"]}
mutable source	.jobs["actions-secrets-check"].steps[0].with.ref="main"
persisted token	.jobs["actions-secrets-check"].steps[0].with["persist-credentials"]=true
another identity	.jobs["actions-secrets-check"].steps[1].with.identity="governance-audits"
names in the public log	.jobs["actions-secrets-check"].steps[2].run="bash scripts/check-actions-secrets.sh --names"
an ignored result	.jobs["actions-secrets-check"].steps[2]["continue-on-error"]=true
a skipped check	.jobs["actions-secrets-check"].steps[2].if="false"
a stored secret	.jobs["actions-secrets-check"].steps[2].env.X="${{ secrets.X }}"
a stored secret by index	.jobs["actions-secrets-check"].env={X:"${{ secrets['X'] }}"}
a stored secret in an expression	.jobs["actions-secrets-check"].env={X:"${{ github.ref || secrets.X }}"}
an issue update from a re-run	.jobs["report-actions-secrets-check"].if |= sub("github.run_attempt == 1";"true")
a wider report job	.jobs["report-actions-secrets-check"].permissions.contents="write"
CASES
# A policy that lists repositories could not see a secret elsewhere, so it is pinned exactly.
yq -o=json '.' "$root/.github/chainguard/actions-secrets-check.sts.yaml" | jq -e '. == {
  issuer:"https://token.actions.githubusercontent.com", subject:"repo:devantler-tech/.github:ref:refs/heads/main",
  claim_pattern:{repository_owner_id:"178524219",
    job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/actions-secrets-check\\.yaml@refs/heads/main"},
  permissions:{actions:"read",dependabot_secrets:"read",environments:"read",metadata:"read",
    organization_dependabot_secrets:"read",organization_secrets:"read",secrets:"read"}}' >/dev/null ||
  fail 'the trust policy must stay exactly the reviewed unscoped read-only grant'
echo "actions-secrets: $cases cases passed"
