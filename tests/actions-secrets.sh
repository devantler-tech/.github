#!/usr/bin/env bash
# Runs the real check of secrets and variables against an offline stand-in for GitHub's API: what matches
# passes, every kind of difference fails for its own reason, anything unreadable is UNKNOWN, no name is
# printed, and a variable's value is neither printed nor written to a file. Also pins the workflow and the broker policy that give it a token that can only read names.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
# shellcheck source=tests/workflow-boundary.shlib
source "$root/tests/workflow-boundary.shlib"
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
tilde='~'
file="$FIXTURES/${path//\//$tilde}"
[[ ! -e "$file.fail" ]] || { echo 'gh: LEAKED_NAME is forbidden (HTTP 403)' >&2; exit 1; }
[[ -e "$file" ]] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
if [[ -n "$jq_filter" ]]; then jq -r "$jq_filter" "$file"; else cat "$file"; fi
STUB
# The check removes its own folder at the end, so this sees a value that was left in it.
cat >"$work/bin/rm" <<'STUB'
#!/usr/bin/env bash
if grep -rqs LEAKED_VALUE "${@: -1}"; then touch "$FIXTURES.value"; fi
exec /bin/rm "$@"
STUB
chmod +x "$work/bin/gh" "$work/bin/rm"
put() { cat >"$work/api/$(printf '%s' "$1" | tr '/' '~')"; }
path_of() { printf '%s/%s' "$work/api" "$(printf '%s' "$1" | tr '/' '~')"; }
listing() { jq -n --arg field "$1" --args '[{total_count: ($ARGS.positional | length), ($field): [$ARGS.positional[] | {name: .}]}]' "${@:2}"; }
# GitHub returns a variable's value with its name.
variables() { listing variables "$@" | jq '.[].variables[].value = "LEAKED_VALUE"'; }
# reader <repository> <workflow> <environment or nothing> <what it reads>: an active workflow.
reader() {
  printf '%s\n' 'jobs:' '  a:' "    ${3:+environment: }${3:-name: no environment}" '    env:' "      VALUE: \${{ $4 }}" |
    put "repos/devantler-tech/$1/contents/.github/workflows/$2"
  echo '{"state": "active"}' | put "repos/devantler-tech/$1/actions/workflows/$2"
}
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
  jq -Rn '[inputs | {name: ., owner: {login: "devantler-tech"}, archived: false, private: (. == "fleet-gitops")}] +
    [{name: "archived-fixture", owner: {login: "devantler-tech"}, archived: true, private: false}] |
    [{total_count: length, repositories: .[0:5]}, {total_count: length, repositories: .[5:]}]' "$work/names" | put installation/repositories
  while IFS= read -r name; do
    for store in actions dependabot; do
      listing secrets | put "repos/devantler-tech/$name/$store/secrets"
    done
    variables | put "repos/devantler-tech/$name/actions/variables"
    listing environments | put "repos/devantler-tech/$name/environments"
  done <"$work/names"
  listing environments prod 'pre view' | put repos/devantler-tech/platform/environments
  listing secrets DEPLOY_KEY | put repos/devantler-tech/platform/environments/prod/secrets
  listing secrets | put repos/devantler-tech/platform/environments/pre%20view/secrets
  variables | put repos/devantler-tech/platform/environments/prod/variables
  variables | put repos/devantler-tech/platform/environments/pre%20view/variables
  # A variable of each level, in a workflow of its own.
  variables SITE_FLAG | put repos/devantler-tech/khoist/actions/variables
  reader khoist site.yaml '' vars.SITE_FLAG
  listing environments pages | put repos/devantler-tech/unifi/environments
  listing secrets | put repos/devantler-tech/unifi/environments/pages/secrets
  variables PAGES_HOST | put repos/devantler-tech/unifi/environments/pages/variables
  reader unifi pages.yaml pages vars.PAGES_HOST
  variables SHARED_USER | jq '.[0].variables[0].visibility = "selected"' | put orgs/devantler-tech/actions/variables
  listing repositories khoist ksail | put orgs/devantler-tech/actions/variables/SHARED_USER/repositories
  reader khoist pull.yaml '' vars.SHARED_USER
  reader ksail pull.yaml '' vars.SHARED_USER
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
variables:
  - name: SITE_FLAG
    level: repository
    repository: khoist
    readers: [khoist/.github/workflows/site.yaml]
    why: It turns the publication on.
    replace: Set it to true.
  - name: PAGES_HOST
    level: environment
    repository: unifi
    environment: pages
    readers: [unifi/.github/workflows/pages.yaml]
    why: The site has another address in each environment.
    replace: Enter the address of the site.
  - name: SHARED_USER
    level: organization
    repositories: [khoist, ksail]
    readers: [khoist/.github/workflows/pull.yaml, ksail/.github/workflows/pull.yaml]
    why: Two repositories sign in with it.
    replace: Enter the name of the account.
remove: []
YAML
}
# check <exit status> <line the output must have> <case> [extra arguments]
check() {
  local status=0
  PATH="$work/bin:$PATH" FIXTURES="$work/api" GH_TOKEN=fixture-names READ_TOKEN=fixture-read GITHUB_ACTIONS=true \
    ACTIONS_SECRETS_DECLARED="$work/declared.yaml" ACTIONS_SECRETS_MANIFESTS="$work/manifests" "${BASH:-bash}" "$root/scripts/check-actions-secrets.sh" "${@:4}" \
    >"$work/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || {
    cat "$work/out" >&2
    fail "$3: expected exit $1, got $status"
  }
  grep -Fxq -- "$2" "$work/out" || {
    cat "$work/out" >&2
    fail "$3: missing '$2'"
  }
  if grep -Eq 'DEPLOY_KEY|DNS_TOKEN|REGISTRY_TOKEN|SHARED_TOKEN|SITE_FLAG|PAGES_HOST|SHARED_USER|STRAGGLER|LEAKED' "$work/out"; then
    cat "$work/out" >&2
    fail "$3: printed a name or a value"
  fi
  [[ ! -e "$work/api.value" ]] || fail "$3: wrote a variable's value to a file"
  if [[ "$status" != 0 ]] && grep -q 'the inventory and declared workflow readers match' "$work/out"; then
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
matches="actions-secrets: the inventory and declared workflow readers match across $repositories active repositories (7 live secrets and variables)"

reset
check 0 "$matches" 'everything matches'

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

# A temporary environment secret is present only while its workflow is in use.
reset
edit '.secrets[0].lifecycle = "temporary"'
listing secrets | put repos/devantler-tech/platform/environments/prod/secrets
check 0 'actions-secrets: missing 0' 'a temporary environment secret is absent'
listing secrets DEPLOY_KEY | put repos/devantler-tech/platform/environments/prod/secrets
check 0 'actions-secrets: missing 0' 'a temporary environment secret is present'
listing secrets | put repos/devantler-tech/platform/environments/prod/secrets
printf '%s\n' 'jobs: {}' | put repos/devantler-tech/platform/contents/.github/workflows/deploy.yaml
check 1 'actions-secrets: unread 2' 'an absent temporary secret still needs its reader'
reset
edit '.secrets[1].lifecycle = "temporary"'
check 2 "$unknown" 'a repository secret cannot be temporary' --validate
reset
edit '.variables[1].lifecycle = "temporary"'
check 2 "$unknown" 'an environment variable cannot be temporary' --validate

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
  check 0 "$matches" "a reader with $form"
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
  check 0 "$matches" "an environment spelled $environment"
done
reset
printf '%s\n' 'jobs:' '  a:' '    environment:' '      name: prod' '    env:' "      KEY: \${{ secrets.DEPLOY_KEY }}" "      TOKEN: \${{ secrets.SHARED_TOKEN }}" | put "$deploy"
check 0 "$matches" 'an environment given by name'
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

# A variable is held to the same rules, at every level.
reset
variables STRAGGLER | put repos/devantler-tech/wedding-app/actions/variables
check 1 'actions-secrets: undeclared 1' 'an undeclared repository variable'
reset
variables STRAGGLER | put repos/devantler-tech/fleet-gitops/actions/variables
check 1 'actions-secrets: undeclared 1' 'an undeclared variable in a private repository'
reset
variables STRAGGLER | put repos/devantler-tech/platform/environments/prod/variables
check 1 'actions-secrets: undeclared 1' 'an undeclared environment variable'
reset
change orgs/devantler-tech/actions/variables '.[0].variables += [{name: "STRAGGLER", value: "LEAKED_VALUE", visibility: "all"}] | .[0].total_count = 2'
check 1 'actions-secrets: undeclared 1' 'an undeclared organization variable'
reset
jq -s add <(variables SITE_FLAG | jq '.[0].total_count = 2') <(variables STRAGGLER | jq '.[0].total_count = 2') |
  put repos/devantler-tech/khoist/actions/variables
check 1 'actions-secrets: undeclared 1' 'an undeclared variable on a second page'
reset
variables DNS_TOKEN | put repos/devantler-tech/cloudflare/actions/variables
check 1 'actions-secrets: undeclared 1' "a variable with a declared secret's name"
reset
variables | put repos/devantler-tech/khoist/actions/variables
listing secrets SITE_FLAG | put repos/devantler-tech/khoist/actions/secrets
check 1 'actions-secrets: missing 1' "a secret with a declared variable's name"
reset
variables | put repos/devantler-tech/unifi/environments/pages/variables
check 1 'actions-secrets: missing 1' 'a declared environment variable that does not exist'
# shellcheck disable=SC2016 # the expressions are data
for form in "vars['SITE_FLAG']" 'VARS.site_flag' "format('}}{0}', vars.SITE_FLAG)"; do
  reset
  reader khoist site.yaml '' "$form"
  check 0 "$matches" "a variable read as $form"
done
for form in secrets.SITE_FLAG "secrets['SITE_FLAG']" vars.SITE_FLAG_OLD "'vars.SITE_FLAG'" "vars['SITE_FLAG_OLD']" my_vars.SITE_FLAG; do
  reset
  reader khoist site.yaml '' "$form"
  check 1 'actions-secrets: unread 1' "a variable read as $form"
done
for form in vars.DNS_TOKEN "vars['DNS_TOKEN']"; do
  reset
  reader cloudflare dns.yaml '' "$form"
  check 1 'actions-secrets: unread 1' "a secret read as $form"
done
reset
reader unifi pages.yaml other vars.PAGES_HOST
check 1 'actions-secrets: unread 1' 'an environment variable read by a job with another environment'
reset
reader unifi pages.yaml '' vars.PAGES_HOST
check 1 'actions-secrets: unread 1' 'an environment variable read by a job with no environment'
# The condition of a job or a step is an expression without the braces.
condition() {
  reset
  printf '%s\n' 'jobs:' '  a:' "$@" | put repos/devantler-tech/khoist/contents/.github/workflows/site.yaml
}
condition "    if: vars.SITE_FLAG == 'on'"
check 0 "$matches" "a variable in a job's condition"
condition '    steps:' "      - if: always() && vars['SITE_FLAG'] == 'on'"
check 0 "$matches" "a variable in a step's condition"
condition "    if: github.ref == 'vars.SITE_FLAG'"
check 1 'actions-secrets: unread 1' "a name quoted in a job's condition"
condition "    if: \${{ always() }} && vars.SITE_FLAG"
check 1 'actions-secrets: unread 1' 'a name beside the braces of a condition'
condition '    env:' '      if: vars.SITE_FLAG'
check 1 'actions-secrets: unread 1' "plain text in a value that is called 'if'"
pages=repos/devantler-tech/unifi/contents/.github/workflows/pages.yaml
reset
printf '%s\n' 'jobs:' '  a:' '    environment: pages' '    steps:' "      - if: vars.PAGES_HOST != ''" | put "$pages"
check 0 "$matches" "an environment variable in a step's condition"
reset
printf '%s\n' 'jobs:' '  a:' '    environment: pages' "    if: vars.PAGES_HOST != ''" | put "$pages"
check 1 'actions-secrets: unread 1' "an environment variable in the job's own condition"
users=orgs/devantler-tech/actions/variables/SHARED_USER/repositories
reset
listing repositories khoist ksail unifi | put "$users"
check 1 'actions-secrets: shared 1' 'a variable shared with one repository more'
reset
change orgs/devantler-tech/actions/variables '.[0].variables[0].visibility = "all"'
check 1 'actions-secrets: shared 1' 'a variable shared with every repository'
for path in repos/devantler-tech/ksail/actions/variables repos/devantler-tech/unifi/environments/pages/variables \
  orgs/devantler-tech/actions/variables "$users"; do
  reset
  touch "$(path_of "$path").fail"
  check 2 "$unknown" "an unreadable $path"
  reset
  rm "$(path_of "$path")"
  check 2 "$unknown" "a missing $path"
  reset
  change "$path" '.[0].total_count += 1'
  check 2 "$unknown" "an incomplete $path"
  reset
  echo 'not json' | put "$path"
  check 2 "$unknown" "an unusable answer for $path"
done
for name in 'A NAME' lower 'A/../B'; do
  reset
  listing secrets "$name" | put repos/devantler-tech/wedding-app/actions/secrets
  check 2 'actions-secrets: a listing of names is not usable' "a listing with the name $name"
done
reset
touch "$(path_of "$users").fail"
check 2 'actions-secrets: a listing could not be read: orgs/actions/variables/repositories (HTTP 403)' 'a refused sharing list names no variable'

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
  [[ "$status" == "$1" ]] || {
    cat "$work/out" >&2
    fail "$3: expected exit $1, got $status"
  }
  grep -Fq -- "$2" "$work/out" || {
    cat "$work/out" >&2
    fail "$3: missing '$2'"
  }
  if grep -q LEAKED_VALUE "$work/out" || [[ -e "$work/api.value" ]]; then fail "$3: kept a variable's value"; fi
  cases=$((cases + 1))
}
local_base() {
  reset
  jq '[[.[].repositories[]]]' "$(path_of installation/repositories)" | put orgs/devantler-tech/repos
  while IFS= read -r name; do
    listing secrets | put "repos/devantler-tech/$name/actions/organization-secrets"
    variables | put "repos/devantler-tech/$name/actions/organization-variables"
  done <"$work/names"
  for name in khoist ksail; do
    variables SHARED_USER | put "repos/devantler-tech/$name/actions/organization-variables"
  done
  for name in ksail platform; do
    listing secrets SHARED_TOKEN | put "repos/devantler-tech/$name/actions/organization-secrets"
  done
}
local_base
locally 0 'the inventory and declared workflow readers match' 'a local run that matches'
local_base
listing secrets STRAGGLER | put repos/devantler-tech/platform/actions/secrets
locally 1 '"name":"STRAGGLER"' 'a local run names an undeclared secret'
local_base
listing secrets SHARED_TOKEN | put repos/devantler-tech/unifi/actions/organization-secrets
locally 1 'actions-secrets: shared 1' 'a local run sees wider sharing'
local_base
variables SHARED_USER | put repos/devantler-tech/unifi/actions/organization-variables
locally 1 'actions-secrets: shared 1' "a local run sees a variable's wider sharing"
local_base
variables STRAGGLER | put repos/devantler-tech/unifi/actions/variables
locally 1 '"name":"STRAGGLER"' 'a local run names an undeclared variable'
local_base
jq -n '[{total_count: 1, secrets: [{name: "STRAGGLER", visibility: "all"}]}]' | put orgs/devantler-tech/dependabot/secrets
locally 1 '"name":"STRAGGLER"' 'a local run by an owner names an organization Dependabot secret'
local_base
touch "$(path_of orgs/devantler-tech/dependabot/secrets).fail"
locally 2 'UNKNOWN, the organization Dependabot secrets were not compared' 'a local run without an owner never reports a match'

local_base
edit '.secrets += [{"name": "ORG_REGISTRY_TOKEN", "level": "organization", "store": "dependabot",
  "repositories": ["ksail"], "one_repository": "This fixture has one intended repository.",
  "readers": ["ksail/.github/dependabot.yaml"],
  "why": "Dependabot reads another registry.", "replace": "Create a replacement token."}]'
printf '%s\n' 'registries:' '  one:' "    password: \${{secrets.REGISTRY_TOKEN}}" \
  '  two:' "    password: \${{secrets.ORG_REGISTRY_TOKEN}}" |
  put repos/devantler-tech/ksail/contents/.github/dependabot.yaml
locally 1 '"name":"ORG_REGISTRY_TOKEN"' 'a completed comparison reports a genuinely missing organization Dependabot secret'
touch "$(path_of orgs/devantler-tech/dependabot/secrets).fail"
locally 2 'actions-secrets: missing 0' 'a denied store cannot make its declarations missing'
grep -qF 'UNKNOWN, the organization Dependabot secrets were not compared' "$work/out" ||
  fail 'a denied store did not leave inventory incomplete'
if grep -qF ORG_REGISTRY_TOKEN "$work/out"; then fail 'a denied store leaked an unverified finding'; fi
listing secrets | put repos/devantler-tech/cloudflare/actions/secrets
locally 2 'actions-secrets: missing 1' 'a denied store does not hide a missing secret in a readable store'
grep -qF '"name":"DNS_TOKEN"' "$work/out" || fail 'the verified missing name was omitted'
if grep -qF ORG_REGISTRY_TOKEN "$work/out"; then fail 'a denied store leaked an unverified finding'; fi
listing secrets STRAGGLER | put repos/devantler-tech/platform/actions/secrets
locally 2 '"name":"STRAGGLER"' 'a partial local run still reports an undeclared name it can see'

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
shape '.secrets = [] | .variables = []' 'nothing'
shape 'del(.variables)' 'no list of variables'
shape '.variables = {}' 'variables that are not a list'
shape '.variables[0] = "SITE_FLAG"' 'a variable that is not an entry'
shape '.variables[0].store = "actions"' 'a variable with a store'
shape '.secrets[1].store = "variables"' 'a secret in the store of the variables'
shape '.variables[0].value = "x"' 'a field that could hold a value of a variable'
shape '.variables[0].readers = ["khoist/.github/dependabot.yaml"]' 'a variable read by a Dependabot configuration'
shape 'del(.variables[0].readers)' 'a variable with no readers'
shape '.variables[0].name = "GITHUB_REF"' 'a variable with a reserved name'
shape '.variables[0].name = "PAGES_HOST" | .variables[0].repository = "unifi" | .variables[0].readers = ["unifi/.github/workflows/pages.yaml"]' 'an environment variable that hides a repository variable'
shape '.variables[2].readers = ["khoist/.github/workflows/pull.yaml"]' 'a variable shared with a repository that has no reader'
shape '.variables += [.variables[0]]' 'a variable declared twice'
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
check 0 "$matches" 'an organization secret for one repository with a reason'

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
verify_workflow <<'CASES'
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
  permissions:{actions:"read",actions_variables:"read",dependabot_secrets:"read",environments:"read",metadata:"read",
    organization_actions_variables:"read",organization_dependabot_secrets:"read",organization_secrets:"read",
    secrets:"read"}}' >/dev/null ||
  fail 'the trust policy must stay exactly the reviewed unscoped read-only grant'

# Every variable in the names file has exactly one Crossplane resource in deploy/actions-variables/ that
# holds its value at the same level and place, and every resource there has its entry. The daily check
# proves the live sharing; this proves the two declarations never drift apart.
variables="$root/deploy/actions-variables"
(
  cd "$variables" || exit 1
  set --
  for file in *.yaml; do
    [[ -f "$file" && "$file" != kustomization.yaml ]] || continue
    set -- "$@" "$file"
  done
  yq -o=json '.resources' kustomization.yaml | jq -e --args '(. | sort) == ($ARGS.positional | sort)' "$@"
) >/dev/null ||
  fail 'deploy/actions-variables/kustomization.yaml must list exactly the files beside it'
yq -o=json '.variables' "$root/.github/actions-secrets.yaml" >"$work/vcensus.json"
for file in $(yq -r '.resources[]' "$variables/kustomization.yaml"); do yq -o=json '.' "$variables/$file"; done |
  jq -s '.' >"$work/vresources.json"
# The provider shares an organization variable by repository ID and the names file by name, so this is the
# ID of each repository one is shared with: `gh api repos/devantler-tech/<name> --jq .id` reads it. One that
# is missing here fails the parity check. The daily check compares the live sharing with the names file.
repository_ids='{"ksail":737584922}'
variables_match() {
  jq -e --slurpfile resources "$2" --argjson ids "$repository_ids" '
    def place: if .level == "organization" then
        ["organization", .name, (.repositories | map($ids[ascii_downcase] // "no ID for \(.)") | sort)]
      elif .level == "repository" then ["repository", .name, (.repository | ascii_downcase)]
      else ["unsupported", .name] end;
    def held: .spec.forProvider as $p |
      if .kind == "OrganizationActionsVariable" and $p.visibility == "selected" then
        ["organization", $p.variableName, ($p.selectedRepositoryIds | sort)]
      elif .kind == "ActionsVariable" then ["repository", $p.variableName, ($p.repository | ascii_downcase)]
      else ["unsupported", $p.variableName] end;
    def adopted: .metadata.annotations["crossplane.io/external-name"] ==
      (if .kind == "ActionsVariable" then "\(.spec.forProvider.repository):\(.spec.forProvider.variableName)"
       else .spec.forProvider.variableName end);
    ($resources[0] | all(.[]; adopted and (.spec.managementPolicies | index("Delete") | not) and
      (.spec.forProvider.value | type == "string"))) and
    (map(place) | sort) == ($resources[0] | map(held) | sort) and
    (map(place) | all(.[]; .[0] != "unsupported"))' "$1" >/dev/null 2>&1
}
variables_match "$work/vcensus.json" "$work/vresources.json" ||
  fail 'every declared variable needs exactly one matching resource in deploy/actions-variables/, and back'
while IFS=$'\t' read -r name side mutation; do
  cp "$work/vcensus.json" "$work/vcensus-mutated.json"
  cp "$work/vresources.json" "$work/vresources-mutated.json"
  jq "$mutation" "$work/v$side.json" >"$work/v$side-mutated.json.tmp" && mv "$work/v$side-mutated.json.tmp" "$work/v$side-mutated.json"
  if variables_match "$work/vcensus-mutated.json" "$work/vresources-mutated.json"; then fail "variable parity accepted $name"; fi
  cases=$((cases + 1))
done <<'CASES'
a declared variable without a resource	resources	.[1:]
a resource without a declared variable	census	.[1:]
another name	resources	.[0].spec.forProvider.variableName = "OTHER"
another repository	resources	(.[] | select(.kind == "ActionsVariable") | .spec.forProvider.repository) = "platform"
one more shared repository	resources	(.[] | select(.kind == "OrganizationActionsVariable") | .spec.forProvider.selectedRepositoryIds) += [1]
another shared repository	resources	(.[] | select(.kind == "OrganizationActionsVariable") | .spec.forProvider.selectedRepositoryIds) = [1]
a shared repository without an ID	census	(.[] | select(.level == "organization") | .repositories) = ["platform"]
every repository	resources	(.[] | select(.kind == "OrganizationActionsVariable") | .spec.forProvider.visibility) = "all"
a deleting resource	resources	.[0].spec.managementPolicies += ["Delete"]
another live variable adopted	resources	.[0].metadata.annotations["crossplane.io/external-name"] = "OTHER"
an environment variable	census	.[0].level = "environment"
CASES
echo "actions-secrets: $cases cases passed"
