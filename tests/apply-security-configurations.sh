#!/usr/bin/env bash
# Pins the security configuration reconciler against an offline stand-in for GitHub.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
apply="$repo_root/scripts/apply-security-configurations.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "apply-security-configurations test: $*" >&2
  [ ! -f "$tmp/out" ] || cat "$tmp/out" >&2
  exit 1
}

# The stand-in keeps the configurations and their repositories in $STATE and every write in $WRITES. Like
# GitHub, it fills a feature that a new configuration doesn't name with `disabled`, leaves two features out of
# its answers, and moves a repository away from the configuration it had. ADVANCED is what it says about the
# features for private repositories. FAIL names a call that fails, SLOW leaves an attachment unfinished,
# EXTRA_FEATURE stands for a feature GitHub adds later, and SIDE_EFFECT changes one more feature with an update.
mkdir "$tmp/bin" "$tmp/dir"
cat >"$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
base=orgs/fix/code-security/configurations
[ "$1" = api ] || exit 9
shift
case "${FAIL-}" in ?*) [[ "$*" != *"$FAIL"* ]] || { echo "HTTP 403: refused" >&2; exit 1; } ;; esac
change() { jq "$@" "$STATE" >"$STATE.next" && mv "$STATE.next" "$STATE"; }
case "$*" in
"--paginate $base?per_page=100") jq '.configurations | map(del(.code_security, .secret_protection))' "$STATE" ;;
"--paginate $base/"*"/repositories?per_page=100"*)
  id="${2#"$base/"}"
  jq --argjson id "${id%%/*}" '[.attached[] | select(.id == $id) | {status, repository: {name}}]' "$STATE"
  ;;
"repos/fix/"*) jq -e --arg name "${1##*/}" '.repositories[] | select(.name == $name)' "$STATE" ;;
"$base/"[0-9]*) jq -e --argjson id "${1##*/}" '.configurations[] | select(.id == $id)
  | del(.code_security, .secret_protection)' "$STATE" ;;
"-X POST $base --input "*)
  jq -c '{create: .}' "$5" >>"$WRITES"
  # shellcheck disable=SC2016
  change --slurpfile body "$5" '.configurations += [{id: ((env.NEW_ID // "9") | tonumber), target_type: "organization", advanced_security: (env.ADVANCED // "disabled"),
    dependency_graph: "enabled", dependabot_alerts: "disabled", secret_scanning: "disabled"} + $body[0]
    + (if env.EXTRA_FEATURE == "1" then {new_feature: "disabled"} else {} end)]'
  jq '.configurations[-1]' "$STATE"
  ;;
"-X PATCH $base/"*)
  jq -c '{update: .}' "$5" >>"$WRITES"
  change --argjson id "${3##*/}" --slurpfile body "$5" \
    '.configurations |= map(if .id == $id and env.IGNORE_WRITE != "1" then . + $body[0]
      + {updated_at: "later"} + (if env.SIDE_EFFECT == "1" then {secret_scanning: "disabled"} else {} end) else . end)'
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

# reset [jq filter]: one other configuration, which `one` has.
reset() {
  jq -n '{configurations: [{id: 1, name: "Recommended", target_type: "global", code_scanning_default_setup: "enabled"}],
    attached: [{id: 1, name: "one", status: "enforced"}],
    repositories: (["one", "two", "three"] | to_entries
      | map({id: (.key + 101), name: .value, private: false, archived: false}))} | '"${1:-.}" >"$STATE"
  : >"$WRITES"
  rm -f "$tmp/dir/other.json" "$tmp/dir/recommended.json"
  declare_own '"one", "two"'
}
# declare_own <repositories>
declare_own() {
  echo '{"name": "Own", "description": "d", "code_scanning_default_setup": "disabled",
    "dependabot_reachability": "'"${2:-enabled}"'", "repositories": ['"$1"']}' >"$tmp/dir/own.json"
}
# expect <exit code> <text>: one run. Its exit code is the last line of the output.
expect() {
  { bash "$apply" --org fix --dir "$tmp/dir" 2>&1 && echo "exit 0" || echo "exit $?"; } >"$tmp/out"
  [ "$(tail -n 1 "$tmp/out")" = "exit $1" ] || fail "the last line should be: exit $1"
  grep -qF -- "$2" "$tmp/out" || fail "the output does not contain: $2"
}
unattached() { ! grep -q '"attach"' "$WRITES" || fail "$1, but a repository was attached"; }
unwritten() { [ ! -s "$WRITES" ] || fail "$1, but something was written"; }

# A new configuration turns off the default scan and turns on reachability analysis with the two features it
# reads, nothing else, and exactly the named repositories get it.
reset
expect 0 "CREATED  own.json (configuration 9)"
grep -qF "one was: Recommended" "$tmp/out" || fail "the configuration it had before is not in the log"
grep -qF "two was: no configuration" "$tmp/out" || fail "a repository without a configuration is not in the log"
grep -qxF "ATTACHED two" "$tmp/out" || fail "two was not attached"
jq -se '.[0].create | .code_scanning_default_setup == "disabled" and .enforcement == "unenforced"
  and .dependabot_reachability == "enabled" and .dependabot_alerts == "enabled" and .dependency_graph == "enabled"
  and (del(.name, .description, .enforcement, .code_scanning_default_setup, .dependabot_reachability,
    .dependabot_alerts, .dependency_graph) | length > 10 and all(.[]; . == "not_set"))' \
  "$WRITES" >/dev/null || fail "the new configuration changes another feature"
jq -se '.[1].attach == {scope: "selected", selected_repository_ids: [101, 102]}' "$WRITES" >/dev/null ||
  fail "other repositories were attached"

# A second run changes nothing, and a new name is the only one attached.
: >"$WRITES"
expect 0 "IN-SYNC  own.json (configuration 9)"
unwritten "everything already matched"
declare_own '"one", "three", "two"'
expect 0 "ATTACHED three"
jq -se '. == [{attach: {scope: "selected", selected_repository_ids: [103]}}]' "$WRITES" >/dev/null ||
  fail "more than the new repository was written"

# A repository that no file names any more stops the run, also when the configuration needs a correction,
# because that would reach the repository.
: >"$WRITES"
declare_own '"one", "two"'
expect 2 "Own is attached to a repository that is in no file: three"
jq '.configurations[1].secret_scanning = "disabled"' "$STATE" >"$tmp/s"
cp "$tmp/s" "$STATE"
expect 2 "Own is attached to a repository that is in no file: three"
unwritten "a repository was in no file"

# Moving its name to another file moves the repository.
echo '{"name": "Default", "description": "d", "code_scanning_default_setup": "enabled",
  "dependabot_reachability": "disabled", "repositories": ["three"]}' >"$tmp/dir/other.json"
NEW_ID=10 expect 0 "three was: Own"
grep -qxF "ATTACHED three" "$tmp/out" || fail "three was not moved"
jq -e '[.attached[] | select(.name == "three") | .id] == [10]
  and (.configurations[] | select(.id == 10) | .code_scanning_default_setup == "enabled"
    and .dependabot_reachability == "disabled" and .dependabot_alerts == "not_set")' "$STATE" >/dev/null ||
  fail "three doesn't have the default scan again, or its alerts were changed"
rm "$tmp/dir/other.json"

# A configuration that someone changed by hand is set back.
jq '(.configurations[] | select(.id == 9)).secret_scanning = "disabled"' "$STATE" >"$tmp/s"
cp "$tmp/s" "$STATE"
jq '.attached |= map(select(.name != "two"))' "$STATE" >"$tmp/s"
cp "$tmp/s" "$STATE"
: >"$WRITES"
IGNORE_WRITE=1 expect 1 "MISMATCH own.json: configuration 9 did not read back as sent"
unattached "the change was not stored"
expect 0 "UPDATED  own.json (configuration 9)"

# A file without repositories changes one setting in a configuration that exists, and attaches nothing.
declare_one() { echo '{"name": "'"$1"'", "dependabot_reachability": "enabled"}' >"$tmp/dir/recommended.json"; }
reset '.configurations[0].secret_scanning = "enabled"'
expect 0 "CREATED  own.json"
: >"$WRITES"
declare_one Recommended
expect 0 "UPDATED  recommended.json (configuration 1)"
jq -se '. == [{update: {dependabot_reachability: "enabled"}}]' "$WRITES" >/dev/null ||
  fail "more than the one setting was written"
: >"$WRITES"
expect 0 "IN-SYNC  recommended.json (configuration 1)"
unwritten "the setting already matched"
declare_one Missing
expect 2 "Missing doesn't exist, and recommended.json doesn't declare a whole configuration"
unwritten "the configuration doesn't exist"
for effect in IGNORE_WRITE SIDE_EFFECT; do
  reset '.configurations[0].secret_scanning = "enabled"'
  expect 0 "CREATED  own.json"
  declare_one Recommended
  export "$effect=1"
  expect 1 "MISMATCH recommended.json: configuration 1 did not read back with only this change"
  unset "$effect"
done
reset
expect 0 "CREATED  own.json"
declare_one Recommended
FAIL="-X PATCH" expect 1 "FAILED   recommended.json: HTTP 403"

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
for call in "configurations?per_page" "/repositories?" repos/fix/two; do
  reset
  FAIL="$call" expect 2 "could not be read: HTTP 403"
  unwritten "$call was unreadable"
done
for change in '.repositories[1].private = true' '.repositories[1].archived = true' 'del(.repositories[1].private)'; do
  reset "$change"
  expect 2 "two is not an active public repository"
  unwritten "the repository was changed with $change"
done
reset '.configurations += [{id: 2, name: "Own"}, {id: 3, name: "Own"}]'
expect 2 "more than one configuration"
unwritten "two configurations had the name"
for change in 'del(.name)' '.repositories = []' '.repositories = ["two", "one"]' '.repositories = ["../x"]' '.repos = []' \
  '.code_scanning_default_setup = "not_set"' '.dependabot_reachability = "not_set"' 'del(.dependabot_reachability)' \
  'del(.repositories)' '{name, dependabot_reachability: "on"}'; do
  reset
  jq "$change" "$tmp/dir/own.json" >"$tmp/next"
  mv "$tmp/next" "$tmp/dir/own.json"
  expect 2 "is not a complete declaration"
  unwritten "the file was changed with $change"
done

for change in '.name = "Another"' '.repositories = ["three"]'; do
  reset
  jq "$change" "$tmp/dir/own.json" >"$tmp/dir/other.json"
  expect 2 "two files declare the same configuration or the same repository"
  unwritten "two files overlapped after $change"
done
rm "$tmp/dir/"*.json
expect 2 "no configuration files"

# The files in this repository are complete.
FAIL=repos/fix/ bash "$apply" --org fix >"$tmp/out" 2>&1 || true
grep -qF "could not be read: HTTP 403" "$tmp/out" || fail "the committed declaration is refused"

echo "apply-security-configurations test: ok"
