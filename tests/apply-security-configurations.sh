#!/usr/bin/env bash
# Pins the security configuration reconciler against an offline stand-in for GitHub.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apply="$repo_root/scripts/apply-security-configurations.sh"
declared="$repo_root/organization-security-configurations"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "apply-security-configurations test: $*" >&2
  [ ! -f "$tmp/out" ] || cat "$tmp/out" >&2
  exit 1
}

# The stand-in keeps everything in $STATE and every write in $WRITES. Like GitHub, it fills a feature that a
# new configuration doesn't name with `disabled`, leaves two features out of its answers, repeats the
# configuration's id for each reviewer, keeps what a correction leaves out, and moves a repository away from
# the configuration it had. ADVANCED is what it says about the features for private repositories. FAIL names a
# call that fails, SLOW leaves an attachment unfinished, IGNORE_WRITE stores nothing, SIDE_EFFECT changes one
# more feature with a correction, and EXTRA_FEATURE is a feature that GitHub adds later.
mkdir "$tmp/bin" "$tmp/dir"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
base=orgs/fix/code-security/configurations
scan=orgs/fix/code-scanning/ai-scan
[ "$1" = api ] || exit 9
shift
case "${FAIL-}" in ?*) [[ "$*" != *"$FAIL"* ]] || { echo "HTTP 403: refused" >&2; exit 1; } ;; esac
change() {
  [ "${IGNORE_WRITE-}" != 1 ] || return 0
  jq "$@" "$STATE" >"$STATE.next" && mv "$STATE.next" "$STATE"
}
answer='del(.code_security, .secret_protection)
  | if .secret_scanning_delegated_bypass_options then
      .id as $id | .secret_scanning_delegated_bypass_options.reviewers[].security_configuration_id = $id else . end'
case "$*" in
"$scan") jq .ai "$STATE" ;;
"-X PATCH $scan --input "*)
  jq -c '{ai: .}' "$5" >>"$WRITES"
  change --slurpfile body "$5" '.ai += $body[0]'
  ;;
"--paginate orgs/fix/repos?type=public&per_page=100") jq .repositories "$STATE" ;;
"--paginate $base?per_page=100") jq ".configurations | map($answer)" "$STATE" ;;
"$base/defaults") jq '[.defaults[] | {default_for_new_repos: .for, configuration: {id}}]' "$STATE" ;;
"-X PUT $base/"*"/defaults --input "*)
  id="${3#"$base/"}"
  jq -c '{default: .}' "$5" >>"$WRITES"
  change --argjson id "${id%%/*}" --slurpfile body "$5" '.defaults = [{id: $id, for: $body[0].default_for_new_repos}]'
  ;;
"--paginate $base/"*"/repositories?per_page=100"*)
  id="${2#"$base/"}"
  jq --argjson id "${id%%/*}" '[.attached[] | select(.id == $id) | {status, repository: {name}}]' "$STATE"
  ;;
"$base/"[0-9]*) jq -e --argjson id "${1##*/}" ".configurations[] | select(.id == \$id) | $answer" "$STATE" ;;
"-X POST $base --input "*)
  jq -c '{create: .}' "$5" >>"$WRITES"
  # shellcheck disable=SC2016
  change --slurpfile body "$5" '.configurations += [{id: ((env.NEW_ID // "9") | tonumber), target_type: "organization",
    advanced_security: (env.ADVANCED // "disabled"), dependency_graph: "enabled", dependabot_alerts: "disabled",
    secret_scanning: "disabled"} + $body[0]
    + (if env.EXTRA_FEATURE == "1" then {new_feature: "disabled"} else {} end)]'
  jq '.configurations[-1]' "$STATE"
  ;;
"-X PATCH $base/"*)
  jq -c '{update: .}' "$5" >>"$WRITES"
  change --argjson id "${3##*/}" --slurpfile body "$5" '.configurations |= map(if .id == $id then . + $body[0]
    + (if env.SIDE_EFFECT == "1" then {secret_scanning: "disabled"} else {} end) else . end)'
  ;;
"-X POST $base/"*"/attach --input "*)
  id="${3#"$base/"}"
  jq -c '{attach: .}' "$5" >>"$WRITES"
  change --argjson id "${id%%/*}" --slurpfile body "$5" '.repositories as $all
    | ([$all[] | select(.id | IN($body[0].selected_repository_ids[])) | .name]) as $names
    | .attached |= map(select(.name | IN($names[]) | not))
    | .attached += ($names | map({id: $id, name: ., status: (if env.SLOW == "1" then "attaching" else "attached" end)}))'
  ;;
*)
  echo "fake gh: unexpected call: $*" >&2
  exit 9
  ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export STATE="$tmp/state" WRITES="$tmp/writes" PATH="$tmp/bin:$PATH" ATTEMPTS=2 INTERVAL=0

# change <file> <jq filter> [jq arguments]
change() {
  local file="$1" filter="$2"
  shift 2
  jq "$@" "$filter" "$file" >"$tmp/next"
  mv "$tmp/next" "$file"
}
# reset [jq filter]: one other configuration, which `one` has. The only file is own.json, for one and two.
reset() {
  jq -n '{configurations: [{id: 1, name: "Recommended", target_type: "global", code_scanning_default_setup: "enabled"}],
    attached: [{id: 1, name: "one", status: "enforced"}], defaults: [{id: 1, for: "all"}],
    ai: {pr_scan: "enabled", repository_scan: "enabled"},
    repositories: (["one", "two", "three"] | to_entries
      | map({id: (.key + 101), name: .value, private: false, archived: false}))} | '"${1:-.}" >"$STATE"
  : >"$WRITES"
  rm -f "$tmp/dir/"*.json
  declare_own '"one", "two"'
}
# declare_own <repositories>: the real file, with a name and repositories of the test's own.
declare_own() {
  jq '.name = "Own" | .repositories = ['"$1"']' "$declared/own-codeql-scan.json" >"$tmp/dir/own.json"
}
# declare_strict: the real file, which names no repository.
declare_strict() { jq '.name = "Strict"' "$declared/github-strict.json" >"$tmp/dir/strict.json"; }
# expect <exit code> <text>: one run. Its exit code is the last line of the output.
expect() {
  { bash "$apply" --org fix --dir "$tmp/dir" 2>&1 && echo "exit 0" || echo "exit $?"; } >"$tmp/out"
  [ "$(tail -n 1 "$tmp/out")" = "exit $1" ] || fail "the last line should be: exit $1"
  grep -qF -- "$2" "$tmp/out" || fail "the output does not contain: $2"
}
unattached() { ! grep -q '"attach"' "$WRITES" || fail "$1, but a repository was attached"; }
unwritten() { [ ! -s "$WRITES" ] || fail "$1, but something was written"; }
wrote() { jq -se "$1" "$WRITES" >/dev/null || fail "$2"; }

# A new configuration gets every value in the file, and exactly the named repositories get it.
reset
expect 0 "CREATED  own.json (configuration 9)"
grep -qF "one was: Recommended" "$tmp/out" || fail "the configuration it had before is not in the log"
grep -qF "two was: no configuration" "$tmp/out" || fail "a repository without a configuration is not in the log"
grep -qxF "ATTACHED two" "$tmp/out" || fail "two was not attached"
jq 'del(.repositories, .default_for_new_repos)' "$tmp/dir/own.json" >"$tmp/body"
jq -se '.[0] == .[1].create' "$tmp/body" <(head -n 1 "$WRITES") >/dev/null || fail "the file was not sent as it is"
wrote '.[1].attach == {scope: "selected", selected_repository_ids: [101, 102]}' "other repositories were attached"

# A second run changes nothing, and a new name is the only one attached.
: >"$WRITES"
expect 0 "IN-SYNC  own.json (configuration 9)"
unwritten "everything already matched"
declare_own '"one", "three", "two"'
expect 0 "ATTACHED three"
wrote '. == [{attach: {scope: "selected", selected_repository_ids: [103]}}]' "more than the new repository was written"

# A repository that no file names any more stops the run, also when the configuration needs a correction,
# because that would reach the repository.
: >"$WRITES"
declare_own '"one", "two"'
expect 2 "Own is attached to a repository that is in no file: three"
change "$STATE" '.configurations[1].secret_scanning = "disabled"'
expect 2 "Own is attached to a repository that is in no file: three"
unwritten "a repository was in no file"

# "others" is every active public repository that no file lists. It takes over the one that lost its place,
# and new repositories get it. A private one that has it already is neither attached nor named.
declare_strict
change "$STATE" '.repositories += [{id: 104, name: "old", private: false, archived: true}]'
NEW_ID=10 expect 0 "three was: Own"
grep -qxF "ATTACHED three" "$tmp/out" || fail "three was not moved"
grep -qxF "DEFAULT  all" "$tmp/out" || fail "new repositories don't get it"
wrote 'map(.attach // empty | .selected_repository_ids) == [[103]] and any(.default == {default_for_new_repos: "all"})' \
  "another repository was attached"
change "$STATE" '.attached += [{id: 10, name: "secret", status: "enforced"}]'
: >"$WRITES"
expect 0 "IN-SYNC  strict.json (configuration 10)"
grep -qF "strict.json also reaches 1 that this list leaves out" "$tmp/out" || fail "the private repository is not counted"
! grep -qF secret "$tmp/out" || fail "the name of a private repository is in the log"
unwritten "everything already matched"

# A setting that someone changed by hand is set back, and only that one is sent.
change "$STATE" '(.configurations[] | select(.id == 10)).secret_scanning_generic_secrets_push_protection = "enabled"'
expect 0 "UPDATED  strict.json (configuration 10)"
wrote '. == [{update: {secret_scanning_generic_secrets_push_protection: "disabled"}}]' "more than the change was sent"
change "$STATE" '.defaults = [{id: 1, for: "all"}]'
expect 0 "default for new repositories was: none"
for effect in IGNORE_WRITE SIDE_EFFECT; do
  change "$STATE" '(.configurations[] | select(.id == 10)).dependabot_reachability = "disabled"'
  export "$effect=1"
  expect 1 "MISMATCH strict.json: configuration 10 did not read back as sent"
  unset "$effect"
  expect 0 "UPDATED  strict.json (configuration 10)"
done
change "$STATE" '.defaults = []'
IGNORE_WRITE=1 expect 1 "MISMATCH strict.json: the default for new repositories is still none"

# A feature that GitHub adds stops the run until the file names it.
change "$STATE" '(.configurations[] | select(.id == 10)).new_feature = "enabled"'
: >"$WRITES"
expect 2 "GitHub has a feature that strict.json doesn't name: new_feature"
unwritten "a feature is in no file"

# The AI Scan setting is set back too.
reset
cp "$declared/ai-scan.json" "$tmp/dir/"
IGNORE_WRITE=1 expect 1 "MISMATCH ai-scan.json did not read back as sent"
expect 0 "UPDATED  ai-scan.json"
jq -e '.ai == {pr_scan: "disabled", repository_scan: "enabled"}' "$STATE" >/dev/null || fail "AI Scan is still on"
expect 0 "IN-SYNC  ai-scan.json"
: >"$WRITES"
FAIL=ai-scan expect 2 "the AI Scan setting could not be read: HTTP 403"
echo '{"pr_scan": "off"}' >"$tmp/dir/ai-scan.json"
expect 2 "ai-scan.json is not a complete declaration"
unwritten "the AI Scan setting was unknown"

# Nothing is attached when the configuration would change something else, or a write is refused.
reset
EXTRA_FEATURE=1 expect 1 "MISMATCH own.json: configuration 9 did not read back as sent"
unattached "a new feature was switched off"
reset
ADVANCED=code_security expect 1 "MISMATCH own.json: configuration 9 did not read back as sent"
unattached "a paid feature was switched on"
reset
FAIL="-X POST" expect 1 "FAILED   own.json: HTTP 403"
reset
FAIL=/attach expect 1 "FAILED   own.json: attach: HTTP 403"
reset
SLOW=1 expect 1 "MISMATCH own.json: not attached after the wait: one two"
# The next run waits for them too, and doesn't attach them again.
: >"$WRITES"
expect 1 "MISMATCH own.json: not attached after the wait: one two"
unwritten "the repositories were already being attached"

# Nothing is written when something can't be read, a repository doesn't qualify or the file is wrong.
for call in "configurations?per_page" "/repositories?" orgs/fix/repos; do
  reset
  FAIL="$call" expect 2 "could not be read: HTTP 403"
  unwritten "$call was unreadable"
done
for change in '.repositories[1].private = true' '.repositories[1].archived = true' 'del(.repositories[1])'; do
  reset "$change"
  expect 2 "two is not an active public repository"
  unwritten "the repository was changed with $change"
done
reset '.repositories = []'
expect 2 "no active public repository was found"
reset '.configurations += [{id: 2, name: "Own"}, {id: 3, name: "Own"}]'
expect 2 "more than one configuration"
unwritten "two configurations had the name"
for change in 'del(.name)' '.repositories = []' '.repositories = ["two", "one"]' '.repositories = ["../x"]' \
  '.repositories = "all"' '.repos = []' '.code_scanning_default_setup = "off"' 'del(.dependabot_reachability)' \
  'del(.default_for_new_repos)' '.advanced_security = "enabled"' 'del(.code_security)' '.enforcement = "on"'; do
  reset
  change "$tmp/dir/own.json" "$change"
  expect 2 "own.json is not a complete declaration"
  unwritten "the file was changed with $change"
done
for change in '.name = "Another"' '.repositories = ["three"]'; do
  reset
  jq "$change" "$tmp/dir/own.json" >"$tmp/dir/other.json"
  expect 2 "two files declare the same configuration or the same repository"
  unwritten "two files overlapped after $change"
done
reset
declare_strict
jq '.name = "Another"' "$tmp/dir/strict.json" >"$tmp/dir/other.json"
expect 2 "two files declare the same configuration or the same repository"
rm "$tmp/dir/"*.json
expect 2 "no configuration files"

# The files in this repository are complete.
FAIL=orgs/fix/repos bash "$apply" --org fix >"$tmp/out" 2>&1 || true
grep -qF "the repositories could not be read: HTTP 403" "$tmp/out" || fail "a committed declaration is refused"

echo "apply-security-configurations test: ok"
