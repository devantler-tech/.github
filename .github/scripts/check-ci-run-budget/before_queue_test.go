package main

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
)

const (
	pullRunsPath         = "repos/example/repo/actions/runs?head_sha=" + groupPRHead + "&event=pull_request&per_page=50&page=1"
	pullDynamicRunsPath  = "repos/example/repo/actions/runs?head_sha=" + groupPRHead + "&event=dynamic&per_page=50&page=1"
	pullWorkflowRunPath  = "repos/example/repo/actions/runs/64"
	pullQualityRunPath   = "repos/example/repo/actions/runs/66"
	latestJobs           = "/jobs?filter=latest&per_page=100&page=1"
	groupWorkflowRunPath = "repos/example/repo/actions/runs/44"
	stalePullBase        = "9999999999999999999999999999999999999999"
	skipSourcePath       = "repos/devantler-tech/.github/contents/" + feedbackWorkflow + "?ref=" + feedbackOldSource
)

// replaceRun changes one run both where it is read alone and where it is listed.
func replaceRun(t *testing.T, f *groupFixtureAPI, run, list, old, replacement string) {
	t.Helper()
	before := f.responses[run]
	after := strings.Replace(before, old, replacement, 1)
	if after == before || !strings.Contains(f.responses[list], before) {
		t.Fatalf("fixture %s does not contain %q", run, old)
	}
	f.responses[run], f.responses[list] = after, strings.Replace(f.responses[list], before, after, 1)
}

// beforeQueueFixture extends the live group with what Platform's queue really shows:
// one required workflow that skips merge groups, and a Code Quality rule. Both checks
// ran on the pull request two hours before it entered the queue.
func beforeQueueFixture(t *testing.T, o mergeGroupOptions) groupFixtureAPI {
	t.Helper()
	f := groupFixture(t, o)
	for i := 0; i < len(f.pages); i += 2 {
		f.pages[i] = strings.TrimSuffix(f.pages[i], "]") +
			`,{"ruleset_id":8,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_quality","parameters":{"severity":"all"}}]`
	}
	pr := fmt.Sprintf(`{"number":71,"state":"open","head":{"sha":%q},"base":{"sha":%q,"ref":"release/stable","repo":{"id":1234,"full_name":"example/repo"}}}`,
		o.prHead, stalePullBase)
	f.responses[statusPRPath] = pr

	const catalogue = "devantler-tech/.github"
	f.responses["repositories/115"] = `{"id":115,"full_name":"devantler-tech/.github"}`
	f.responses["repos/devantler-tech/.github/branches/main"] = f.responses[feedbackSourcePath]
	compare := fmt.Sprintf("/compare/%s...%s?per_page=1", feedbackOldSource, feedbackNewSource)
	f.responses["repos/"+catalogue+compare] = f.responses["repos/example/catalogue"+compare]
	f.source.File.Repo = catalogue
	f.source.File.URL = "https://github.com/" + catalogue + "/blob/" + feedbackOldSource + "/" + feedbackWorkflow
	f.responses[skipSourcePath] = contentsResponse(t, "file", catalogueWorkflow(t, feedbackWorkflow))
	replaceRun(t, &f, groupWorkflowRunPath, groupRunsPath, `"conclusion":"success"`, `"conclusion":"skipped"`)
	f.responses[groupWorkflowRunPath+latestJobs] = strings.Replace(f.responses[groupWorkflowRunPath+latestJobs],
		`"conclusion":"success"`, `"conclusion":"skipped"`, 1)

	addFeedbackRun(&f.feedbackFixtureAPI, 64, 124, 39, feedbackWorkflow, "pull_request", "required_workflows", "branch")
	addFeedbackRun(&f.feedbackFixtureAPI, 66, 126, 41, "dynamic/github-code-quality/codeql", "dynamic", "workflows", "refs/pull/71/head")
	for _, path := range []string{pullWorkflowRunPath, pullWorkflowRunPath + latestJobs, "repos/example/repo/check-suites/39",
		pullQualityRunPath, pullQualityRunPath + latestJobs, "repos/example/repo/check-suites/41"} {
		f.responses[path] = strings.NewReplacer(o.head, o.prHead, "2026-10-19T00:", "2026-10-18T22:").Replace(f.responses[path])
	}
	f.responses[pullWorkflowRunPath] = string(change(t, []byte(f.responses[pullWorkflowRunPath]), func(run map[string]any) {
		run["pull_requests"] = json.RawMessage("[" + pr + "]")
	}))
	f.responses[pullRunsPath] = fmt.Sprintf(`{"total_count":1,"workflow_runs":[%s]}`, f.responses[pullWorkflowRunPath])
	f.responses[pullDynamicRunsPath] = fmt.Sprintf(`{"total_count":1,"workflow_runs":[%s]}`, f.responses[pullQualityRunPath])
	f.responses[feedbackDynamicRuns] = `{"total_count":0,"workflow_runs":[]}`
	f.beforeQueue = f.source
	f.beforeQueue.ID, f.beforeQueue.DatabaseID, f.beforeQueue.Event = "WFR_workflow64", 64, "pull_request"
	f.beforeQueue.CheckSuite.DatabaseID, f.beforeQueue.CheckSuite.Commit.OID = 39, o.prHead
	f.beforeQueue.Workflow.DatabaseID = 64
	return f
}

func contentsResponse(t *testing.T, kind, text string) string {
	t.Helper()
	body, err := json.Marshal(map[string]string{"type": kind, "path": feedbackWorkflow, "encoding": "base64",
		"content": base64.StdEncoding.EncodeToString([]byte(text))})
	if err != nil {
		t.Fatal(err)
	}
	return string(body)
}

func TestMergeGroupReportsWhereSkippedChecksRan(t *testing.T) {
	o := groupOptions()
	f := beforeQueueFixture(t, o)
	got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
	if code != 1 || got.State != "over_budget" || got.ElapsedSeconds == nil || *got.ElapsedSeconds != 974 || got.LastRunID != 42 {
		t.Fatalf("the checks before the queue changed the queue's clock: %+v code=%d", got, code)
	}
	if len(got.Workflows) != 1 || got.Workflows[0].Run.State != "event_skipped" || len(got.Managed) != 0 || got.BeforeQueue == nil {
		t.Fatalf("a skipped check was reported as one that ran: %+v", got)
	}
	before := got.BeforeQueue
	if before.PullBase != stalePullBase || len(before.Workflows) != 1 || before.Workflows[0].Run.RunID != 64 ||
		before.Workflows[0].Run.Head != o.prHead || len(before.Managed) != 1 || before.Managed[0].RunID != 66 ||
		before.Managed[0].ManagedService != codeQuality || before.Managed[0].Head != o.prHead {
		t.Fatalf("wrong runs before the queue: %+v", before)
	}
}

func TestMergeGroupNamesTheRuleThatSkipsQueues(t *testing.T) {
	o := groupOptions()
	f := beforeQueueFixture(t, o)
	got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
	if code != 1 || len(got.NotApplied) != 1 || got.NotApplied[0] != "code-scanning" {
		t.Fatalf("the receipt does not say that code scanning was not applied: %+v code=%d", got, code)
	}
}

// A check that never ran must never count as passed, whatever GitHub's rule record says.
func TestMergeGroupRefusesChecksThatDidNotRunBeforeTheQueue(t *testing.T) {
	const skipped, quality = "skipped_workflows_unproven_before_queue", "code_quality_unproven_before_queue"
	const noRuns = `{"total_count":0,"workflow_runs":[]}`
	jobSkipped := func(run string) func(*testing.T, *groupFixtureAPI) {
		return func(_ *testing.T, f *groupFixtureAPI) {
			f.responses[run+latestJobs] = strings.Replace(f.responses[run+latestJobs], `"conclusion":"success"`, `"conclusion":"skipped"`, 1)
		}
	}
	runChanged := func(run, list, old, replacement string) func(*testing.T, *groupFixtureAPI) {
		return func(t *testing.T, f *groupFixtureAPI) { replaceRun(t, f, run, list, old, replacement) }
	}
	finishedAt := func(run, clock string) func(*testing.T, *groupFixtureAPI) {
		return func(_ *testing.T, f *groupFixtureAPI) {
			f.responses[run+latestJobs] = strings.Replace(f.responses[run+latestJobs], "2026-10-18T22:10:00Z", clock, 1)
		}
	}
	skipSource := func(kind, old, replacement string) func(*testing.T, *groupFixtureAPI) {
		return func(t *testing.T, f *groupFixtureAPI) {
			text := catalogueWorkflow(t, feedbackWorkflow)
			f.responses[skipSourcePath] = contentsResponse(t, kind, strings.Replace(text, old, replacement, 1))
		}
	}
	for _, test := range []struct {
		name, reason string
		mutate       func(*testing.T, *groupFixtureAPI)
	}{
		{"workflow never ran", skipped, func(_ *testing.T, f *groupFixtureAPI) { f.responses[pullRunsPath] = noRuns }},
		{"workflow skipped on the pull request too", skipped, runChanged(pullWorkflowRunPath, pullRunsPath, `"conclusion":"success"`, `"conclusion":"skipped"`)},
		{"workflow ran no job", skipped, jobSkipped(pullWorkflowRunPath)},
		{"workflow failed", skipped, runChanged(pullWorkflowRunPath, pullRunsPath, `"conclusion":"success"`, `"conclusion":"failure"`)},
		{"workflow still running", skipped, runChanged(pullWorkflowRunPath, pullRunsPath, `"status":"completed"`, `"status":"in_progress"`)},
		{"workflow finished after entry", skipped, finishedAt(pullWorkflowRunPath, "2026-10-19T00:00:00Z")},
		{"workflow from another source", skipped, func(_ *testing.T, f *groupFixtureAPI) { f.beforeQueue.File.Repo = "example/repo" }},
		{"workflow runs unreadable", skipped, func(_ *testing.T, f *groupFixtureAPI) { delete(f.responses, pullRunsPath) }},
		{"Code Quality never ran", quality, func(_ *testing.T, f *groupFixtureAPI) { f.responses[pullDynamicRunsPath] = noRuns }},
		{"Code Quality skipped", quality, runChanged(pullQualityRunPath, pullDynamicRunsPath, `"conclusion":"success"`, `"conclusion":"skipped"`)},
		{"Code Quality ran no job", quality, jobSkipped(pullQualityRunPath)},
		{"Code Quality failed", quality, runChanged(pullQualityRunPath, pullDynamicRunsPath, `"conclusion":"success"`, `"conclusion":"failure"`)},
		{"Code Quality still running", quality, runChanged(pullQualityRunPath, pullDynamicRunsPath, `"status":"completed"`, `"status":"in_progress"`)},
		{"Code Quality finished after entry", quality, finishedAt(pullQualityRunPath, "2026-10-19T00:00:00Z")},
		{"Code Quality of another pull request", quality, runChanged(pullQualityRunPath, pullDynamicRunsPath, "refs/pull/71/head", "refs/pull/72/head")},
		{"Code Quality runs unreadable", quality, func(_ *testing.T, f *groupFixtureAPI) { delete(f.responses, pullDynamicRunsPath) }},
		{"Code Quality now runs in the queue", "merge_group_code_quality_unsupported", func(_ *testing.T, f *groupFixtureAPI) {
			f.responses[feedbackDynamicRuns] = strings.ReplaceAll(f.responses[pullDynamicRunsPath], groupPRHead, head)
		}},
		{"queue analyses unreadable", "merge_group_code_quality_unsupported", func(_ *testing.T, f *groupFixtureAPI) {
			delete(f.responses, feedbackDynamicRuns)
		}},
		{"pull request moved on", "pull_request_before_queue_unverified", func(_ *testing.T, f *groupFixtureAPI) {
			f.responses[statusPRPath] = strings.Replace(f.responses[statusPRPath], groupPRHead, head, 1)
		}},
		{"evidence changes while it is read", "checks_before_queue_changed", func(_ *testing.T, f *groupFixtureAPI) {
			f.changes[pullDynamicRunsPath] = noRuns
		}},
		{"evidence is replaced by another passing result", "checks_before_queue_changed", func(_ *testing.T, f *groupFixtureAPI) {
			jobs := pullQualityRunPath + latestJobs
			f.changes[jobs] = strings.Replace(f.responses[jobs], "T22:10:00Z", "T22:11:00Z", 1)
		}},
		{"skip condition changed", "required_workflows_unverified", skipSource("file", "github.event_name != 'merge_group'", "github.event_name != 'push'")},
		{"job added outside the condition", "required_workflows_unverified", skipSource("file", "\n  tidy:\n", "\n  extra:\n    runs-on: x\n\n  tidy:\n")},
		{"skip source is not a file", "required_workflows_unverified", skipSource("symlink", "", "")},
		{"skip source unreadable", "required_workflows_unverified", func(_ *testing.T, f *groupFixtureAPI) { delete(f.responses, skipSourcePath) }},
		{"skipped run with a job that ran", "required_workflows_unverified", func(_ *testing.T, f *groupFixtureAPI) {
			jobs := groupWorkflowRunPath + latestJobs
			f.responses[jobs] = strings.Replace(f.responses[jobs], `"conclusion":"skipped"`, `"conclusion":"success"`, 1)
		}},
	} {
		t.Run(test.name, func(t *testing.T) {
			o := groupOptions()
			f := beforeQueueFixture(t, o)
			test.mutate(t, &f)
			got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
			if code != 2 || got.State != "unknown" || got.Reason != test.reason || got.ElapsedSeconds != nil || got.BeforeQueue != nil {
				t.Fatalf("got %s/%s code=%d with evidence %+v; want unknown/%s", got.State, got.Reason, code, got.BeforeQueue, test.reason)
			}
		})
	}
}

func TestMergeGroupAcceptsSkipAfterAnUnrelatedEdit(t *testing.T) {
	o := groupOptions()
	f := beforeQueueFixture(t, o)
	text := catalogueWorkflow(t, feedbackWorkflow)
	f.responses[skipSourcePath] = contentsResponse(t, "file", strings.Replace(text, "timeout-minutes: 5\n", "timeout-minutes: 6\n", 1))
	if got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime()); code != 1 || got.State != "over_budget" {
		t.Fatalf("an edit outside the condition stopped the receipt: %+v code=%d", got, code)
	}
}

func TestMergeGroupFailureNeedsNoEvidenceFromBeforeTheQueue(t *testing.T) {
	o := groupOptions()
	f := beforeQueueFixture(t, o)
	replaceRun(t, &f, groupWorkflowRunPath, groupRunsPath, `"conclusion":"skipped"`, `"conclusion":"failure"`)
	f.responses[pullDynamicRunsPath] = `{"total_count":0,"workflow_runs":[]}`
	got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
	if code != 1 || got.State != "ci_failed" || got.BeforeQueue != nil || f.calls[pullDynamicRunsPath] != 0 {
		t.Fatalf("a failed group was not reported as failed: %+v code=%d", got, code)
	}
}
