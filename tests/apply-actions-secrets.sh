#!/usr/bin/env bash
# shellcheck disable=SC2016 # the expressions and jq programs are data
# Runs the real apply script against an offline stand-in for GitHub's API that keeps state: it deletes and
# narrows exactly what the declared file says, refuses everything its header says it refuses without one
# write, and stops at anything it cannot read. Also pins the workflow and the broker policy behind it.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAIL: $*" >&2
  exit 1
}
cases=0
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api && "$GH_TOKEN" == fixture ]] || exit 81
shift
method=''
silent=false
path=''
while (($# > 0)); do
  case "$1" in
  --method) method="$2" && shift 2 ;;
  --jq) [[ "$2" == .visibility ]] || exit 82; shift 2 ;;
  --input) [[ "$2" == - ]] || exit 83; shift 2 ;;
  --paginate | --slurp) shift ;;
  --silent) silent=true && shift ;;
  *) path="${1%%\?*}" && shift ;;
  esac
done
tilde='~'
file="$FIXTURES/api/${path//\//$tilde}"
refuse() { echo "gh: LEAKED_NAME ($1)" >&2; exit 1; }
[[ ! -e "$file.fail" ]] || refuse 'HTTP 403'
[[ "$method" == GET ]] || echo "$method $path" >>"$FIXTURES/writes"
[[ "$method" == GET || ! -e "$FIXTURES/ignore-writes" ]] || exit 0
case "$method $path" in
'GET repos/'*/tarball)
  repository="${path#repos/devantler-tech/}"
  tree="$FIXTURES/tree/${repository%/tarball}"
  [[ -e "$tree" ]] || refuse 'HTTP 404'
  if [[ -f "$tree" ]]; then cat "$tree"; else tar -czf - -C "$tree" top; fi
  ;;
'GET repos/'*/commits)
  repository="${path#repos/devantler-tech/}"
  [[ ! -e "$FIXTURES/tree/${repository%/commits}.empty" ]] || refuse 'HTTP 409'
  ;;
'GET '*)
  [[ -e "$file" ]] || refuse 'HTTP 404'
  if [[ "$silent" == false ]]; then
    case "$(jq -r type "$file")" in
    object) jq -r .visibility "$file" ;;
    *) cat "$file" ;;
    esac
  fi
  ;;
'DELETE '*)
  [[ -e "$file" ]] || refuse 'HTTP 404'
  rm "$file"
  ;;
'PUT '*/repositories | 'PATCH orgs/'*)
  jq -c . >"$FIXTURES/body"
  jq -e --arg method "$method" 'if $method == "PUT" then keys == ["selected_repository_ids"] else
    keys == ["selected_repository_ids", "visibility"] and .visibility == "selected" end' "$FIXTURES/body" >/dev/null || refuse 'HTTP 422'
  echo "$(jq -c . "$FIXTURES/body")" >>"$FIXTURES/writes"
  target="${file%~repositories}"
  jq '.visibility = "selected"' "$target" >"$target.new" && mv "$target.new" "$target"
  jq -s '.[0].selected_repository_ids as $ids | [.[1][0].repositories[] | select(.id | IN($ids[]))] |
    [{total_count: length, repositories: .}]' "$FIXTURES/body" "$FIXTURES/api/installation~repositories" >"$target~repositories"
  ;;
*) exit 84 ;;
esac
STUB
# A search that breaks must never look like a search that found nothing.
cat >"$work/bin/grep" <<'STUB'
#!/usr/bin/env bash
[[ "$1" != -Eaiq || ! -e "$FIXTURES/broken-search" ]] || exit 2
exec /usr/bin/grep "$@"
STUB
chmod +x "$work/bin/gh" "$work/bin/grep"
put() { local tilde='~'; cat >"$work/api/${1//\//$tilde}"; }
file_of() { local tilde='~'; printf '%s/%s' "$work/api" "${1//\//$tilde}"; }
repositories=(.github cloudflare fleet-gitops homebrew-tap khoist ksail monorepo platform unifi wedding-app)
# shares <path> <repository>...: the repositories an organization name is shared with.
shares() {
  jq '[.[0].repositories[] | select(.name | IN($ARGS.positional[]))] | [{total_count: length, repositories: .}]' \
    "$work/api/installation~repositories" --args "${@:2}" | put "$1/repositories"
}
# workflow <repository> <text>: a workflow in that repository.
workflow() {
  mkdir -p "$work/tree/$1/top/.github/workflows"
  printf '%s\n' "$2" >"$work/tree/$1/top/.github/workflows/case.yaml"
}
mkdir -p "$work/api" "$work/tree" "$work/manifests"
printf '%s\n' "${repositories[@]}" | jq -R . | jq -s '[to_entries[] | {id: (.key + 100), name: .value, owner: {login: "devantler-tech"},
  archived: false, private: (.value == "fleet-gitops")}] + [{id: 99, name: "archived-fixture", owner: {login: "devantler-tech"},
  archived: true, private: false}] | [{total_count: length, repositories: .}]' | put installation/repositories
for repository in "${repositories[@]}"; do
  workflow "$repository" 'name: nothing'
  printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' "    name: $repository" >"$work/manifests/$repository.yaml"
done
mv "$work/manifests/.github.yaml" "$work/manifests/dot-github.yaml"
# One leftover of each kind, and two entries at organization level that stay.
for path in repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY repos/devantler-tech/unifi/dependabot/secrets/OLD_DEPENDABOT \
  repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE repos/devantler-tech/khoist/environments/pre%20view/secrets/OLD_ENVIRONMENT; do
  echo '{"value": "LEAKED_VALUE"}' | put "$path"
done
echo '{"visibility": "selected"}' | put orgs/devantler-tech/actions/secrets/OLD_SHARED
shares orgs/devantler-tech/actions/secrets/OLD_SHARED ksail cloudflare
echo '{"visibility": "selected"}' | put orgs/devantler-tech/actions/secrets/KEPT_TOKEN
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail platform
echo '{"visibility": "all", "value": "LEAKED_VALUE"}' | put orgs/devantler-tech/actions/variables/KEPT_USER
shares orgs/devantler-tech/actions/variables/KEPT_USER
cat >"$work/declared.yaml" <<'YAML'
secrets:
  - name: KEPT_TOKEN
    level: organization
    store: actions
    repositories: [ksail, platform]
    readers: [ksail/.github/workflows/case.yaml, platform/.github/workflows/case.yaml]
    why: Two repositories publish with it.
    replace: Create a new one.
variables:
  - name: KEPT_USER
    level: organization
    repositories: [ksail, platform]
    readers: [ksail/.github/workflows/case.yaml, platform/.github/workflows/case.yaml]
    why: Two repositories sign in with it.
    replace: Enter the name of the account.
remove: []
YAML
for name in api tree; do mv "$work/$name" "$work/$name.base"; done
mv "$work/declared.yaml" "$work/declared.base"
reset() {
  rm -rf "$work/api" "$work/tree" "$work/writes" "$work/ignore-writes" "$work/broken-search"
  for name in api tree; do cp -R "$work/$name.base" "$work/$name"; done
  cp "$work/declared.base" "$work/declared.yaml"
}
edit() { yq -i "$1" "$work/declared.yaml"; }
# remove <fields>: lists one more name to remove.
remove() { edit ".remove += [{$1, \"confirmed\": \"2026-11-29\", \"why\": \"Its last reader is gone.\"}]"; }
old_repository='"name": "OLD_REPOSITORY", "level": "repository", "store": "actions", "repository": "unifi"'
old_dependabot='"name": "OLD_DEPENDABOT", "level": "repository", "store": "dependabot", "repository": "unifi"'
old_variable='"name": "OLD_VARIABLE", "level": "repository", "repository": "unifi"'
old_environment='"name": "OLD_ENVIRONMENT", "level": "environment", "store": "actions", "repository": "khoist", "environment": "pre view"'
old_shared='"name": "OLD_SHARED", "level": "organization", "store": "actions"'
settled() { edit 'del(.variables[0])'; } # nothing left to narrow
change() {
  jq "$2" "$(file_of "$1")" >"$work/change.json"
  mv "$work/change.json" "$(file_of "$1")"
}
# run <exit status> <line the output must have> <writes, separated by ;> <case>
run() {
  local status=0 writes=''
  PATH="$work/bin:$PATH" FIXTURES="$work" GH_TOKEN=fixture ACTIONS_SECRETS_DECLARED="$work/declared.yaml" \
    ACTIONS_SECRETS_MANIFESTS="$work/manifests" "${BASH:-bash}" "$root/scripts/apply-actions-secrets.sh" >"$work/out" 2>&1 || status=$?
  [[ "$status" == "$1" ]] || { cat "$work/out" >&2; fail "$4: expected exit $1, got $status"; }
  grep -Fxq -- "apply-actions-secrets: $2" "$work/out" || { cat "$work/out" >&2; fail "$4: missing '$2'"; }
  [[ ! -e "$work/writes" ]] || writes="$(paste -sd ';' "$work/writes")"
  [[ "$writes" == "$3" ]] || fail "$4: expected the writes '$3', got '$writes'"
  if grep -Eq 'LEAKED|fleet-gitops' "$work/out"; then cat "$work/out" >&2; fail "$4: printed a value, an error or a private repository"; fi
  cases=$((cases + 1))
}
refused() { run 1 "REFUSED, $1" '' "$2"; }
stopped() { run 2 "$1" '' "$2"; }

# --- What it applies ---------------------------------------------------------------
user=orgs/devantler-tech/actions/variables/KEPT_USER
narrowed="PATCH $user;{\"visibility\":\"selected\",\"selected_repository_ids\":[105,107]}"
reset
settled
run 0 '0 change(s) applied' '' 'nothing to do'
while IFS='|' read -r fields path; do
  reset
  settled
  remove "$fields"
  run 0 '1 change(s) applied' "DELETE $path" "deletes $path"
  [[ ! -e "$(file_of "$path")" ]] || fail "$path is still there"
  run 0 '0 change(s) applied' "DELETE $path" "leaves $path alone once it is gone"
done <<CASES
$old_repository|repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY
$old_dependabot|repos/devantler-tech/unifi/dependabot/secrets/OLD_DEPENDABOT
$old_variable|repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE
$old_environment|repos/devantler-tech/khoist/environments/pre%20view/secrets/OLD_ENVIRONMENT
$old_shared|orgs/devantler-tech/actions/secrets/OLD_SHARED
CASES
reset
run 0 'narrowed the organization name KEPT_USER' "$narrowed" 'narrows a variable that every repository sees'
run 0 '0 change(s) applied' "$narrowed" 'leaves a narrowed variable alone'
reset
change "$user" '.visibility = "selected"'
shares "$user" ksail platform unifi
run 0 '1 change(s) applied' "PUT $user/repositories;{\"selected_repository_ids\":[105,107]}" 'narrows a selected variable'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail platform unifi
run 0 '1 change(s) applied' 'PUT orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories;{"selected_repository_ids":[105,107]}' 'narrows a secret'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail
run 0 '0 change(s) applied' '' 'never shares a secret with one more repository'
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN ksail unifi
run 0 '1 change(s) applied' 'PUT orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories;{"selected_repository_ids":[105]}' 'narrows without adding a repository'
reset
settled
rm "$(file_of orgs/devantler-tech/actions/secrets/KEPT_TOKEN)"
run 0 '0 change(s) applied' '' 'a declared secret that does not exist'
reset
settled
remove "$old_repository"
remove "$old_variable"
run 0 '2 change(s) applied' 'DELETE repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY;DELETE repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE' 'two removals'
reset
settled
remove "$old_repository"
rm -rf "$work/tree/unifi"
touch "$work/tree/unifi.empty"
run 0 '1 change(s) applied' 'DELETE repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY' 'a repository without a commit reads nothing'

# --- What it refuses ---------------------------------------------------------------
# A reader, in every form an expression can have.
while IFS= read -r text; do
  reset
  settled
  remove "$old_repository"
  remove "$old_variable"
  workflow unifi "$text"
  refused 'the repository name OLD_REPOSITORY is still read in unifi' "a secret read as $text"
done <<'FORMS'
  TOKEN: ${{ secrets.OLD_REPOSITORY }}
  TOKEN: ${{secrets.old_repository}}
  TOKEN: ${{ Secrets . OLD_REPOSITORY }}
  TOKEN: ${{ secrets['OLD_REPOSITORY'] }}
  TOKEN: ${{ secrets[ 'OLD_REPOSITORY' ] }}
  if: secrets.OLD_REPOSITORY != ''
  # TOKEN: ${{ secrets.OLD_REPOSITORY }}
FORMS
reset
settled
remove "$old_repository"
workflow unifi $'  TOKEN: ${{ github.ref == \'x\' && secrets\n    .OLD_REPOSITORY }}'
refused 'the repository name OLD_REPOSITORY is still read in unifi' 'a secret read over two lines'
reset
settled
remove "$old_variable"
workflow unifi '  if: vars.OLD_VARIABLE'
refused 'the repository name OLD_VARIABLE is still read in unifi' 'a variable that is still read'
reset
settled
remove "$old_dependabot"
mkdir -p "$work/tree/unifi/top/.github"
printf '    password: ${{secrets.OLD_DEPENDABOT}}' >"$work/tree/unifi/top/.github/dependabot.yml"
refused 'the repository name OLD_DEPENDABOT is still read in unifi' 'a name that Dependabot still reads'
for path in action.yml actions/one/action.yaml .github/actions/one/action.yaml .github/workflows/other.yml; do
  reset
  settled
  remove "$old_repository"
  mkdir -p "$(dirname "$work/tree/unifi/top/$path")"
  printf 'x: ${{ secrets.OLD_REPOSITORY }}' >"$work/tree/unifi/top/$path"
  refused 'the repository name OLD_REPOSITORY is still read in unifi' "a reader at $path"
done
reset
settled
remove "$old_repository"
printf 'name: x' >"$work/tree/unifi/top/.github/workflows/a.yaml"
printf '%s' '  y: ${{ secrets.OLD_REPOSITORY' >"$work/tree/unifi/top/.github/workflows/b.yaml"
printf '%s' 'EVEN: longer' >"$work/tree/unifi/top/.github/workflows/c.yaml"
refused 'the repository name OLD_REPOSITORY is still read in unifi' 'a reader in a file without a last newline'
reset
settled
remove "$old_repository"
printf '\377\376 \000 ${{ secrets.OLD_REPOSITORY }}' >"$work/tree/unifi/top/.github/workflows/a.yaml"
refused 'the repository name OLD_REPOSITORY is still read in unifi' 'a reader in a file that is not text'
# What is not a reader of it.
while IFS= read -r text; do
  reset
  settled
  remove "$old_repository"
  workflow unifi "$text"
  run 0 '1 change(s) applied' 'DELETE repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY' "a file with $text"
done <<'FORMS'
  TOKEN: ${{ secrets.OLD_REPOSITORY_2 }}
  TOKEN: ${{ secrets.VERY_OLD_REPOSITORY }}
  TOKEN: ${{ secrets.OLD_REPOSITORY-2 }}
  TOKEN: ${{ my_secrets.OLD_REPOSITORY }}
  TOKEN: ${{ vars.OLD_REPOSITORY }}
  run: echo "$OLD_REPOSITORY"
  # This needs no secrets, and a fork gets no repository secrets.
FORMS
reset
settled
remove "$old_shared"
workflow cloudflare '  x: ${{ secrets.OLD_SHARED }}'
refused 'the organization name OLD_SHARED is still read in cloudflare' 'an organization name that one of its repositories reads'
reset
settled
remove "$old_shared"
workflow unifi '  x: ${{ secrets.OLD_SHARED }}'
run 0 '1 change(s) applied' 'DELETE orgs/devantler-tech/actions/secrets/OLD_SHARED' 'an organization name that another repository has its own of'
for visibility in all private; do
  reset
  settled
  remove "$old_shared"
  change orgs/devantler-tech/actions/secrets/OLD_SHARED ".visibility = \"$visibility\""
  workflow fleet-gitops '  x: ${{ secrets.OLD_SHARED }}'
  refused 'the organization name OLD_SHARED is still read in a private repository' "a private reader of a name shared with $visibility repositories"
done
reset
settled
remove "$old_repository"
workflow .github '  x: ${{ secrets.OLD_REPOSITORY }}'
refused 'the repository name OLD_REPOSITORY is still read in .github' 'a name that a shared workflow reads'
reset
workflow unifi '  x: ${{ vars.KEPT_USER }}'
refused 'the organization name KEPT_USER is still read in unifi' 'narrowing a name that a repository still reads'
reset
workflow ksail '  x: ${{ vars.KEPT_USER }}'
run 0 '1 change(s) applied' "$narrowed" 'narrowing a name that a kept repository reads'
# A repository that can read a name without saying it.
while IFS= read -r text; do
  reset
  settled
  remove "$old_repository"
  workflow unifi "$text"
  refused 'the repository name OLD_REPOSITORY may be read in unifi, which reads names that only a run knows' "a file with $text"
done <<'FORMS'
  x: ${{ toJSON(secrets) }}
  x: ${{ tojson( secrets ) }}
  x: ${{ secrets[matrix.name] }}
  x: ${{ secrets[format('OLD_{0}', matrix.name)] }}
  x: ${{ join(secrets.*, ',') }}
FORMS
while IFS= read -r text; do
  reset
  settled
  remove "$old_repository"
  workflow unifi "$text"
  refused 'the repository name OLD_REPOSITORY may be read through unifi, which hands every secret to another workflow' "a file with $text"
done <<'FORMS'
    secrets: inherit
    "secrets": "inherit"
FORMS
reset
settled
remove "$old_variable"
workflow unifi '    secrets: inherit'
run 0 '1 change(s) applied' 'DELETE repos/devantler-tech/unifi/actions/variables/OLD_VARIABLE' 'a variable is not inherited with the secrets'
# One refusal, and nothing at all changes.
reset
remove "$old_repository"
remove "$old_shared"
workflow ksail '  x: ${{ secrets.OLD_SHARED }}'
refused 'the organization name OLD_SHARED is still read in ksail' 'one refusal among several changes'
grep -Fxq 'apply-actions-secrets: nothing was changed' "$work/out" || fail 'a refusal must say that nothing was changed'
reset
settled
change orgs/devantler-tech/actions/secrets/KEPT_TOKEN '.visibility = "all"'
refused 'the organization name KEPT_TOKEN is shared by visibility, and narrowing a secret needs its value again' 'a secret shared with all repositories'
change orgs/devantler-tech/actions/secrets/KEPT_TOKEN '.visibility = "private"'
refused 'the organization name KEPT_TOKEN would reach no repository at all' 'a secret shared with private repositories'
reset
settled
shares orgs/devantler-tech/actions/secrets/KEPT_TOKEN unifi
refused 'the organization name KEPT_TOKEN would reach no repository at all' 'narrowing to nothing'
reset
settled
for number in 1 2 3 4 5; do
  echo '{}' | put "repos/devantler-tech/unifi/actions/secrets/OLD_$number"
  remove "\"name\": \"OLD_$number\", \"level\": \"repository\", \"store\": \"actions\", \"repository\": \"unifi\""
done
cp "$work/declared.yaml" "$work/five.yaml"
remove "$old_repository"
refused '6 changes are more than the 5 that one run may make' 'six changes'
cp "$work/five.yaml" "$work/declared.yaml"
five="$(for number in 1 2 3 4 5; do echo "DELETE repos/devantler-tech/unifi/actions/secrets/OLD_$number"; done | paste -sd ';' -)"
run 0 '5 change(s) applied' "$five" 'five changes'

# --- What stops it ------------------------------------------------------------------
shape() {
  reset
  remove "$old_repository"
  edit "$1"
  stopped 'the declared file is not valid' "$2"
}
prod='{"name": "SOPS_AGE_KEY", "level": "environment", "store": "actions", "repository": "platform", "environment": "prod", "confirmed": "2026-11-29", "why": "Its last reader is gone."}'
shape ".remove[0] = $prod" "a name in the platform's production environment"
shape ".remove[0] = ($prod | .environment = \"Prod\")" 'the production environment in another case'
shape ".remove[0] = ($prod | .repository = \"Platform\")" 'the platform in another case'
shape ".remove[0] = ($prod | del(.store))" 'a variable in the production environment'
shape '.remove[0].name = "KEPT_TOKEN" | .remove[0].level = "organization" | del(.remove[0].repository)' 'a name that is still declared'
shape '.remove[0] = {"name": "KEPT_USER", "level": "organization", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a variable that is still declared'
shape '.secrets[0] = {"name": "OLD_REPOSITORY", "level": "repository", "store": "actions", "repository": "unifi", "readers": ["unifi/.github/workflows/case.yaml"], "why": "It is still needed.", "replace": "Create a new one."} | .remove[0].repository = "UNIFI"' 'a declared name in another case'
shape 'del(.remove)' 'no list'
shape '.remove = {}' 'a list that is not one'
shape '.remove[0] = "OLD_REPOSITORY"' 'an entry that is a name only'
shape 'del(.remove[0].confirmed)' 'a removal that nobody confirmed'
shape '.remove[0].confirmed = "yes"' 'a confirmation without a day'
shape 'del(.remove[0].why)' 'a removal without a reason'
shape '.remove[0].why = "x"' 'a removal with an empty reason'
shape '.remove[0].store = "codespaces"' 'another store'
shape '.remove[0].store = "variables"' 'the store of the variables'
shape '.remove[0].level = "enterprise"' 'another level'
shape 'del(.remove[0].repository)' 'a repository name without its repository'
shape '.remove[0].environment = "prod"' 'a repository name with an environment'
shape '.remove[0].name = "old"' 'a lower-case name'
shape '.remove[0].name = "OLD/../X"' 'a path as a name'
shape '.remove[0].repository = ".."' 'a path as a repository'
shape '.remove[0].repository = "a/b"' 'a repository with a slash'
shape '.remove[0] = {"name": "X_X", "level": "environment", "store": "dependabot", "repository": "unifi", "environment": "x", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a Dependabot environment'
shape '.remove[0] = {"name": "X_X", "level": "environment", "store": "actions", "repository": "unifi", "environment": "a/b", "confirmed": "2026-11-29", "why": "Its last reader is gone."}' 'a path as an environment'
shape '.remove += [.remove[0]]' 'the same removal twice'
shape '.remove[0].value = "x"' 'a field that could hold a value'
reset
rm "$work/declared.yaml"
stopped 'the declared file is not valid' 'no declared file'
old=repos/devantler-tech/unifi/actions/secrets/OLD_REPOSITORY
while IFS='|' read -r path reason; do
  reset
  remove "$old_repository"
  touch "$(file_of "$path").fail"
  stopped "$reason" "an unreadable $path"
done <<CASES
installation/repositories|a list of repositories could not be read
$old|a name could not be looked up
$user|a name could not be looked up
orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories|a list of repositories could not be read
repos/devantler-tech/unifi/tarball|a repository could not be read
repos/devantler-tech/.github/tarball|a repository could not be read
CASES
reset
remove "$old_repository"
rm -rf "$work/tree/unifi"
touch "$(file_of repos/devantler-tech/unifi/commits).fail"
stopped 'a repository could not be read' 'a repository that neither its files nor its commits show'
reset
remove "$old_repository"
rm -rf "$work/tree/unifi"
stopped 'a repository could not be read' 'a repository with commits and no archive'
reset
remove "$old_repository"
rm -rf "$work/tree/unifi"
echo 'not an archive' >"$work/tree/unifi"
stopped 'a repository could not be read' 'an archive that cannot be opened'
for path in installation/repositories orgs/devantler-tech/actions/secrets/KEPT_TOKEN/repositories; do
  reset
  change "$path" '.[0].total_count += 1'
  stopped 'a list of repositories could not be read' "an incomplete $path"
  reset
  echo '[]' | put "$path"
  stopped 'a list of repositories could not be read' "an empty answer for $path"
done
reset
change installation/repositories '.[0].repositories |= map(select(.name != "wedding-app")) | .[0].total_count -= 1'
stopped 'the list of repositories does not cover every declared repository' 'a list that misses a repository'
reset
change installation/repositories '.[0].repositories[0].owner.login = "outside"'
stopped 'the list of repositories is not usable' 'a repository of another owner'
reset
change "$user" '.visibility = "new"'
stopped 'an organization name has an unknown visibility' 'an unknown visibility'
reset
rm "$work/manifests/unifi.yaml"
stopped 'the repository manifests do not declare enough repositories to check the list' 'too few repository manifests'
printf '%s\n' 'kind: Repository' 'spec:' '  forProvider:' '    name: unifi' >"$work/manifests/unifi.yaml"
reset
remove "$old_repository"
touch "$work/broken-search"
stopped 'a repository could not be searched' 'a search that breaks'
# A change that did not happen is never reported as one.
reset
settled
remove "$old_repository"
touch "$work/ignore-writes"
run 2 'the repository name OLD_REPOSITORY is still there' "DELETE $old" 'a deletion that did nothing'
reset
touch "$work/ignore-writes"
run 2 'the organization name KEPT_USER is not shared as asked' "PATCH $user" 'a narrowing that did nothing'

# --- The workflow and its token ------------------------------------------------------
yq -o=json '.' "$root/.github/workflows/actions-secrets-apply.yaml" >"$work/workflow.json"
verify() {
  jq -e '
    def normalized: gsub("\\s+";" ") | sub(" $";"");
    (.on | keys == ["push","workflow_dispatch"]) and .on.push.branches == ["main"] and
    (.on.push | keys == ["branches","paths"]) and (.on.workflow_dispatch | IN(null, {})) and .permissions == {} and
    .concurrency == {group:"actions-secrets-apply","cancel-in-progress":false} and
    (.jobs | keys == ["actions-secrets-apply"]) and (.jobs["actions-secrets-apply"] |
    (.if | normalized) == "github.repository == '\''devantler-tech/.github'\'' && github.ref == '\''refs/heads/main'\''" and
    .permissions == {contents:"read","id-token":"write"} and (.steps | length) == 3 and
    .env == null and .container == null and .services == null and
    (.steps[0].uses | test("^actions/checkout@[0-9a-f]{40}$")) and
    .steps[0].with == {ref:"${{ github.workflow_sha }}","persist-credentials":false} and
    (.steps[1].uses | test("^octo-sts/action@[0-9a-f]{40}$")) and
    .steps[1].with == {domain:"sts.platform.devantler.tech",scope:"devantler-tech",identity:"actions-secrets-apply"} and
    .steps[2].env == {GH_TOKEN:"${{ steps.app-token.outputs.token }}"} and
    .steps[2].run == "bash scripts/apply-actions-secrets.sh" and
    all(.steps[]; .if == null and .["continue-on-error"] == null)) and
    ([.. | strings | select(test("\\{\\{[^}]*(secrets|inputs|event)[^}]*\\}\\}"; "i"))] | length) == 0
  ' "$1" >/dev/null 2>&1
}
verify "$work/workflow.json" || fail 'the workflow lost its reviewed boundary'
while IFS=$'\t' read -r name mutation; do
  jq "$mutation" "$work/workflow.json" >"$work/mutated.json"
  if verify "$work/mutated.json"; then fail "accepted $name"; fi
  cases=$((cases + 1))
done <<'CASES'
any branch	.jobs["actions-secrets-apply"].if="true"
a pull request trigger	.on.pull_request={}
a schedule	.on.schedule=[{"cron":"0 0 * * *"}]
pushes to any branch	.on.push={"paths":["x"]}
an input	.on.workflow_dispatch={"inputs":{"name":{"type":"string"}}}
mutable source	.jobs["actions-secrets-apply"].steps[0].with.ref="main"
persisted token	.jobs["actions-secrets-apply"].steps[0].with["persist-credentials"]=true
another checkout	.jobs["actions-secrets-apply"].steps[0].uses="actions/checkout@v7"
another identity	.jobs["actions-secrets-apply"].steps[1].with.identity="governance-audits"
another script	.jobs["actions-secrets-apply"].steps[2].run="bash scripts/other.sh"
another file	.jobs["actions-secrets-apply"].steps[2].env.ACTIONS_SECRETS_DECLARED="/tmp/x"
another owner	.jobs["actions-secrets-apply"].env={ACTIONS_SECRETS_OWNER:"x"}
an ignored result	.jobs["actions-secrets-apply"].steps[2]["continue-on-error"]=true
a wider job	.jobs["actions-secrets-apply"].permissions.actions="write"
one more step	.jobs["actions-secrets-apply"].steps += [{"run":"true"}]
one more job	.jobs.other={"runs-on":"ubuntu-latest"}
overlapping runs	.concurrency["cancel-in-progress"]=true
a stored secret	.jobs["actions-secrets-apply"].steps[2].name="${{ secrets.X }}"
CASES
yq -o=json '.' "$root/.github/chainguard/actions-secrets-apply.sts.yaml" | jq -e '. == {
  issuer:"https://token.actions.githubusercontent.com", subject:"repo:devantler-tech/.github:ref:refs/heads/main",
  claim_pattern:{repository_owner_id:"178524219",
    job_workflow_ref:"devantler-tech/\\.github/\\.github/workflows/actions-secrets-apply\\.yaml@refs/heads/main"},
  permissions:{actions_variables:"write",contents:"read",dependabot_secrets:"write",environments:"write",metadata:"read",
    organization_actions_variables:"write",organization_dependabot_secrets:"write",organization_secrets:"write",
    secrets:"write"}}' >/dev/null || fail 'the trust policy must stay exactly the reviewed grant'
echo "apply-actions-secrets: $cases cases passed"
