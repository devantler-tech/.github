#!/usr/bin/env bash
# Exercise the real observer with complete and deliberately incomplete API evidence.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
helper="$root/.github/scripts/observe-go-cache.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
# fail — Stop the regression suite immediately when an expected observer invariant is violated.
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
prefix='[Test] Validate Go Project - Isolated PostgreSQL / '
head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
key="go-mod-v1-Linux-X64-tests/go-postgresql-fixture-$(printf '%064d' 1)"

# The observer reads the fixture's cache namespace, independently of its runner.
yq -o=json '.' "$root/.github/workflows/ci.yaml" | jq -e \
  --arg key "go-mod-v1-Linux-X64-tests/go-postgresql-fixture-\${{ hashFiles('tests/go-postgresql-fixture/go.sum') }}" '
    .jobs["test-go-cache-native-observer"] as $observer |
    .jobs["test-validate-go-postgresql-fixture"] as $fixture |
    $observer["runs-on"] == "ubuntu-24.04-arm" and
    $observer.needs == ["select-ci-tests", "test-validate-go-postgresql-fixture"] and
    $fixture.uses == "$/.github/workflows/validate-go-project-readonly.yaml" and
    $fixture.with["working-directory"] == "tests/go-postgresql-fixture" and
    ([$observer.steps[] | select(.run == "bash .github/scripts/observe-go-cache.sh observe") |
      .env.MODULE_CACHE_KEY] == [$key])
  ' >/dev/null || fail 'the observer must use the exact x64 fixture cache key from Arm64'

# fixture_cache_runners_are_x64 — Accept only the GitHub-hosted labels that are x64, floating or pinned.
# The dependency check is the exception: it runs on Arm64 in public repositories, with its own cache.
fixture_cache_runners_are_x64() {
  jq -e '
    .jobs as $jobs |
    all("build", "golangci-lint", "deadcode", "test", "coverage", "lint", "govulncheck";
      . as $id | $jobs[$id]["runs-on"] | IN("ubuntu-latest", "ubuntu-26.04")) and
    $jobs.tidy["runs-on"] == "${{ github.event.repository.visibility == '\''public'\'' && '\''ubuntu-24.04-arm'\'' || '\''ubuntu-latest'\'' }}"
  ' >/dev/null
}
yq -o=json '.' "$root/.github/workflows/validate-go-project-readonly.yaml" >"$scratch/fixture-workflow.json"
fixture_cache_runners_are_x64 <"$scratch/fixture-workflow.json" ||
  fail 'the observer must follow any architecture change in the fixture cache jobs'
jq '.jobs.test["runs-on"] = "ubuntu-24.04-arm"' "$scratch/fixture-workflow.json" >"$scratch/wrong-architecture.json"
if fixture_cache_runners_are_x64 <"$scratch/wrong-architecture.json"; then
  fail 'a change to the fixture cache architecture was accepted without changing the observer'
fi
jq '.jobs.build["runs-on"] = "ubuntu-26.04-arm"' "$scratch/fixture-workflow.json" >"$scratch/wrong-architecture.json"
if fixture_cache_runners_are_x64 <"$scratch/wrong-architecture.json"; then
  fail 'a pinned Arm64 build runner was accepted as x64'
fi

tidy_key="${key/#go-mod-v1-Linux-X64-/go-mod-v1-Linux-ARM64-}"
mkdir "$scratch/logs"
jq -n --arg head "$head" '{id:23,run_attempt:2,head_sha:$head,event:"pull_request",repository:{full_name:"devantler-tech/.github"}}' >"$scratch/run.json"
jq -n --arg prefix "$prefix" --arg head "$head" '
  def step($name): {name:$name,status:"completed",conclusion:"success"};
  ["🔍 Detect Changes","🏗️ Build","🧹 Lint - golangci-lint","🔍 Dead Code Analysis","📦 Tidy","🧪 Test","📊 Code Coverage","🧹 Lint - mega-linter","🛡️ Vulnerability Scan","Require zero MegaLinter findings"] |
  to_entries | map(.key as $index | .value as $name |
    {id:(100+$index),run_id:23,run_attempt:2,head_sha:$head,name:($prefix+$name),status:"completed",
     labels:[if $name == "📦 Tidy" then "ubuntu-24.04-arm" else "ubuntu-latest" end],
     conclusion:(if $name == "Require zero MegaLinter findings" then "skipped" else "success" end),steps:
      (if $name | IN("🔍 Detect Changes", "Require zero MegaLinter findings") then []
       elif $name == "🛡️ Vulnerability Scan" then [step("Prepare the vulnerability scanner"),step("🛡️ Scan for known vulnerabilities")]
       else [step("Restore Go module cache")] +
         (if $name == "🧪 Test" then [{name:"Save Go module cache",status:"completed",conclusion:"skipped"},{name:"Save Go compilation cache",status:"completed",conclusion:"skipped"}]
          elif $name == "📊 Code Coverage" then [{name:"Save Go compilation cache",status:"completed",conclusion:"skipped"}]
          else [] end) end)}) |
  [{total_count:10,jobs:.[0:4]},{total_count:10,jobs:.[4:]}]
' >"$scratch/jobs.json"
printf '[{"total_count":0,"actions_caches":[]}]\n' >"$scratch/caches.json"
for id in 101 102 103 104 105 106 107 108; do
  restore_key="$key"
  if [[ "$id" == 104 ]]; then restore_key="$tidy_key"; fi
  printf '##[group]Run actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9\n  key: %s\n##[endgroup]\nCache not found for input keys: %s\n' "$restore_key" "$restore_key" >"$scratch/logs/$id.log"
done
# check — Run the production checker against the owned fixture evidence in PR or main mode.
check() { bash "$helper" check "$1" 23 2 "$head" "$key" "$scratch/run.json" "$scratch/jobs.json" "$scratch/caches.json" "$scratch/logs"; }
check pr >"$scratch/out" 2>"$scratch/error" || fail "complete PR evidence must pass: $(cat "$scratch/error")"
grep -q 'PASS: native Go cache policy' "$scratch/out" || fail 'observer did not publish a positive verdict'
if bash "$helper" check pr 23 2 "$head" "${key/Linux-X64/Linux-ARM64}" \
  "$scratch/run.json" "$scratch/jobs.json" "$scratch/caches.json" "$scratch/logs" \
  >"$scratch/out" 2>"$scratch/error"; then
  fail 'the observer accepted an Arm64 cache key for the x64 fixture'
fi
if [[ -s "$scratch/out" ]] || ! grep -q 'invalid exact fixture cache key' "$scratch/error"; then
  fail 'the observer did not reject the key for the wrong fixture architecture'
fi
cp "$scratch/jobs.json" "$scratch/good-jobs.json"
# reject_jobs — Mutate the known-good jobs and require refusal without any positive verdict.
reject_jobs() {
  jq "$1" "$scratch/good-jobs.json" >"$scratch/jobs.json"
  if check pr >"$scratch/out" 2>"$scratch/error"; then fail "unsafe native evidence accepted: $1"; fi
  [[ ! -s "$scratch/out" ]] || fail 'failure published a positive verdict'
}
reject_jobs '.[1].jobs[1].steps[1].conclusion = "success"'
reject_jobs '.[0].jobs[1].steps[0].conclusion = "skipped"'
reject_jobs '.[1].jobs |= .[1:]'
reject_jobs '.[1].jobs[0] = .[1].jobs[1]'
reject_jobs '.[0].total_count = 11'
reject_jobs '.[1].jobs[0].run_attempt = 1'
reject_jobs '.[1].jobs[0].head_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"'
reject_jobs '.[1].jobs[0].status = "in_progress"'
reject_jobs '.[1].jobs[0].name += " unexpected"'
reject_jobs '.[1].jobs[1].steps |= map(select(.name != "Save Go module cache"))'
reject_jobs '.[1].jobs[5].conclusion = "failure"'
reject_jobs '.[1].jobs[5].conclusion = "success"'
reject_jobs '.[1].jobs |= .[0:5] | map(.total_count = 9)'
# reject_restore_with_summary — Require a rejected restore to expose only the expected sanitized diagnostic.
reject_restore_with_summary() {
  reject_jobs "$1"
  local summary
  summary="$(sed -n 's/^native-go-cache: restore-evidence-summary=//p' "$scratch/error")"
  [[ -n "$summary" ]] || fail 'rejected restore has no sanitized diagnostic'
  jq -e --argjson id "${3:-101}" --argjson index "${4:-1}" '
    keys == ["fixture_index", "job_id", "restore_steps", "states"] and
    .job_id == $id and .fixture_index == $index and
    (.restore_steps | type == "number" and . >= 0) and
    (.states | length <= 8 and all(.[];
      keys == ["conclusion", "status"] and
      (.status | IN("queued", "in_progress", "completed", "unrecognized")) and
      (.conclusion | IN(null, "success", "failure", "skipped", "cancelled", "timed_out", "action_required", "neutral", "stale", "startup_failure", "unrecognized"))))
  ' <<<"$summary" >/dev/null || fail 'restore diagnostic exposed unapproved evidence'
  jq -e "$2" <<<"$summary" >/dev/null || fail 'restore diagnostic lost the rejected state'
  if grep -q 'private-response-sentinel' "$scratch/error"; then fail 'restore diagnostic disclosed raw evidence'; fi
}
reject_restore_with_summary '.[0].jobs[1].steps = []' \
  '.restore_steps == 0 and .states == []'
for conclusion in skipped failure cancelled; do
  reject_restore_with_summary ".[0].jobs[1].steps[0].conclusion = \"$conclusion\"" \
    ".restore_steps == 1 and .states == [{status:\"completed\",conclusion:\"$conclusion\"}]"
done
reject_restore_with_summary '.[0].jobs[1].steps[0] |= (.status="in_progress" | .conclusion=null)' \
  '.states == [{status:"in_progress",conclusion:null}]'
reject_restore_with_summary '.[0].jobs[1].steps[0] |= (.status="private-response-sentinel" | .conclusion={private:"private-response-sentinel"} | .output="private-response-sentinel")' \
  '.states == [{status:"unrecognized",conclusion:"unrecognized"}]'
# Native run 40115145442 returned successful fixture jobs with empty steps,
# including the scanner whose composite owns its module restore.
reject_restore_with_summary '.[1].jobs[4].steps = []' \
  '.restore_steps == 0 and .states == []' 108 8
reject_restore_with_summary '.[1].jobs[4].steps[1].conclusion = "failure"' \
  '.restore_steps == 2 and .states == [{status:"completed",conclusion:"success"},{status:"completed",conclusion:"failure"}]' 108 8
reject_restore_with_summary '.[1].jobs[4].steps[0] |= (.status="private-response-sentinel" | .conclusion="private-response-sentinel")' \
  '.states == [{status:"unrecognized",conclusion:"unrecognized"},{status:"completed",conclusion:"success"}]' 108 8
# reject_jobs_with_summary — Require rejected job evidence to produce the expected sanitized job summary.
reject_jobs_with_summary() {
  reject_jobs "$1"
  local summary
  summary="$(sed -n 's/^native-go-cache: job-evidence-summary=//p' "$scratch/error")"
  [[ -n "$summary" ]] || fail 'rejected jobs have no sanitized diagnostic'
  jq -e '
    if keys == ["state"] then .state | IN("invalid_shape", "unreadable")
    else keys == ["duplicate_ids", "fetched_jobs", "fixture_bad_id", "fixture_bad_steps", "fixture_invalid", "fixture_jobs", "fixture_missing_names", "fixture_not_completed", "fixture_not_success", "fixture_unexpected_names", "fixture_wrong_attempt", "fixture_wrong_head", "fixture_wrong_run", "pages", "reported_totals", "total_count_variants"] and
      (.reported_totals | length <= 8 and all(.[]; type == "number" and . > 0 and floor == .)) and
      (del(.reported_totals) | all(.[]; type == "number" and . >= 0 and floor == .)) end
  ' <<<"$summary" >/dev/null || fail 'diagnostic exposed unapproved fields or unbounded values'
  jq -e "$2" <<<"$summary" >/dev/null || fail 'diagnostic does not identify the rejected invariant'
}
reject_jobs_with_summary '.[0].total_count = 11' \
  '.pages == 2 and .reported_totals == [10,11] and .fetched_jobs == 10 and .duplicate_ids == 0 and .fixture_jobs == 10'
reject_jobs_with_summary '.[1].jobs |= .[1:]' \
  '.reported_totals == [10] and .fetched_jobs == 9 and .duplicate_ids == 0 and .fixture_jobs == 9'
reject_jobs_with_summary '.[1].jobs[0] = .[1].jobs[1]' \
  '.fetched_jobs == 10 and .duplicate_ids == 1 and .fixture_jobs == 10'
reject_jobs_with_summary '.[1].jobs[0].run_attempt = 1' \
  '.fixture_invalid == 1 and .fixture_jobs == 10 and .duplicate_ids == 0 and .fixture_wrong_attempt == 1 and .fixture_not_completed == 0 and .fixture_wrong_run == 0'
reject_jobs_with_summary '.[1].jobs[0].status = "in_progress"' \
  '.fixture_invalid == 1 and .fixture_jobs == 10 and .fixture_not_completed == 1 and .fixture_wrong_attempt == 0 and .fixture_not_success == 0'
# Every fixture rejected at once must still say which invariant each job failed.
reject_jobs_with_summary 'map(.jobs |= map(.status = "in_progress" | .conclusion = null))' \
  '.fixture_invalid == 10 and .fixture_not_completed == 10 and .fixture_not_success == 10 and .fixture_wrong_head == 0 and .fixture_bad_steps == 0'
reject_jobs_with_summary '.[0].jobs[1].head_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" | .[1].jobs[1].steps += .[1].jobs[1].steps' \
  '.fixture_invalid == 2 and .fixture_wrong_head == 1 and .fixture_bad_steps == 1 and .fixture_wrong_run == 0 and .fixture_bad_id == 0'
reject_jobs_with_summary '.[1].jobs[0].name += " unexpected"' \
  '.fixture_jobs == 10 and .fixture_invalid == 0 and .fixture_unexpected_names == 1 and .fixture_missing_names == 1'
reject_jobs_with_summary '.[1].jobs[2].steps += ["not-a-step"]' \
  '.fixture_invalid == 1 and .fixture_bad_steps == 1 and .fixture_not_completed == 0'
reject_jobs_with_summary '. + [range(11;23) | {total_count:.,jobs:[]}]' \
  '.pages == 14 and .total_count_variants == 13 and (.reported_totals | length == 8)'
# Only scalar counts may leave rejected evidence; never echo native names,
# identifiers, arbitrary response text or parser diagnostics.
reject_jobs_with_summary '.[0].total_count = "private-response-sentinel"' \
  '. == {state:"invalid_shape"}'
if grep -q 'private-response-sentinel' "$scratch/error"; then fail 'diagnostic disclosed raw evidence'; fi
printf 'not-json private-response-sentinel\n' >"$scratch/jobs.json"
if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'malformed evidence passed'; fi
[[ ! -s "$scratch/out" ]] || fail 'malformed evidence published success'
grep -qx 'native-go-cache: job-evidence-summary={"state":"unreadable"}' "$scratch/error" || fail 'malformed evidence lacks a safe diagnostic'
if grep -q 'private-response-sentinel' "$scratch/error"; then fail 'parser disclosed raw evidence'; fi
for evidence in '' '   ' '{} {}'; do
  printf '%s\n' "$evidence" >"$scratch/jobs.json"
  if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'empty or multiple-root evidence passed'; fi
  [[ ! -s "$scratch/out" ]] || fail 'invalid JSON stream published success'
  grep -qx 'native-go-cache: job-evidence-summary={"state":"unreadable"}' "$scratch/error" || fail 'invalid JSON stream lacks one safe diagnostic'
done
cp "$scratch/good-jobs.json" "$scratch/jobs.json"
cp "$scratch/logs/104.log" "$scratch/good-tidy.log"
cp "$scratch/logs/105.log" "$scratch/logs/104.log"
if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'Tidy restored from the x64 cache'; fi
cp "$scratch/good-tidy.log" "$scratch/logs/104.log"
reject_jobs '.[1].jobs[0].labels = ["ubuntu-latest"]'
cp "$scratch/good-jobs.json" "$scratch/jobs.json"
cp "$scratch/logs/108.log" "$scratch/good-scan.log"
printf 'Cache saved with the key: setup-go-unsafe\n' >>"$scratch/logs/108.log"
if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'implicit setup-go save was accepted'; fi
cp "$scratch/good-scan.log" "$scratch/logs/108.log"
printf '##[group]Run actions/cache/restore@x\n  key: wrong\n##[endgroup]\nCache not found for input keys: wrong\n' >"$scratch/logs/108.log"
if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'scanner without the expected module restore was accepted'; fi
cp "$scratch/good-scan.log" "$scratch/logs/108.log"
# Preserve the requested key while corrupting the actual outcome. A successful
# REST step does not establish that the allowed archive was restored.
for id in 101 102 103 104 105 106 107 108; do
  cp "$scratch/logs/$id.log" "$scratch/before-outcome.log"
  for outcome in 'Cache restored from key: other-module-key' 'Cache restored from key: ' 'Cache not found for input keys: wrong'; do
    sed '/^Cache /d' "$scratch/before-outcome.log" >"$scratch/logs/$id.log"
    printf '%s\n' "$outcome" >>"$scratch/logs/$id.log"
    if check pr >"$scratch/out" 2>"$scratch/error"; then fail "unbound restore outcome accepted in job $id: $outcome"; fi
  done
  cp "$scratch/before-outcome.log" "$scratch/logs/$id.log"
done
# Both attempts use the single archive restored during preparation.
jq '.[1].jobs[4].steps[1].conclusion = "failure" | .[1].jobs[4].steps += [{name:"🛡️ Scan for known vulnerabilities (retry after timeout)",status:"completed",conclusion:"success"}]' "$scratch/good-jobs.json" >"$scratch/jobs.json"
check pr >"$scratch/out" 2>"$scratch/error" || fail "legitimate scanner retry was rejected: $(cat "$scratch/error")"
cat "$scratch/good-scan.log" "$scratch/good-scan.log" >"$scratch/logs/108.log"
if check pr >"$scratch/out" 2>"$scratch/error"; then fail 'scanner retry restored twice'; fi
cp "$scratch/good-jobs.json" "$scratch/jobs.json"
cp "$scratch/good-scan.log" "$scratch/logs/108.log"
reject_jobs 'del(.[1].jobs[4].steps[0])'
reject_jobs '.[1].jobs[4].steps[0].conclusion = "failure"'
jq '.event="push"' "$scratch/run.json" >"$scratch/run-next.json"
mv "$scratch/run-next.json" "$scratch/run.json"
jq '.[1].jobs[1].steps[1].conclusion="success"' "$scratch/good-jobs.json" >"$scratch/jobs.json"
printf 'Cache saved with key: %s\n' "$key" >>"$scratch/logs/105.log"
jq -n --arg key "$key" '[{total_count:1,actions_caches:[{id:44,key:$key,ref:"refs/heads/main",size_in_bytes:14519689}]}]' >"$scratch/caches.json"
check main >"$scratch/out" 2>"$scratch/error" || fail "real main archive save must pass: $(cat "$scratch/error")"
cp "$scratch/caches.json" "$scratch/good-caches.json"
for mutation in '.[0].actions_caches[0].size_in_bytes=0' '.[0].actions_caches[0].ref="refs/pull/1/merge"' '.[0].actions_caches=[]' '.[0].actions_caches += [.[0].actions_caches[0]] | .[0].total_count=2'; do
  jq "$mutation" "$scratch/good-caches.json" >"$scratch/caches.json"
  if check main >"$scratch/out" 2>"$scratch/error"; then fail "bad main archive accepted: $mutation"; fi
done
cp "$scratch/good-caches.json" "$scratch/caches.json"
cp "$scratch/good-jobs.json" "$scratch/jobs.json"
printf '##[group]Run actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9\n  key: %s\n##[endgroup]\nCache restored from key: %s\n' "$key" "$key" >"$scratch/logs/105.log"
check main >"$scratch/out" 2>"$scratch/error" || fail "second main run must reuse the archive without saving: $(cat "$scratch/error")"
# A read-only lint job may reuse the previous dependency archive on main. The
# Test writer above still restores its exact key and must not save on an exact hit.
cp "$scratch/logs/102.log" "$scratch/before-main-lint.log"
lint_fallback="${key%-*}-$(printf '%064d' 2)"
printf '##[group]Run actions/cache/restore@55cc8345863c7cc4c66a329aec7e433d2d1c52a9\n  key: %s\n  restore-keys: %s\n##[endgroup]\nCache restored from key: %s\n' "$key" "${key%-*}-" "$lint_fallback" >"$scratch/logs/102.log"
check main >"$scratch/out" 2>"$scratch/error" || fail "main lint reader must accept its compatible fallback: $(cat "$scratch/error")"
cp "$scratch/logs/102.log" "$scratch/main-lint-fallback.log"
for invalid in "${lint_fallback/Linux/Windows}" "${lint_fallback/X64/ARM64}" "${lint_fallback/go-postgresql-fixture/other-module}" "${key%-*}-not-a-hash"; do
  sed '/^Cache /d' "$scratch/main-lint-fallback.log" >"$scratch/logs/102.log"
  printf 'Cache restored from key: %s\n' "$invalid" >>"$scratch/logs/102.log"
  if check main >"$scratch/out" 2>"$scratch/error"; then fail 'main lint accepted a foreign archive'; fi
done
cp "$scratch/main-lint-fallback.log" "$scratch/logs/102.log"
printf 'Cache saved with key: %s\n' "$key" >>"$scratch/logs/102.log"
if check main >"$scratch/out" 2>"$scratch/error"; then fail 'main lint became a cache writer'; fi
cp "$scratch/main-lint-fallback.log" "$scratch/logs/102.log"
# Other main readers and the sole module writer retain their original policy.
for id in 101 105; do
  cp "$scratch/logs/$id.log" "$scratch/before-non-lint.log"
  cp "$scratch/main-lint-fallback.log" "$scratch/logs/$id.log"
  if check main >"$scratch/out" 2>"$scratch/error"; then fail "main job $id accepted lint-only fallback"; fi
  cp "$scratch/before-non-lint.log" "$scratch/logs/$id.log"
done
sed '/^Cache /d' "$scratch/main-lint-fallback.log" >"$scratch/logs/102.log"
printf 'Cache not found for input keys: %s, %s\n' "$key" "${key%-*}-" >>"$scratch/logs/102.log"
check main >"$scratch/out" 2>"$scratch/error" || fail "main lint miss with both requested keys was rejected: $(cat "$scratch/error")"
cp "$scratch/before-main-lint.log" "$scratch/logs/102.log"
rm "$scratch/logs/103.log"
if check main >"$scratch/out" 2>"$scratch/error"; then fail 'missing job log was accepted'; fi
# Exercise the shipped collector too: a successful API call is not a verdict.
cp "$scratch/good-scan.log" "$scratch/logs/103.log"
mkdir "$scratch/bin"
cat >"$scratch/bin/gh" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$OBSERVER_FIXTURE/calls"
case "$*" in
  'api --help')
    [[ "${FAIL_HELP_READ:-false}" != true ]] || exit 1
    if [[ "${NEAR_MISS_HELP:-false}" == true ]]; then printf '      --allow-escape-sequences-extra   Not the log download option\n'
    elif [[ "${PFLAG_BOOL_HELP:-false}" == true ]]; then printf '      --allow-escape-sequences[=true|false]   Allow printing terminal escape sequences\n'
    elif [[ "${MODERN_CLI:-false}" == true ]]; then printf '      --allow-escape-sequences   Allow printing terminal escape sequences\n'; else printf '      --include   Include HTTP response status line\n'; fi ;;
  'api repos/devantler-tech/.github/actions/runs/23/attempts/2') cat "$OBSERVER_FIXTURE/run.json" ;;
  'api --paginate --slurp repos/devantler-tech/.github/actions/runs/23/attempts/2/jobs?per_page=50')
    [[ "${FAIL_JOB_READ:-false}" != true ]] || exit 1
    reads="$(grep -c "/jobs?per_page=50\$" "$OBSERVER_FIXTURE/calls")"
    if (( reads <= ${LAG_READS:-0} )); then cat "$OBSERVER_FIXTURE/${LAG_JOBS:-lagging-jobs.json}"; else cat "$OBSERVER_FIXTURE/jobs.json"; fi ;;
  'api repos/devantler-tech/.github/actions/jobs/'*'/logs')
    [[ "${MODERN_CLI:-false}" != true ]] || exit 1
    id="${*: -1}"; id="${id%/logs}"; id="${id##*/}"
    [[ "$id" =~ ^10[1-8]$ ]] || exit 99
    cat "$OBSERVER_FIXTURE/logs/$id.log" ;;
  'api --allow-escape-sequences repos/devantler-tech/.github/actions/jobs/'*'/logs')
    [[ "${MODERN_CLI:-false}" == true ]] || exit 1
    id="${*: -1}"; id="${id%/logs}"; id="${id##*/}"
    [[ "$id" =~ ^10[1-8]$ ]] || exit 99
    cat "$OBSERVER_FIXTURE/logs/$id.log" ;;
  'api --paginate --slurp repos/devantler-tech/.github/actions/caches?per_page=100&key='*'&ref=refs%2Fheads%2Fmain')
    [[ "${FAIL_CACHE_READ:-false}" != true ]] || exit 1
    cat "$OBSERVER_FIXTURE/caches.json" ;;
  *) exit 99 ;;
esac
SH
chmod +x "$scratch/bin/gh"
cat >"$scratch/bin/sleep" <<'SH'
#!/usr/bin/env bash
printf 'sleep %s\n' "$*" >>"$OBSERVER_FIXTURE/calls"
SH
chmod +x "$scratch/bin/sleep"
# A finished fixture job the jobs API still reports as running (#655).
jq '.[1].jobs[3].status = "in_progress" | .[1].jobs[3].conclusion = null' "$scratch/jobs.json" >"$scratch/lagging-jobs.json"
jq '.[1].jobs[3].status = "completed" | .[1].jobs[3].conclusion = "failure"' "$scratch/jobs.json" >"$scratch/failed-jobs.json"
jq '.[1].jobs[3].status = "in_progress" | .[1].jobs[3].conclusion = null | .[1].jobs[2].head_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$scratch/jobs.json" >"$scratch/lagging-stale-jobs.json"
export OBSERVER_FIXTURE="$scratch" GITHUB_REPOSITORY=devantler-tech/.github
export GITHUB_RUN_ID=23 GITHUB_RUN_ATTEMPT=2 EXPECTED_HEAD="$head" MODULE_CACHE_KEY="$key"
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main
PATH="$scratch/bin:$PATH" bash "$helper" observe >"$scratch/out" 2>"$scratch/error" || fail "native collector rejected complete evidence: $(cat "$scratch/error")"
[[ "$(grep -c '^api repos/devantler-tech/.github/actions/jobs/' "$scratch/calls")" == 8 ]] || fail 'collector did not read all eight Go logs'
PATH="$scratch/bin:$PATH" MODERN_CLI=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error" || fail "modern CLI raw-log collector rejected complete evidence: $(cat "$scratch/error")"
# gh 2.104.0 (pflag 1.1.0) prints boolean flags as `--name[=true|false]`.
PATH="$scratch/bin:$PATH" MODERN_CLI=true PFLAG_BOOL_HELP=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error" || fail "pflag 1.1 boolean help was not recognised: $(cat "$scratch/error")"
# A longer flag that merely starts with the name is not the log download option.
if PATH="$scratch/bin:$PATH" MODERN_CLI=true NEAR_MISS_HELP=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'a near-miss flag name enabled escape-bearing log downloads'; fi
if PATH="$scratch/bin:$PATH" FAIL_HELP_READ=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'unknown CLI download capability passed'; fi
[[ ! -s "$scratch/out" ]] || fail 'unknown CLI capability published success'
if PATH="$scratch/bin:$PATH" FAIL_JOB_READ=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'failed paginated job read passed'; fi
[[ ! -s "$scratch/out" ]] || fail 'failed job read published success'
if PATH="$scratch/bin:$PATH" FAIL_CACHE_READ=true bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'failed archive read passed'; fi
[[ ! -s "$scratch/out" ]] || fail 'failed archive read published success'
if PATH="$scratch/bin:$PATH" GITHUB_REPOSITORY=other/fixture bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'collector admitted another repository'; fi
if PATH="$scratch/bin:$PATH" GITHUB_RUN_ATTEMPT=1 bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'collector admitted another attempt'; fi
# A lagging fixture status is re-read a bounded number of times (#655).
# count_calls — Count mocked API or wait invocations matching the supplied assertion pattern.
count_calls() { grep -c "$1" "$scratch/calls" || true; }
: >"$scratch/calls"
PATH="$scratch/bin:$PATH" LAG_READS=2 bash "$helper" observe >"$scratch/out" 2>"$scratch/error" || fail "collector rejected a status lag that cleared: $(cat "$scratch/error")"
grep -q 'PASS: native Go cache policy' "$scratch/out" || fail 'cleared status lag did not publish a verdict'
[[ "$(count_calls '/jobs?per_page=50$')" == 3 && "$(count_calls '^sleep 15$')" == 2 ]] || fail 'cleared status lag was not re-read exactly until final'
: >"$scratch/calls"
if PATH="$scratch/bin:$PATH" LAG_READS=99 bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'a status lag that never cleared passed'; fi
[[ ! -s "$scratch/out" ]] || fail 'persistent status lag published success'
[[ "$(count_calls '/jobs?per_page=50$')" == 6 && "$(count_calls '^sleep ')" == 5 ]] || fail 'persistent status lag was not bounded to six reads'
grep -q '"fixture_not_completed":1' "$scratch/error" || fail 'persistent status lag lacks its diagnostic'
for evidence in failed-jobs.json lagging-stale-jobs.json; do
  : >"$scratch/calls"
  if PATH="$scratch/bin:$PATH" LAG_READS=99 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail "re-read admitted $evidence"; fi
  [[ "$(count_calls '/jobs?per_page=50$')" == 1 && "$(count_calls '^sleep ')" == 0 ]] || fail "$evidence was re-read instead of rejected at once"
done
# The run can gain a job between two pages of one read, so the pages disagree
# on the total. That says nothing about any job: it is read again within the
# same six-read bound, and the last read still meets the strict check.
jq '.[0].total_count = 9' "$scratch/jobs.json" >"$scratch/torn-total-jobs.json"
jq '.[1].jobs |= .[0:5]' "$scratch/jobs.json" >"$scratch/torn-short-jobs.json"
jq '.[1].jobs += [.[0].jobs[0]] | .[1].jobs |= .[1:]' "$scratch/jobs.json" >"$scratch/torn-duplicate-jobs.json"
for evidence in torn-total-jobs.json torn-short-jobs.json torn-duplicate-jobs.json; do
  : >"$scratch/calls"
  PATH="$scratch/bin:$PATH" LAG_READS=2 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error" ||
    fail "collector rejected a job list that changed while it was read and then settled ($evidence): $(cat "$scratch/error")"
  grep -q 'PASS: native Go cache policy' "$scratch/out" || fail 'settled job list did not publish a verdict'
  [[ "$(count_calls '/jobs?per_page=50$')" == 3 && "$(count_calls '^sleep 15$')" == 2 ]] || fail "settled job list was not re-read exactly until consistent ($evidence)"
  : >"$scratch/calls"
  if PATH="$scratch/bin:$PATH" LAG_READS=99 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail "a job list that never settled passed ($evidence)"; fi
  [[ ! -s "$scratch/out" ]] || fail 'unsettled job list published success'
  [[ "$(count_calls '/jobs?per_page=50$')" == 6 && "$(count_calls '^sleep ')" == 5 ]] || fail "unsettled job list was not bounded to six reads ($evidence)"
  grep -q 'job-evidence-summary=' "$scratch/error" || fail 'unsettled job list lacks its diagnostic'
done
# A malformed inventory is not a changed one, and is rejected at once.
jq '.[0].total_count = "private-response-sentinel"' "$scratch/jobs.json" >"$scratch/malformed-total-jobs.json"
: >"$scratch/calls"
if PATH="$scratch/bin:$PATH" LAG_READS=99 LAG_JOBS=malformed-total-jobs.json bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then fail 'a malformed job inventory passed'; fi
[[ "$(count_calls '/jobs?per_page=50$')" == 1 && "$(count_calls '^sleep ')" == 0 ]] || fail 'a malformed job inventory was re-read instead of rejected at once'
# A completed, successful job can arrive before its step rows (#735). The
# collector must obtain complete step evidence before evaluating the unchanged
# cache policy; a successful job alone never establishes a successful restore.
jq 'map(.jobs |= map(.steps = []))' "$scratch/jobs.json" >"$scratch/empty-steps-jobs.json"
jq '.[1].jobs[4].steps = []' "$scratch/jobs.json" >"$scratch/empty-scanner-jobs.json"
jq '.[1].jobs[4].steps |= map(select(.name != "Prepare the vulnerability scanner"))' "$scratch/jobs.json" >"$scratch/missing-scanner-prepare.json"
jq '.[1].jobs[1].steps |= map(select(.name != "Save Go module cache"))' "$scratch/jobs.json" >"$scratch/missing-save-jobs.json"
jq 'map(.jobs |= map(.steps = [{name:"Set up job",status:"completed",conclusion:"success"}]))' "$scratch/jobs.json" >"$scratch/partial-steps-jobs.json"
# A step row can also arrive before its final state: the job is completed and
# successful while the API still shows its restore or save step unfinished
# (status in_progress, or one the diagnostics call unrecognized, and no
# conclusion yet). That is the same lag, not a contradiction.
jq '.[1].jobs[1].steps |= map(if .name == "Restore Go module cache" then .status = "in_progress" | .conclusion = null else . end)' "$scratch/jobs.json" >"$scratch/lagging-restore-step-jobs.json"
jq '.[1].jobs[1].steps |= map(if .name == "Restore Go module cache" then .status = "pending" | .conclusion = null else . end)' "$scratch/jobs.json" >"$scratch/pending-restore-step-jobs.json"
jq '.[1].jobs[1].steps |= map(if .name == "Save Go module cache" then .status = "in_progress" | .conclusion = null else . end)' "$scratch/jobs.json" >"$scratch/lagging-save-step-jobs.json"
cp "$scratch/run.json" "$scratch/collector-main-run.json"
for collector_mode in main pr; do
  if [[ "$collector_mode" == pr ]]; then
    jq '.event = "pull_request"' "$scratch/collector-main-run.json" >"$scratch/run.json"
    export GITHUB_EVENT_NAME=pull_request GITHUB_REF=refs/pull/37/merge
  fi
  for evidence in empty-steps-jobs.json empty-scanner-jobs.json missing-scanner-prepare.json missing-save-jobs.json partial-steps-jobs.json lagging-restore-step-jobs.json pending-restore-step-jobs.json lagging-save-step-jobs.json; do
    : >"$scratch/calls"
    PATH="$scratch/bin:$PATH" LAG_READS=2 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error" ||
      fail "collector rejected completed jobs whose step metadata later arrived ($collector_mode, $evidence): $(cat "$scratch/error")"
    grep -q 'PASS: native Go cache policy' "$scratch/out" || fail 'hydrated step evidence did not reach the real policy check'
    [[ "$(count_calls '/jobs?per_page=50$')" == 3 && "$(count_calls '^sleep 15$')" == 2 ]] ||
      fail 'step hydration did not stop as soon as complete evidence arrived'
  done
done
cp "$scratch/collector-main-run.json" "$scratch/run.json"
export GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main
for evidence in empty-steps-jobs.json empty-scanner-jobs.json missing-save-jobs.json lagging-restore-step-jobs.json pending-restore-step-jobs.json; do
  : >"$scratch/calls"
  if PATH="$scratch/bin:$PATH" LAG_READS=99 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then
    fail "persistent missing step evidence passed ($evidence)"
  fi
  [[ ! -s "$scratch/out" ]] || fail 'incomplete step evidence published success'
  [[ "$(count_calls '/jobs?per_page=50$')" == 6 && "$(count_calls '^sleep 15$')" == 5 ]] ||
    fail 'step hydration was not bounded to the existing six reads'
done
# Missing rows never make a contradictory identity, unsuccessful job or known
# failed restore eligible for another read that might hide the rejection.
jq '.[0].jobs[1].head_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$scratch/empty-steps-jobs.json" >"$scratch/empty-stale-jobs.json"
jq '.[0].jobs[1].conclusion = "failure"' "$scratch/empty-steps-jobs.json" >"$scratch/empty-failed-jobs.json"
jq '.[0].jobs[1].steps = [{name:"Restore Go module cache",status:"completed",conclusion:"failure"}]' "$scratch/empty-steps-jobs.json" >"$scratch/empty-bad-restore-jobs.json"
# An unfinished status with a conclusion already set is contradictory, not lag.
jq '.[0].jobs[1].steps = [{name:"Restore Go module cache",status:"in_progress",conclusion:"failure"}]' "$scratch/empty-steps-jobs.json" >"$scratch/unfinished-concluded-restore-jobs.json"
for evidence in empty-stale-jobs.json empty-failed-jobs.json empty-bad-restore-jobs.json unfinished-concluded-restore-jobs.json; do
  : >"$scratch/calls"
  if PATH="$scratch/bin:$PATH" LAG_READS=99 LAG_JOBS="$evidence" bash "$helper" observe >"$scratch/out" 2>"$scratch/error"; then
    fail "contradictory evidence passed during hydration ($evidence)"
  fi
  [[ ! -s "$scratch/out" ]] || fail 'contradictory evidence published success'
  [[ "$(count_calls '/jobs?per_page=50$')" == 1 && "$(count_calls '^sleep ')" == 0 ]] ||
    fail 'contradictory evidence was retried instead of rejected immediately'
done
printf 'PASS: native cache observer accepts PR, main save and main reuse; bounds job and step hydration; rejects incomplete and unsafe evidence\n'
