#!/usr/bin/env bash
# Read-only native evidence for the catalogue's dependency-bearing Go caller.
set -euo pipefail
export LC_ALL=C
prefix='[Test] Validate Go Project - Isolated PostgreSQL / '
# The cache fixture is outside the strict rollout. Its verdict job must exist and be skipped.
fixture_names='["🔍 Detect Changes","🏗️ Build","🧹 Lint - golangci-lint","🔍 Dead Code Analysis","📦 Tidy","🧪 Test","📊 Code Coverage","🧹 Lint - mega-linter","🛡️ Vulnerability Scan","Require zero MegaLinter findings"]'
# fail — Stop without a positive cache verdict when evidence or usage is invalid.
fail() {
  printf 'native-go-cache: %s\n' "$*" >&2
  exit 2
}
# diagnose_jobs — Report only sanitized identity, completion and step-count diagnostics for rejected jobs.
diagnose_jobs() {
  local summary
  summary="$(jq -cse --argjson run "$run" --argjson attempt "$attempt" --arg head "$head" --arg prefix "$prefix" --argjson names "$fixture_names" '
    def positive: type == "number" and . > 0 and floor == .;
    # Malformed step entries count as bad steps instead of aborting the diagnostic.
    def good_steps: .steps | type == "array" and all(.[]; type == "object") and
      ([.[].name] | length == (unique | length));
    def expected_conclusion: if .name == ($prefix + $names[9]) then "skipped" else "success" end;
    (if length == 1 then .[0] else error("expected one job inventory") end) |
    if type == "array" and length > 0 and
      all(.[]; type == "object" and (.total_count | positive) and (.jobs | type == "array"))
    then [.[].jobs[]] as $all |
      [$all[] | select(.name | type == "string") | select(.name | startswith($prefix))] as $fixture |
      {pages:length, reported_totals:([.[].total_count] | unique | .[0:8]),
       total_count_variants:([.[].total_count] | unique | length),
       fetched_jobs:($all | length), duplicate_ids:(($all | length) - ($all | map(.id) | unique | length)),
       fixture_jobs:($fixture | length), fixture_invalid:([$fixture[] | select(
         ((.id | positive) and .run_id == $run and .run_attempt == $attempt and .head_sha == $head and
          .status == "completed" and .conclusion == expected_conclusion and good_steps) | not)] | length),
       # One count per rejected fixture invariant, so a rejection names its cause.
       fixture_bad_id:([$fixture[] | select(.id | positive | not)] | length),
       fixture_wrong_run:([$fixture[] | select(.run_id != $run)] | length),
       fixture_wrong_attempt:([$fixture[] | select(.run_attempt != $attempt)] | length),
       fixture_wrong_head:([$fixture[] | select(.head_sha != $head)] | length),
       fixture_not_completed:([$fixture[] | select(.status != "completed")] | length),
       fixture_not_success:([$fixture[] | select(.conclusion != expected_conclusion)] | length),
       fixture_bad_steps:([$fixture[] | select(good_steps | not)] | length),
       fixture_unexpected_names:([$fixture[] | select(.name | ltrimstr($prefix) | IN($names[]) | not)] | length),
       fixture_missing_names:($names - [$fixture[].name | ltrimstr($prefix)] | length)}
    else {state:"invalid_shape"} end
  ' "$jobs" 2>/dev/null)" || summary='{"state":"unreadable"}'
  printf 'native-go-cache: job-evidence-summary=%s\n' "$summary" >&2
}
# diagnose_restore — Report allow-listed restore-step states for an already validated fixture identity.
diagnose_restore() {
  local summary
  # Only the already-validated job identity, a fixed fixture ordinal and
  # allow-listed step states leave the snapshot; never arbitrary API strings.
  summary="$(jq -cse --argjson id "$1" --arg prefix "$prefix" --argjson names "$fixture_names" '
    (if length == 1 then .[0] else error("expected one job inventory") end) |
    [.[].jobs[] | select(.id == $id)] |
    if length == 1 then .[0] else error("expected one fixture job") end |
    .name as $name |
    (if $name == ($prefix + "🛡️ Vulnerability Scan")
     then ["Prepare the vulnerability scanner", "🛡️ Scan for known vulnerabilities", "🛡️ Scan for known vulnerabilities (retry after timeout)"]
     else ["Restore Go module cache"] end) as $watched |
    [.steps[] | select(.name | IN($watched[]))] as $restore |
    {job_id:$id, fixture_index:($names | index($name | ltrimstr($prefix))),
     restore_steps:($restore | length), states:[$restore[0:8][] |
       {status:(if (.status | IN("queued", "in_progress", "completed")) then .status else "unrecognized" end),
        conclusion:(if (.conclusion | IN(null, "success", "failure", "skipped", "cancelled", "timed_out", "action_required", "neutral", "stale", "startup_failure")) then .conclusion else "unrecognized" end)}]}
  ' "$jobs" 2>/dev/null)" || summary='{"state":"unreadable"}'
  printf 'native-go-cache: restore-evidence-summary=%s\n' "$summary" >&2
}
# The jobs API can keep reporting a finished fixture job as queued or running
# after Actions has already released this dependent job (#655). With lag set,
# such a job (no conclusion yet) passes the predicate; every other
# invariant stays exact.
# jobs_predicate — Validate complete current-attempt fixture jobs; optionally admit only bounded status lag.
jobs_predicate() {
  jq -e --argjson lag "$1" --argjson run "$run" --argjson attempt "$attempt" --arg head "$head" --arg prefix "$prefix" --argjson names "$fixture_names" '
    def positive: type == "number" and . > 0 and floor == .;
    def final: .status == "completed" and
      .conclusion == (if .name == ($prefix + $names[9]) then "skipped" else "success" end);
    def lagging: (.status | IN("queued", "in_progress")) and .conclusion == null;
    type == "array" and length > 0 and
    all(.[]; (.total_count | positive) and (.jobs | type == "array")) and
    ([.[].total_count] | unique | length == 1) and
    ([.[].jobs[]] | length) == .[0].total_count and
    ([.[].jobs[].id] | length == (unique | length)) and
    ([.[].jobs[] | select(.name | startswith($prefix))] as $fixture |
      ($fixture | map(.name | ltrimstr($prefix)) | sort) ==
        ($names | sort) and
      all($fixture[]; (.id | positive) and .run_id == $run and .run_attempt == $attempt and .head_sha == $head and
        (final or ($lag and lagging)) and (.steps | type == "array") and
        ([.steps[].name] | length == (unique | length))))
  ' "$jobs" >/dev/null 2>&1
}
# Eligibility for another read, never a verdict. A run can gain a job between
# two pages of one paginated read, so a well-formed inventory whose pages
# disagree on the total, whose rows do not add up to it, or that repeats a row
# is a read that changed underneath, and says nothing about any job.
# inventory_changed_during_read — Detect a well-formed job inventory that is not one consistent snapshot.
inventory_changed_during_read() {
  jq -e '
    def positive: type == "number" and . > 0 and floor == .;
    type == "array" and length > 0 and
    all(.[]; type == "object" and (.total_count | positive) and (.jobs | type == "array") and
      all(.jobs[]; type == "object" and (.id | positive))) and
    (([.[].total_count] | unique | length > 1) or
     ([.[].jobs[]] | length) != .[0].total_count or
     ([.[].jobs[].id] | length != (unique | length)))
  ' "$jobs" >/dev/null 2>&1
}
# validate_jobs — Require final successful fixture jobs and diagnose any strict-validation failure.
validate_jobs() {
  jobs_predicate false || {
    diagnose_jobs
    fail 'incomplete, stale or unsuccessful current-attempt jobs'
  }
}
# Eligibility for another read, never a cache verdict. Only absent required rows,
# or watched rows still unfinished (not completed and no conclusion yet), may
# hydrate; a present contradictory result still reaches the strict checker
# immediately. The caller has already bound the complete inventory and every job.
# restore_metadata_pending — Detect missing eligible restore metadata without accepting contradictory evidence.
restore_metadata_pending() {
  jq -e --arg prefix "$prefix" --argjson names "$fixture_names" --arg mode "$mode" '
    def prepare: "Prepare the vulnerability scanner";
    def scan: "🛡️ Scan for known vulnerabilities";
    def retry: scan + " (retry after timeout)";
    def unfinished: .status != "completed" and .conclusion == null;
    def required($name):
      if ($name | IN($prefix + $names[0], $prefix + $names[9])) then []
      elif $name == ($prefix + $names[8]) then [prepare, scan]
      else ["Restore Go module cache"] +
        (if $name == ($prefix + $names[5]) then ["Save Go module cache", "Save Go compilation cache"]
         elif $name == ($prefix + $names[6]) then ["Save Go compilation cache"]
         else [] end)
      end;
    [.[].jobs[] | select(.name | startswith($prefix)) |
      . as $job | .steps as $steps | required(.name) as $required |
      [$steps[] | select((.name | IN($required[])) or
        (.name == retry and $job.name == ($prefix + $names[8])) or
        (.name | startswith("Save Go")))] as $watched |
      {missing:(any($required[]; . as $wanted | all($steps[]; .name != $wanted)) or
         any($watched[]; unfinished)),
       valid:(all($steps[]; type == "object" and (.name | type == "string")) and
         all($watched[] | select(unfinished | not);
           .status == "completed" and
           (if .name == scan and .conclusion == "failure" then
              any($steps[]; .name == retry and .status == "completed" and .conclusion == "success")
            elif .name == prepare or .name == scan or .name == "Restore Go module cache" then .conclusion == "success"
            elif .name == retry then (.conclusion | IN("success", "skipped"))
            else (.name | IN($required[])) and
              (if $mode == "pr" then .conclusion == "skipped"
               else (.conclusion | IN("success", "skipped")) end)
            end)))}] |
    all(.[]; .valid) and any(.[]; .missing)
  ' "$jobs" >/dev/null 2>&1
}
# normalize_log — Normalize Actions timestamps and cache-save wording before interpreting native logs.
normalize_log() {
  sed -E 's/^[0-9]{4}-[0-9T:.+-]+Z //; s/^Cache saved with the key: /Cache saved with key: /' "$1"
}
# restore_section — Extract the unique cache-action block for the exact requested key.
restore_section() {
  # Select only the action group with this exact key and its following result.
  # Source echoed inside a shell step cannot impersonate a cache-action result.
  normalize_log "$1" | awk -v key="$2" '
    /##\[group\]/ {
      if (wanted) { printf "%s", block; matches++; }
      block=""; wanted=0; restore=($0 ~ /##\[group\]Run actions\/cache\/restore@/)
    }
    restore { block=block $0 "\n"; if ($0 == "  key: " key) wanted=1; }
    END { if (wanted) { printf "%s", block; matches++; } if (matches != 1) exit 1; }
  '
}
# check — Join run, jobs, cache inventory and logs into an exact-source restore and save-policy verdict.
check() {
  [[ "$#" == 9 ]] || fail 'check needs mode, run, attempt, head, key and four evidence paths'
  mode="$1"
  run="$2"
  attempt="$3"
  head="$4"
  key="$5"
  metadata="$6"
  jobs="$7"
  caches="$8"
  logs="$9"
  [[ "$mode" == pr || "$mode" == main ]] || fail 'unsupported observation mode'
  [[ "$run" =~ ^[1-9][0-9]*$ && "$attempt" =~ ^[1-9][0-9]*$ && "$head" =~ ^[a-f0-9]{40}$ ]] || fail 'invalid run identity'
  [[ "$key" =~ ^go-mod-v1-Linux-X64-tests/go-postgresql-fixture-[a-f0-9]{64}$ ]] || fail 'invalid exact fixture cache key'
  jq -e --argjson run "$run" --argjson attempt "$attempt" --arg head "$head" --arg mode "$mode" '
    .id == $run and .run_attempt == $attempt and .head_sha == $head and
    .repository.full_name == "devantler-tech/.github" and
    (if $mode == "pr" then .event == "pull_request" else .event == "push" end)
  ' "$metadata" >/dev/null 2>&1 || fail 'run metadata does not match the current invocation'
  validate_jobs
  test_id=''
  module_save=''
  test_restore=''
  local restore_key
  while IFS=$'\t' read -r id name; do
    log="$logs/$id.log"
    [[ -s "$log" && ! -L "$log" ]] || fail 'missing native Go job log'
    # Catch implicit setup-go savers too, not just named cache/save steps.
    saved="$(normalize_log "$log" | grep -E '^Cache saved with key: (setup-go-|go-mod-|go-build-)' || true)"
    if [[ "$mode" == pr && -n "$saved" ]]; then fail 'pull request wrote a Go cache archive'; fi
    if [[ "$mode" == main && -n "$saved" ]]; then
      while IFS= read -r archive; do
        case "$name" in
        "${prefix}🧪 Test")
          [[ "$archive" == "Cache saved with key: $key" || "$archive" =~ ^Cache\ saved\ with\ key:\ go-build-v1-Linux-X64-[^[:space:]]+-tests/go-postgresql-fixture-test-[a-f0-9]{64}$ ]] || fail 'Test saved an unexpected Go archive'
          ;;
        "${prefix}📊 Code Coverage")
          [[ "$archive" =~ ^Cache\ saved\ with\ key:\ go-build-v1-Linux-X64-[^[:space:]]+-tests/go-postgresql-fixture-coverage-[a-f0-9]{64}$ ]] || fail 'Coverage saved an unexpected Go archive'
          ;;
        *) fail 'non-writer job saved a Go archive' ;;
        esac
      done <<<"$saved"
    fi
    if [[ "$name" == "${prefix}🛡️ Vulnerability Scan" ]]; then
      jq -e --argjson id "$id" '
        [.[].jobs[] | select(.id == $id) | .steps[]] as $steps |
        [$steps[] | select(.name == "Prepare the vulnerability scanner")] as $prepare |
        [$steps[] | select(.name == "🛡️ Scan for known vulnerabilities")] as $first |
        [$steps[] | select(.name == "🛡️ Scan for known vulnerabilities (retry after timeout)")] as $retry |
        ($prepare | length) == 1 and ($prepare[0] | .status == "completed" and .conclusion == "success") and
        ($first | length) == 1 and $first[0].status == "completed" and
        (if $first[0].conclusion == "success" then
          ($retry | length) == 0 or ($retry[0] | .status == "completed" and (.conclusion | IN("skipped", "success")))
        else
          $first[0].conclusion == "failure" and ($retry[0] | .status == "completed" and .conclusion == "success")
        end)
      ' "$jobs" >/dev/null 2>&1 || {
        diagnose_restore "$id"
        fail 'scanner did not exercise its module restore'
      }
      [[ -z "$saved" ]] || fail 'scanner wrote a Go archive'
    else
      jq -e --argjson id "$id" '[.[].jobs[] | select(.id == $id) | .steps[] | select(.name == "Restore Go module cache" and .status == "completed" and .conclusion == "success")] | length == 1' "$jobs" >/dev/null || {
        diagnose_restore "$id"
        fail 'Go job did not restore its module cache'
      }
    fi
    restore_key="$key"
    if [[ "$name" == "${prefix}📦 Tidy" ]]; then
      jq -e --argjson id "$id" '
        any(.[].jobs[]; .id == $id and .labels == ["ubuntu-24.04-arm"])
      ' "$jobs" >/dev/null || fail 'Tidy did not use the expected Arm64 runner'
      restore_key="${key/#go-mod-v1-Linux-X64-/go-mod-v1-Linux-ARM64-}"
    fi
    section="$(restore_section "$log" "$restore_key")" || fail 'missing or ambiguous exact module restore action'
    outcomes="$(grep -E '^Cache (restored from key:|not found for input keys:)' <<<"$section" || true)"
    [[ "$(grep -c . <<<"$outcomes" || true)" == 1 ]] || fail 'module restore action has no unique completed outcome'
    # Main lint is read-only, so a compatible archive cannot accumulate into a
    # new cache. The main Test writer and all other main jobs remain exact-only.
    allow_fallback=false
    if [[ "$mode" == pr || "$name" == "${prefix}🧹 Lint - golangci-lint" ]]; then allow_fallback=true; fi
    while IFS= read -r outcome; do
      if [[ "$outcome" == 'Cache restored from key: '* ]]; then
        restored_key="${outcome#Cache restored from key: }"
        [[ "$restored_key" == "$restore_key" || ("$allow_fallback" == true && "$restored_key" == "${restore_key%-*}-"* && "${restored_key#"${restore_key%-*}-"}" =~ ^[a-f0-9]{64}$) ]] || fail 'module restore returned a key outside its allowed namespace'
      else
        [[ "$outcome" == "Cache not found for input keys: $restore_key" || ("$allow_fallback" == true && "$outcome" == "Cache not found for input keys: $restore_key, ${restore_key%-*}-") ]] || fail 'module miss did not name the requested key'
      fi
    done <<<"$outcomes"
    if [[ "$name" == "${prefix}🧪 Test" ]]; then
      test_id="$id"
      test_restore="$section"
      module_save="$(jq -r --argjson id "$id" '[.[].jobs[] | select(.id == $id) | .steps[] | select(.name == "Save Go module cache" and .status == "completed")] | if length == 1 then .[0].conclusion else "missing" end' "$jobs")"
    fi
  done < <(jq -r --arg prefix "$prefix" --argjson names "$fixture_names" '
    .[].jobs[] | select(.name | startswith($prefix)) |
    select(.name | IN($prefix + $names[0], $prefix + $names[9]) | not) | [.id,.name] | @tsv
  ' "$jobs")
  [[ -n "$test_id" ]] || fail 'missing Test writer'
  jq -e --arg prefix "$prefix" --arg mode "$mode" '
    [.[].jobs[] | select(.name | startswith($prefix)) |
      .name as $job | .steps[] | select(.name | startswith("Save Go")) | {job:$job,name,status,conclusion}] as $saves |
    ($saves | length == 3) and
    all($saves[]; .status == "completed" and
      (if $mode == "pr" then .conclusion == "skipped" else (.conclusion == "success" or .conclusion == "skipped") end)) and
    ($saves | map(.job + "|" + .name) | sort) ==
      ([$prefix+"🧪 Test|Save Go module cache",$prefix+"🧪 Test|Save Go compilation cache",$prefix+"📊 Code Coverage|Save Go compilation cache"] | sort)
  ' "$jobs" >/dev/null || fail 'Go save steps violate the writer policy'
  if [[ "$mode" == main ]]; then
    # Main restores its exact dependency key; falling back would grow an archive.
    if grep -q '^  restore-keys:' <<<"$test_restore"; then fail 'main module restore used fallback keys'; fi
    if grep -Fxq "Cache restored from key: $key" <<<"$test_restore"; then
      [[ "$module_save" == skipped ]] || fail 'exact main hit saved again'
    elif grep -Fxq "Cache not found for input keys: $key" <<<"$test_restore"; then
      [[ "$module_save" == success ]] || fail 'main module miss did not save'
      [[ "$(normalize_log "$logs/$test_id.log" | grep -Fxc "Cache saved with key: $key" || true)" == 1 ]] || fail 'main miss did not publish its exact archive'
    else
      fail 'main restored a non-exact module archive'
    fi
    jq -e --arg key "$key" '
      type == "array" and length > 0 and
      all(.[]; (.total_count | type == "number") and (.actions_caches | type == "array")) and
      ([.[].total_count] | unique | length == 1) and
      ([.[].actions_caches[]] | length) == .[0].total_count and
      ([.[].actions_caches[].id] | length == (unique | length)) and
      ([.[].actions_caches[] | select(.key == $key and .ref == "refs/heads/main")] as $exact |
        ($exact | length == 1) and ($exact[0].size_in_bytes | type == "number" and . > 0))
    ' "$caches" >/dev/null 2>&1 || fail 'main has no single non-empty exact module archive'
  fi
  printf 'PASS: native Go cache policy (%s, run %s attempt %s): all eight Go restores; expected save policy\n' "$mode" "$run" "$attempt"
}
# observe — Collect bounded catalogue-only native evidence, refusing incomplete or stale observations.
observe() {
  [[ "$#" == 0 ]] || fail 'observe takes only the trusted workflow environment'
  [[ "${GITHUB_REPOSITORY:-}" == devantler-tech/.github ]] || fail 'observer is catalogue-only'
  run="${GITHUB_RUN_ID:-}"
  attempt="${GITHUB_RUN_ATTEMPT:-}"
  head="${EXPECTED_HEAD:-}"
  key="${MODULE_CACHE_KEY:-}"
  [[ "$run" =~ ^[1-9][0-9]*$ && "$attempt" =~ ^[1-9][0-9]*$ && "$head" =~ ^[a-f0-9]{40}$ ]] || fail 'invalid trusted run identity'
  case "${GITHUB_EVENT_NAME:-}:${GITHUB_REF:-}" in
  pull_request:refs/pull/*/merge) mode='pr' ;;
  push:refs/heads/main) mode=main ;;
  *) fail 'unsupported catalogue invocation' ;;
  esac
  scratch="$(mktemp -d)"
  trap 'rm -rf "$scratch"' EXIT
  mkdir "$scratch/logs"
  gh api "repos/devantler-tech/.github/actions/runs/$run/attempts/$attempt" >"$scratch/run.json" || fail 'run metadata read failed'
  jobs="$scratch/jobs.json"
  # A successful terminal job can precede its step rows too (#735). Keep the
  # existing read/deadline bounds and the final policy check unchanged.
  job_reads=6
  job_read_interval=15
  for ((read_number = 1; ; read_number++)); do
    gh api --paginate --slurp "repos/devantler-tech/.github/actions/runs/$run/attempts/$attempt/jobs?per_page=50" >"$jobs" || fail 'complete current-attempt job read failed'
    if ((read_number >= job_reads)); then break; fi
    lag_reason='fixture job status not final yet'
    if jobs_predicate false; then
      restore_metadata_pending || break
      lag_reason='fixture restore metadata incomplete'
    elif inventory_changed_during_read; then
      lag_reason='job inventory changed while it was read'
    elif ! jobs_predicate true; then
      break
    fi
    printf 'native-go-cache: %s (read %d of %d); re-reading\n' "$lag_reason" "$read_number" "$job_reads" >&2
    sleep "$job_read_interval"
  done
  validate_jobs
  # Older gh versions print log bytes directly and do not accept this option.
  # Newer versions refuse escape-bearing action logs without the explicit flag.
  # gh 2.104.0 (pflag 1.1.0) prints boolean flags as `--name[=true|false]`.
  gh api --help >"$scratch/gh-api-help" || fail 'cannot determine supported log download interface'
  log_args=()
  if grep -Eq '^[[:space:]]+--allow-escape-sequences(\[=true\|false\])?([[:space:]]|$)' "$scratch/gh-api-help"; then
    log_args+=(--allow-escape-sequences)
  fi
  while IFS= read -r id; do
    gh api "${log_args[@]}" "repos/devantler-tech/.github/actions/jobs/$id/logs" >"$scratch/logs/$id.log" || fail 'Go job log read failed'
  done < <(jq -r --arg prefix "$prefix" --argjson names "$fixture_names" '
    .[].jobs[] | select(.name | startswith($prefix)) |
    select(.name | IN($prefix + $names[0], $prefix + $names[9]) | not) | .id
  ' "$jobs")
  printf '[]\n' >"$scratch/caches.json"
  if [[ "$mode" == main ]]; then
    [[ "$key" =~ ^go-mod-v1-Linux-X64-tests/go-postgresql-fixture-[a-f0-9]{64}$ ]] || fail 'invalid trusted fixture cache key'
    gh api --paginate --slurp "repos/devantler-tech/.github/actions/caches?per_page=100&key=$key&ref=refs%2Fheads%2Fmain" >"$scratch/caches.json" || fail 'complete archive read failed'
  fi
  check "$mode" "$run" "$attempt" "$head" "$key" "$scratch/run.json" "$scratch/jobs.json" "$scratch/caches.json" "$scratch/logs"
}
command="${1:-}"
shift || true
case "$command" in
check) check "$@" ;;
observe) observe "$@" ;;
*) fail 'expected check or observe' ;;
esac
