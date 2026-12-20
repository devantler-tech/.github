package main

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

const feedbackPRRuns = "repos/example/repo/actions/runs?head_sha=" + head + "&event=pull_request&per_page=50&page=1"
const feedbackDynamicRuns = "repos/example/repo/actions/runs?head_sha=" + head + "&event=dynamic&per_page=50&page=1"
const feedbackSourcePath = "repos/example/catalogue/branches/main"
const feedbackWorkflow = ".github/workflows/validate-go-project.yaml"
const feedbackOldSource = "cccccccccccccccccccccccccccccccccccccccc"
const feedbackNewSource = "dddddddddddddddddddddddddddddddddddddddd"

type feedbackFixtureAPI struct {
	statusFixtureAPI
	source  workflowSource
	finalPR string
}

func (f *feedbackFixtureAPI) read(ctx context.Context, path string) ([]byte, error) {
	if path == statusPRPath && f.finalPR != "" && f.calls[feedbackPRRuns] >= 2 {
		return []byte(f.finalPR), nil
	}
	return f.statusFixtureAPI.read(ctx, path)
}

func (f *feedbackFixtureAPI) readWorkflowSource(_ context.Context, node string) (workflowSource, error) {
	if node != f.source.ID {
		return workflowSource{}, fmt.Errorf("unavailable workflow source")
	}
	return f.source, nil
}

func feedbackFixture(t *testing.T, o statusOptions) feedbackFixtureAPI {
	t.Helper()
	status := statusFixture(o)
	status.first.Ref.Classic, status.final.Ref.Classic = json.RawMessage("null"), json.RawMessage("null")
	rules := fmt.Sprintf(`[
		{"ruleset_id":5,"ruleset_source":"example","ruleset_source_type":"Organization","type":"workflows",
		 "parameters":{"workflows":[{"repository_id":115,"ref":"refs/heads/main","path":%q}]}},
		{"ruleset_id":6,"ruleset_source":"example","ruleset_source_type":"Organization","type":"required_status_checks",
		 "parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"CI - Required Checks"}]}},
		{"ruleset_id":7,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_scanning",
		 "parameters":{"code_scanning_tools":[{"tool":"CodeQL","alerts_threshold":"all","security_alerts_threshold":"all"}]}},
		{"ruleset_id":8,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_quality","parameters":{"severity":"all"}}
	]`, feedbackWorkflow)
	status.pages = []string{rules, "[]", rules, "[]", rules, "[]", rules, "[]"}
	status.responses["repositories/115"] = `{"id":115,"full_name":"example/catalogue"}`
	status.responses[feedbackSourcePath] = fmt.Sprintf(`{"name":"main","protected":true,"commit":{"sha":%q}}`, feedbackNewSource)
	status.responses[fmt.Sprintf("repos/example/catalogue/compare/%s...%s?per_page=1", feedbackOldSource, feedbackNewSource)] =
		fmt.Sprintf(`{"status":"ahead","ahead_by":1,"behind_by":0,"base_commit":{"sha":%q},"merge_base_commit":{"sha":%q}}`, feedbackOldSource, feedbackOldSource)
	f := feedbackFixtureAPI{statusFixtureAPI: status}
	pr := fmt.Sprintf(`[{"number":71,"head":{"sha":%q},"base":{"sha":%q,"ref":"release/stable","repo":{"id":1234}}}]`, o.head, o.baseSHA)
	linkedRun := func(raw string) string {
		return string(change(t, []byte(raw), func(v map[string]any) { v["pull_requests"] = json.RawMessage(pr) }))
	}
	workflow := addFeedbackRun(&f, 44, 104, 19, feedbackWorkflow, "pull_request", "required_workflows", "branch")
	f.source.ID, f.source.DatabaseID, f.source.Event, f.source.RunAttempt = "WFR_workflow44", 44, "pull_request", 1
	f.source.File.Path, f.source.File.Repo = feedbackWorkflow, "example/catalogue"
	f.source.File.URL = "https://github.com/example/catalogue/blob/" + feedbackOldSource + "/" + feedbackWorkflow
	f.source.CheckSuite.DatabaseID, f.source.CheckSuite.Repository.Name, f.source.CheckSuite.Commit.OID = 19, "example/repo", head
	f.source.Workflow.DatabaseID = 44
	f.responses[feedbackPRRuns] = fmt.Sprintf(`{"total_count":2,"workflow_runs":[%s,%s]}`, linkedRun(f.responses[statusRunPath]), linkedRun(workflow))
	scanning := addFeedbackRun(&f, 45, 105, 20, "dynamic/github-code-scanning/codeql", "dynamic", "workflows", "refs/pull/71/head")
	quality := addFeedbackRun(&f, 46, 106, 21, "dynamic/github-code-quality/codeql", "dynamic", "workflows", "refs/pull/71/head")
	f.responses[feedbackDynamicRuns] = fmt.Sprintf(`{"total_count":2,"workflow_runs":[%s,%s]}`, scanning, quality)
	return f
}

func addFeedbackRun(f *feedbackFixtureAPI, runID, jobID, suite uint64, path, event, kind, branch string) string {
	prefix := "repos/example/repo"
	runPath := fmt.Sprintf("%s/actions/runs/%d", prefix, runID)
	workflowURL := fmt.Sprintf("https://api.github.com/%s/actions/%s/%d", prefix, kind, runID)
	run := fmt.Sprintf(`{"id":%d,"node_id":"WFR_workflow%d","run_attempt":1,"repository":{"id":1234,"full_name":"example/repo"},"head_sha":%q,"head_branch":%q,"path":%q,"event":%q,"status":"completed","conclusion":"success","created_at":"2026-10-19T00:00:00Z","workflow_id":%d,"workflow_url":%q,"check_suite_id":%d}`, runID, runID, head, branch, path, event, runID, workflowURL, suite)
	f.responses[runPath] = run
	f.responses[runPath+"/jobs?filter=latest&per_page=100&page=1"] = fmt.Sprintf(`{"total_count":1,"jobs":[{"id":%d,"run_id":%d,"run_attempt":1,"head_sha":%q,"status":"completed","conclusion":"success","started_at":"2026-10-19T00:09:00Z","completed_at":"2026-10-19T00:10:00Z"}]}`, jobID, runID, head)
	f.responses[fmt.Sprintf("%s/actions/workflows/%d", prefix, runID)] =
		fmt.Sprintf(`{"id":%d,"path":%q,"state":"active","url":%q}`, runID, path, workflowURL)
	f.responses[fmt.Sprintf("%s/check-suites/%d", prefix, suite)] =
		fmt.Sprintf(`{"id":%d,"head_sha":%q,"head_branch":%q,"status":"completed","conclusion":"success","app":{"id":15368,"slug":"github-actions"},"repository":{"id":1234,"full_name":"example/repo"}}`, suite, head, branch)
	return run
}

func TestPRFeedbackJoinsAllRequirementKinds(t *testing.T) {
	o := statusFixtureOptions()
	api := feedbackFixture(t, o)
	got, code := inspectPRFeedback(context.Background(), &api, o, time.Now())
	if code != 1 || got.State != "over_budget" || got.ElapsedSeconds == nil || *got.ElapsedSeconds != 974 ||
		got.LastRunID != 42 || len(got.Statuses) != 1 || len(got.Workflows) != 1 || len(got.Managed) != 2 ||
		got.Workflows[0].RefHead != feedbackNewSource || api.calls[feedbackPRRuns] != 2 || api.calls[feedbackSourcePath] != 2 {
		t.Fatalf("unexpected whole-PR evidence: %+v code=%d", got, code)
	}
}

func TestPRFeedbackMeasuresSettledStatusWhileItsParentRuns(t *testing.T) {
	o := statusFixtureOptions()
	api := feedbackFixture(t, o)
	activate := func(raw string) string {
		return strings.Replace(raw, `"status":"completed","conclusion":"success"`, `"status":"queued","conclusion":null`, 1)
	}
	api.responses[statusRunPath] = activate(api.responses[statusRunPath])
	api.responses[feedbackPRRuns] = activate(api.responses[feedbackPRRuns])

	got, code := inspectPRFeedback(context.Background(), &api, o, time.Now())
	if code != 1 || got.State != "over_budget" || got.ElapsedSeconds == nil || *got.ElapsedSeconds != 974 || got.LastRunID != 42 {
		t.Fatalf("successful status was held by unrelated parent jobs: %+v code=%d", got, code)
	}
}

func TestPRFeedbackRefusesIncompleteOrChangedEvidence(t *testing.T) {
	for _, tc := range []struct {
		name, path, old, replacement, reason string
		late                                 bool
	}{
		{name: "partial workflow page", path: feedbackPRRuns, old: `"total_count":2`, replacement: `"total_count":3`, reason: "pull_request_runs_unverified"},
		{name: "workflow linked to other PR", path: feedbackPRRuns, old: `"number":71`, replacement: `"number":72`, reason: "required_statuses_unverified"},
		{name: "unprotected source ref", path: feedbackSourcePath, old: `"protected":true`, replacement: `"protected":false`, reason: "required_workflows_unverified"},
		{name: "required workflow did not run", path: "repos/example/repo/actions/runs/44", old: `"conclusion":"success"`, replacement: `"conclusion":"skipped"`, reason: "required_workflows_unverified"},
		{name: "required workflow is still running", path: "repos/example/repo/actions/runs/44", old: `"status":"completed","conclusion":"success"`, replacement: `"status":"in_progress","conclusion":null`, reason: "required_workflows_unverified"},
		{name: "missing managed analysis", path: feedbackDynamicRuns, old: "github-code-quality", replacement: "other-service", reason: "managed_outcomes_unverified"},
		{name: "managed attempt changes", path: feedbackDynamicRuns, old: `"run_attempt":1`, replacement: `"run_attempt":2`, reason: "managed_runs_changed", late: true},
		{name: "source branch moves", path: feedbackSourcePath, old: feedbackNewSource, replacement: feedbackOldSource, reason: "workflow_source_ref_changed", late: true},
		{name: "PR head changes during managed inspection", path: statusPRPath, old: head, replacement: managedBase, reason: "managed_outcomes_unverified", late: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := statusFixtureOptions()
			api := feedbackFixture(t, o)
			updated := strings.ReplaceAll(api.responses[tc.path], tc.old, tc.replacement)
			if tc.late {
				api.changes[tc.path] = updated
			} else {
				api.responses[tc.path] = updated
			}
			got, code := inspectPRFeedback(context.Background(), &api, o, time.Now())
			if code != 2 || got.Reason != tc.reason || got.ElapsedSeconds != nil || len(got.Statuses) != 0 {
				t.Fatalf("bad evidence admitted: %+v code=%d, want %s", got, code, tc.reason)
			}
		})
	}
}

func TestPRFeedbackBudgetUsesEarliestOriginalClock(t *testing.T) {
	start := time.Date(2026, 12, 15, 0, 0, 0, 0, time.UTC)
	for _, test := range []struct {
		seconds, exit int
		want          string
	}{{899, 0, "within_budget"}, {900, 1, "over_budget"}, {901, 1, "over_budget"}} {
		r := initialFeedbackReceipt()
		r.Statuses = []statusEvidence{{CreatedAt: start.Format(time.RFC3339), JobCompletedAt: start.Add(5 * time.Minute).Format(time.RFC3339), RunID: 1}}
		r.Managed = []receipt{{CreatedAt: start.Add(time.Minute).Format(time.RFC3339),
			CompletedAt: start.Add(time.Duration(test.seconds) * time.Second).Format(time.RFC3339), RunID: 2, Attempt: 3}}
		if code := r.measure(); code != test.exit || r.State != test.want || r.LastRunID != 2 ||
			r.ElapsedSeconds == nil || *r.ElapsedSeconds != float64(test.seconds) {
			t.Fatalf("wrong boundary: %+v code=%d, want %s", r, code, test.want)
		}
	}
}

func TestPRFeedbackRebindsPRAfterManagedVerification(t *testing.T) {
	o := statusFixtureOptions()
	api := feedbackFixture(t, o)
	api.finalPR = strings.ReplaceAll(api.responses[statusPRPath], head, managedBase)
	got, code := inspectPRFeedback(context.Background(), &api, o, time.Now())
	if code != 2 || got.Reason != "subject_or_policy_changed" || got.ElapsedSeconds != nil {
		t.Fatalf("changed current subject admitted: %+v code=%d", got, code)
	}
}

func TestPRFeedbackRevalidatesFailures(t *testing.T) {
	for _, failed := range []struct {
		runID                          int
		inventory, reason, changedRuns string
		suiteID                        int
	}{
		{44, feedbackPRRuns, "required_workflow_failed", "pull_request_runs_changed", 0},
		{45, feedbackDynamicRuns, "required_managed_analysis_failed", "managed_runs_changed", 20},
	} {
		for _, scenario := range []struct {
			name, state, reason string
			code                int
		}{
			{"stable", "ci_failed", failed.reason, 1},
			{"head changes", "unknown", "subject_or_policy_changed", 2},
			{"attempt changes", "unknown", failed.changedRuns, 2},
		} {
			t.Run(failed.reason+"/"+scenario.name, func(t *testing.T) {
				o := statusFixtureOptions()
				api := feedbackFixture(t, o)
				runPath := fmt.Sprintf("repos/example/repo/actions/runs/%d", failed.runID)
				markFailed := func(raw string) string {
					return strings.Replace(raw, `"conclusion":"success"`, `"conclusion":"failure"`, 1)
				}
				api.responses[runPath] = markFailed(api.responses[runPath])
				if failed.suiteID != 0 {
					suitePath := fmt.Sprintf("repos/example/repo/check-suites/%d", failed.suiteID)
					api.responses[suitePath] = markFailed(api.responses[suitePath])
				}
				changeRun := func(update func(map[string]any)) string {
					return string(change(t, []byte(api.responses[failed.inventory]), func(page map[string]any) {
						for _, item := range page["workflow_runs"].([]any) {
							run := item.(map[string]any)
							if run["id"] == float64(failed.runID) {
								update(run)
							}
						}
					}))
				}
				api.responses[failed.inventory] = changeRun(func(run map[string]any) { run["conclusion"] = "failure" })
				if scenario.name == "head changes" {
					api.finalPR = strings.ReplaceAll(api.responses[statusPRPath], head, managedBase)
				}
				if scenario.name == "attempt changes" {
					api.changes[failed.inventory] = changeRun(func(run map[string]any) { run["run_attempt"] = 2 })
				}
				got, code := inspectPRFeedback(context.Background(), &api, o, time.Now())
				if code != scenario.code || got.State != scenario.state || got.Reason != scenario.reason || got.ElapsedSeconds != nil {
					t.Fatalf("got %+v code=%d, want %s/%s code=%d", got, code, scenario.state, scenario.reason, scenario.code)
				}
			})
		}
	}
}
