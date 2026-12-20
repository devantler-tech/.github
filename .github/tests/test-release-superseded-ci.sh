#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export RELEASE_FIXTURE="$work"
export PATH="$work:$PATH"

cat >"$work/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == api ]]
shift
fixture="$RELEASE_FIXTURE"
old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
current=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
prefix=repos/devantler-tech/.github
repo_id=933213756
workflow_id=295904608

run_record() {
  local id="$1" sha="$2" run_number="$3" status="$4" type=pull_request repo="$repo_id"
  local path=.github/workflows/ci.yaml attempt=1 pr=17
  case "$CASE" in
    fork) repo=123 ;;
    merge-group) type=merge_group ;;
    wrong-workflow) path=.github/workflows/cd.yaml ;;
    retry) [[ "$id" != 10 ]] || attempt=2 ;;
    wrong-association) [[ "$id" != 10 ]] || pr=18 ;;
    active-successor) [[ "$id" != 11 ]] || status=in_progress ;;
  esac
  jq -nc --argjson id "$id" --arg sha "$sha" --argjson number "$run_number" \
    --arg status "$status" --arg type "$type" --arg path "$path" --argjson workflow "$workflow_id" \
    --argjson repo "$repo_id" --argjson head_repo "$repo" --argjson attempt "$attempt" --argjson pr "$pr" '
      {id:$id, head_sha:$sha, run_number:$number, status:$status, event:$type, path:$path,
       workflow_id:$workflow, run_attempt:$attempt, repository:{id:$repo}, head_repository:{id:$head_repo},
       head_branch:"codex/fixture", pull_requests:[{number:$pr,head:{ref:"codex/fixture",repo:{id:$head_repo}},
         base:{ref:"main",repo:{id:$repo}}}]}'
}

if [[ "$1" == --method && "$2" == POST ]]; then
  [[ "${3#"$prefix/actions/runs/10/"}" =~ ^(cancel|force-cancel)$ && "$4" == --silent ]]
  echo "${3##*/}" >>"$fixture/posts"
  [[ "$CASE" != reject-cancel || "${3##*/}" != cancel ]]
  exit
fi

if [[ "$1" == --method && "$2" == GET ]]; then
  [[ "$3" == "$prefix/actions/workflows/$workflow_id/runs" ]]
  if [[ "$*" == *"status=pending"* ]]; then
    case "$CASE" in
      no-pending) echo '[{"total_count":0,"workflow_runs":[]}]' ;;
      pending-pages-missing) jq -sc '[{total_count:2,workflow_runs:.}]' < <(run_record 11 "$current" 41 pending) ;;
      *) jq -sc '[{total_count:1,workflow_runs:.}]' < <(run_record 11 "$current" 41 pending) ;;
    esac
    exit
  fi
  [[ "$*" == *"branch=codex/fixture"* ]]
  case "$CASE" in
    no-old) echo '[{"total_count":0,"workflow_runs":[]}]' ;;
    multiple) jq -sc '[{total_count:2,workflow_runs:.}]' < <(run_record 10 "$old" 40 queued; run_record 12 "$old" 39 queued) ;;
    run-pages-missing) jq -sc '[{total_count:2,workflow_runs:.}]' < <(run_record 10 "$old" 40 queued) ;;
    *) jq -sc '[{total_count:1,workflow_runs:.}]' < <(run_record 10 "$old" 40 queued) ;;
  esac
  exit
fi

case "$1" in
  "$prefix/actions/runs/11") run_record 11 "$current" 41 pending ;;
  "$prefix/actions/runs/10")
    if [[ "$CASE" == ordinary-completes && -s "$fixture/posts" ]]; then
      run_record 10 "$old" 40 completed
    else
      run_record 10 "$old" 40 queued
    fi
    ;;
  "$prefix/pulls/17")
    state=open
    if [[ "$CASE" == closed ]]; then state=closed; fi
    if [[ "$CASE" == head-moved && -s "$fixture/posts" ]]; then current=cccccccccccccccccccccccccccccccccccccccc; fi
    jq -nc --arg sha "$current" --arg state "$state" --argjson repo "$repo_id" '
      {number:17,state:$state,merged:false,head:{sha:$sha,ref:"codex/fixture",repo:{id:$repo}},
       base:{ref:"main",repo:{id:$repo}}}'
    ;;
  "$prefix/compare/$old...$current")
    status=ahead
    if [[ "$CASE" == unrelated ]]; then status=diverged; fi
    jq -nc --arg sha "$old" --arg status "$status" '
      {status:$status, ahead_by:1, behind_by:0, base_commit:{sha:$sha}, merge_base_commit:{sha:$sha}}'
    ;;
  "$prefix/actions/runs/10/attempts/1/jobs?per_page=50")
    echo read >>"$fixture/job-reads"
    case "$CASE" in
      jobs-error) echo 'gh: Forbidden (HTTP 403)' >&2; exit 1 ;;
      jobs-transient)
        if [[ $(wc -l <"$fixture/job-reads" | tr -d ' ') == 1 ]]; then
          echo 'gh: Bad Gateway (HTTP 502)' >&2
          exit 1
        fi
        ;;
      jobs-transient-exhausted) echo 'gh: Bad Gateway (HTTP 502)' >&2; exit 1 ;;
    esac
    jq -nc --arg sha "$old" --arg test_case "$CASE" --argjson cancelled "$([[ -s "$fixture/posts" ]] && echo true || echo false)" '
      {run_id:10, run_attempt:1, head_sha:$sha, head_branch:"codex/fixture", steps:[]} as $base |
      [($base + {id:101,name:"Build",status:"completed",conclusion:"success",runner_id:45}),
       ($base + {id:102,name:"CI - Required Checks",status:"queued",runner_id:0,conclusion:null}),
       ($base + {id:103,name:"Clean up",status:"completed",conclusion:"success",runner_id:45})] |
      if $test_case == "cleanup-active" or ($test_case == "activity-after-cancel" and $cancelled) then
        .[2].status = "in_progress"
      elif $test_case == "assigned" then .[1].runner_id = 123
      elif $test_case == "started" then .[1].steps = [{name:"Set up job"}]
      elif $test_case == "different-attempt" then .[1].run_attempt = 2
      elif $test_case == "wrong-head" then .[2].head_sha = "stale"
      elif $test_case == "duplicate-jobs" then .[2].id = 101
      elif $test_case == "two-verdicts" then .[2].name = "CI - Required Checks"
      else . end |
      . as $jobs |
      if $test_case == "job-two-pages" then
        [{total_count:3,jobs:$jobs[0:2]}, {total_count:3,jobs:$jobs[2:]}]
      else
        [{total_count:(if $test_case == "job-page-missing" then 4 else 3 end),jobs:$jobs}]
      end'
    ;;
  *) printf 'Unexpected API request: %s\n' "$1" >&2; exit 2 ;;
esac
STUB

cat >"$work/sleep" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == 60 || "$*" == 2 ]]
STUB
chmod +x "$work/gh" "$work/sleep"

check() {
  local scenario="$1" mode="$2" posts="$3" outcome="$4" result=0
  : >"$work/posts"
  : >"$work/job-reads"
  CASE="$scenario" bash "$root/.github/scripts/release-superseded-ci.sh" "$mode" 11 >"$work/output" 2>&1 || result=$?
  if [[ "$(cat "$work/posts")" != "$posts" ]]; then
    printf 'FAIL: unexpected POST sequence (%s)\n' "$scenario" >&2
    cat "$work/output" >&2
    exit 1
  fi
  if ! case "$outcome" in
    success) [[ "$result" == 0 ]] ;;
    refusal) [[ "$result" == 0 ]] && grep -q '^No run cancelled: ' "$work/output" ;;
    settled) [[ "$result" == 0 ]] && grep -q '^No force cancellation requested' "$work/output" ;;
    error) [[ "$result" != 0 ]] ;;
    *) false ;;
  esac; then
    printf 'FAIL: expected %s for %s, got exit %s\n' "$outcome" "$scenario" "$result" >&2
    cat "$work/output" >&2
    exit 1
  fi
  if [[ "$scenario" == happy && "$mode" == preview ]]; then
    grep -Fxq 'PR 17 replacement 11 waits on superseded run 10, unassigned verdict 102.' "$work/output"
  fi
}

check happy preview '' success
check happy apply $'cancel\nforce-cancel' success
check ordinary-completes apply cancel settled
check head-moved apply cancel settled
check activity-after-cancel apply cancel settled
check reject-cancel apply cancel error
check job-two-pages apply $'cancel\nforce-cancel' success
for scenario in fork merge-group wrong-workflow retry wrong-association active-successor closed no-old \
  multiple unrelated cleanup-active assigned started two-verdicts; do
  check "$scenario" apply '' refusal
done
for scenario in run-pages-missing different-attempt wrong-head duplicate-jobs job-page-missing; do
  check "$scenario" apply '' error
done
check jobs-error apply '' error
[[ $(wc -l <"$work/job-reads" | tr -d ' ') == 1 ]]
check jobs-transient-exhausted apply '' error
[[ $(wc -l <"$work/job-reads" | tr -d ' ') == 3 ]]
check jobs-transient apply $'cancel\nforce-cancel' success
[[ $(wc -l <"$work/job-reads" | tr -d ' ') == 4 ]]

for scenario in happy no-pending pending-pages-missing; do
  : >"$work/posts"
  result=0
  CASE="$scenario" bash "$root/.github/scripts/release-superseded-ci.sh" apply >"$work/output" 2>&1 || result=$?
  case "$scenario" in
    happy) [[ "$result" == 0 && "$(cat "$work/posts")" == $'cancel\nforce-cancel' ]] ;;
    no-pending) [[ "$result" == 0 && ! -s "$work/posts" ]] ;;
    pending-pages-missing) [[ "$result" != 0 && ! -s "$work/posts" ]] ;;
  esac
done

yq -o=json . "$root/.github/workflows/release-superseded-ci.yaml" | jq -e '
  .on == {schedule:[{cron:"3/5 * * * *"}]}
  and .permissions == {} and (.jobs|keys) == ["release"]
  and .concurrency == {group:"release-superseded-catalogue-ci","cancel-in-progress":false}
  and (.jobs.release.permissions == {actions:"write",contents:"read","pull-requests":"read"})
  and (.jobs.release.steps | length == 3)
  and (.jobs.release.steps[1].with == {ref:"${{ github.workflow_sha }}","persist-credentials":false})
  and (.jobs.release.steps[2].env == {GH_TOKEN:"${{ github.token }}"})
  and .jobs.release.steps[2].run == "bash .github/scripts/release-superseded-ci.sh apply"
' >/dev/null

echo 'PASS: cancellation targets only a bound, superseded attempt and rechecks every boundary before force cancellation'
