package main

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

const groupRunsPath = "repos/example/repo/actions/runs?head_sha=" + head + "&event=merge_group&per_page=50&page=1"
const groupStatusSource = "WFR_groupstatus"
const groupPrefixHead = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
const groupPRHead = "ffffffffffffffffffffffffffffffffffffffff"

type groupFixtureAPI struct {
	feedbackFixtureAPI
	queueCalls          int
	queue               mergeQueuePage
	finalQueue          *mergeQueuePage
	status              workflowSource
	rerunAfterQueueRead bool
}

func (f *groupFixtureAPI) readMergeQueue(_ context.Context, _ policyOptions, _ uint64, cursor string) (mergeQueuePage, error) {
	if cursor != "" {
		return mergeQueuePage{}, fmt.Errorf("unexpected queue cursor")
	}
	f.queueCalls++
	if f.queueCalls == 2 && f.rerunAfterQueueRead {
		run := f.responses["repos/example/repo/actions/runs/44"]
		rerun := strings.Replace(run, `"run_attempt":1`, `"run_attempt":2`, 1)
		f.changes[groupRunsPath] = strings.Replace(f.responses[groupRunsPath], run, rerun, 1)
	}
	if f.queueCalls > 1 && f.finalQueue != nil {
		return *f.finalQueue, nil
	}
	return f.queue, nil
}

func (f *groupFixtureAPI) readWorkflowSource(ctx context.Context, node string) (workflowSource, error) {
	if node == groupStatusSource {
		return f.status, nil
	}
	return f.feedbackFixtureAPI.readWorkflowSource(ctx, node)
}

func groupOptions() mergeGroupOptions {
	return mergeGroupOptions{statusOptions: statusFixtureOptions(), prHead: groupPRHead}
}

func groupFixture(t *testing.T, o mergeGroupOptions) groupFixtureAPI {
	t.Helper()
	f := groupFixtureAPI{feedbackFixtureAPI: feedbackFixture(t, o.statusOptions)}
	// Code scanning is a PR-only rule. Code Quality is tested independently
	// below because its absence from native group runs is not authoritative.
	var rules []json.RawMessage
	if err := json.Unmarshal([]byte(f.pages[0]), &rules); err != nil {
		t.Fatal(err)
	}
	rules = append(rules[:3], json.RawMessage(`{"ruleset_id":9,"ruleset_source":"example/repo","ruleset_source_type":"Repository","type":"merge_queue","parameters":{}}`))
	rulesJSON, err := json.Marshal(rules)
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < len(f.pages); i += 2 {
		f.pages[i] = string(rulesJSON)
	}

	setBranch := func(path, nodeID string) string {
		run := change(t, []byte(f.responses[path]), func(fields map[string]any) {
			fields["event"] = "merge_group"
			fields["head_branch"] = "gh-readonly-queue/release/stable/pr-71-" + groupPrefixHead
			fields["node_id"] = nodeID
		})
		f.responses[path] = string(run)
		return string(run)
	}
	status := setBranch(statusRunPath, groupStatusSource)
	workflow := setBranch("repos/example/repo/actions/runs/44", f.source.ID)
	f.source.Event = "merge_group"
	f.status.ID, f.status.DatabaseID, f.status.Event, f.status.RunAttempt = groupStatusSource, 42, "merge_group", 2
	f.status.File.Path, f.status.File.Repo = ".github/workflows/ci.yaml", o.repository
	f.status.File.URL = "https://github.com/" + o.repository + "/blob/" + o.head + "/" + f.status.File.Path
	f.status.CheckSuite.DatabaseID, f.status.CheckSuite.Commit.OID = 17, o.head
	f.status.CheckSuite.Repository.Name, f.status.Workflow.DatabaseID = o.repository, 123
	// An unrelated recovery workflow must not extend or block this receipt.
	unrelated := addFeedbackRun(&f.feedbackFixtureAPI, 61, 108, 25, ".github/workflows/recovery.yaml", "merge_group",
		"workflows", "gh-readonly-queue/release/stable/pr-71-"+groupPrefixHead)
	f.responses[groupRunsPath] = fmt.Sprintf(`{"total_count":3,"workflow_runs":[%s,%s,%s]}`, status, workflow, unrelated)

	var page struct {
		Total   *uint64           `json:"totalCount"`
		Nodes   []mergeQueueEntry `json:"nodes"`
		HasNext *bool             `json:"hasNextPage"`
	}
	raw := fmt.Sprintf(`{"totalCount":2,"hasNextPage":false,"nodes":[
		{"id":"MQE_first","position":1,"state":"MERGEABLE","enqueuedAt":"2026-10-18T23:59:51Z",
		 "baseCommit":{"oid":%q},"headCommit":{"oid":%q},
		 "pullRequest":{"number":70,"state":"OPEN","isDraft":false,"headRefOid":%q,"baseRefName":"release/stable"}},
		{"id":"MQE_second","position":2,"state":"AWAITING_CHECKS","enqueuedAt":"2026-10-18T23:59:59Z",
		 "baseCommit":{"oid":%q},"headCommit":{"oid":%q},
		 "pullRequest":{"number":71,"state":"OPEN","isDraft":false,"headRefOid":%q,"baseRefName":"release/stable"}}]}`,
		o.baseSHA, groupPrefixHead, feedbackOldSource, groupPrefixHead, o.head, o.prHead)
	if err := json.Unmarshal([]byte(raw), &page); err != nil {
		t.Fatal(err)
	}
	f.queue = mergeQueuePage{ID: "MQ_live", Total: page.Total, Nodes: page.Nodes, HasNext: page.HasNext}
	ref := "refs/heads/gh-readonly-queue/release/stable/pr-71-" + groupPrefixHead
	f.responses["repos/example/repo/git/ref/heads/"+strings.TrimPrefix(ref, "refs/heads/")] =
		fmt.Sprintf(`{"ref":%q,"object":{"type":"commit","sha":%q}}`, ref, o.head)
	for _, ancestor := range []string{o.baseSHA, groupPrefixHead} {
		f.responses["repos/example/repo/compare/"+ancestor+"..."+o.head+"?per_page=1"] =
			fmt.Sprintf(`{"status":"ahead","ahead_by":1,"behind_by":0,"base_commit":{"sha":%q},"merge_base_commit":{"sha":%q}}`, ancestor, ancestor)
	}
	return f
}

func groupFixtureTime() time.Time {
	return time.Date(2026, 10, 19, 2, 0, 0, 0, time.UTC)
}

func withCodeQualityRule(f *groupFixtureAPI) {
	for i := 0; i < len(f.pages); i += 2 {
		f.pages[i] = strings.TrimSuffix(f.pages[i], "]") +
			`,{"ruleset_id":8,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_quality","parameters":{"severity":"all"}}]`
	}
}

func TestMergeGroupTimesTheRequiredVerdictOnTheLiveIntegration(t *testing.T) {
	o := groupOptions()
	for _, seconds := range []int{899, 900, 901} {
		f := groupFixture(t, o)
		// GitHub does not evaluate its Code Quality rule on a merge group.
		withCodeQualityRule(&f)
		created := time.Date(2026, 10, 19, 0, 0, 0, 0, time.UTC)
		completed := created.Add(time.Duration(seconds) * time.Second).Format(time.RFC3339)
		for _, path := range []string{statusJobPath, checkPath} {
			value := strings.ReplaceAll(f.responses[path], "00:16:14Z", strings.TrimPrefix(completed, "2026-10-19T"))
			value = strings.ReplaceAll(value, "00:16:00Z", "00:14:00Z")
			f.responses[path] = strings.ReplaceAll(value, "00:15:25Z", "00:13:00Z")
		}
		got, code := inspectMergeGroupFeedback(context.Background(), &f, o, groupFixtureTime())
		want, wantCode := "within_budget", 0
		if seconds >= 900 {
			want, wantCode = "over_budget", 1
		}
		if code != wantCode || got.State != want || got.Queue == nil || got.Queue.EntryID != "MQE_second" ||
			got.Queue.GroupBase != groupPrefixHead || f.queueCalls != 2 || f.calls[groupRunsPath] != 2 ||
			got.ElapsedSeconds == nil || *got.ElapsedSeconds != float64(seconds) || got.LastRunID != 42 ||
			len(got.Workflows) != 1 || len(got.Managed) != 0 {
			t.Fatalf("wrong group receipt at %ds: %+v code=%d", seconds, got, code)
		}
	}
}

func TestMergeGroupRefusesStaleOrIncompleteEvidence(t *testing.T) {
	cases := []struct {
		name, reason string
		mutate       func(*groupFixtureAPI)
	}{
		{"wrong path", "merge_group_runs_unverified", func(f *groupFixtureAPI) {
			f.responses[groupRunsPath] = strings.ReplaceAll(f.responses[groupRunsPath], "pr-71-", "pr-72-")
		}},
		{"old runs from a previous admission", "merge_group_runs_unverified", func(f *groupFixtureAPI) {
			f.queue.Nodes[1].EnqueuedAt = "2026-10-19T00:01:00Z"
		}},
		{"unqueued", "merge_group_identity_unverified", func(f *groupFixtureAPI) {
			f.queue.Nodes = []mergeQueueEntry{}
		}},
		{"queued without group", "merge_group_identity_unverified", func(f *groupFixtureAPI) {
			f.queue.Nodes[1].State, f.queue.Nodes[1].Head, f.queue.Nodes[1].Base = "QUEUED", nil, nil
		}},
		{"incomplete prefix", "merge_group_identity_unverified", func(f *groupFixtureAPI) {
			f.queue.Nodes[0].Head = &mergeQueueCommit{OID: feedbackNewSource}
		}},
		{"unrelated integration parent", "merge_group_identity_unverified", func(f *groupFixtureAPI) {
			delete(f.responses, "repos/example/repo/compare/"+groupPrefixHead+"..."+head+"?per_page=1")
		}},
		{"job not finished", "required_statuses_unverified", func(f *groupFixtureAPI) {
			f.responses[checkPath] = strings.ReplaceAll(f.responses[checkPath], `"status":"completed"`, `"status":"queued"`)
		}},
		{"bad workflow provenance", "required_status_sources_unverified", func(f *groupFixtureAPI) {
			f.status.File.URL = strings.ReplaceAll(f.status.File.URL, head, groupPrefixHead)
		}},
		{"attempt changes", "merge_group_runs_changed", func(f *groupFixtureAPI) {
			f.changes[groupRunsPath] = strings.ReplaceAll(f.responses[groupRunsPath], `"run_attempt":2`, `"run_attempt":3`)
		}},
		{"independent workflow reruns during final queue read", "merge_group_runs_changed", func(f *groupFixtureAPI) {
			f.rerunAfterQueueRead = true
		}},
		{"source ref moves", "workflow_source_ref_changed", func(f *groupFixtureAPI) {
			f.changes[feedbackSourcePath] = strings.ReplaceAll(f.responses[feedbackSourcePath], feedbackNewSource, feedbackOldSource)
		}},
		{"queue entry replaced during measurement", "subject_or_policy_changed", func(f *groupFixtureAPI) {
			final := f.queue
			final.Nodes = append([]mergeQueueEntry(nil), final.Nodes...)
			final.Nodes[1].ID = "MQE_replaced"
			f.finalQueue = &final
		}},
		{"entry evicted during measurement", "subject_or_policy_changed", func(f *groupFixtureAPI) {
			final := f.queue
			total := uint64(1)
			final.Total, final.Nodes = &total, final.Nodes[:1]
			f.finalQueue = &final
		}},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			o := groupOptions()
			f := groupFixture(t, o)
			test.mutate(&f)
			got, code := inspectMergeGroupFeedback(context.Background(), &f, o, groupFixtureTime())
			if code != 2 || got.State != "unknown" || got.Reason != test.reason || got.ElapsedSeconds != nil ||
				(got.Reason == "subject_or_policy_changed" && got.Queue != nil) {
				t.Fatalf("unverified group reported: %+v code=%d, want %s", got, code, test.reason)
			}
		})
	}
}

func TestMergeGroupRevalidatesFailedWorkflows(t *testing.T) {
	for _, tc := range []struct {
		name, state, reason string
		code                int
		change              func(*groupFixtureAPI)
	}{
		{"stable", "ci_failed", "required_workflow_failed", 1, nil},
		{"attempt changes", "unknown", "merge_group_runs_changed", 2, func(f *groupFixtureAPI) {
			f.changes[groupRunsPath] = strings.ReplaceAll(f.responses[groupRunsPath], `"run_attempt":1`, `"run_attempt":2`)
		}},
		{"source ref changes", "unknown", "workflow_source_ref_changed", 2, func(f *groupFixtureAPI) {
			f.changes[feedbackSourcePath] = strings.ReplaceAll(f.responses[feedbackSourcePath], feedbackNewSource, feedbackOldSource)
		}},
		{"policy changes", "unknown", "subject_or_policy_changed", 2, func(f *groupFixtureAPI) {
			for i := 4; i < len(f.pages); i += 2 {
				f.pages[i] = strings.ReplaceAll(f.pages[i], `"ruleset_id":9`, `"ruleset_id":10`)
			}
		}},
		{"group replaced", "unknown", "subject_or_policy_changed", 2, func(f *groupFixtureAPI) {
			final := f.queue
			final.Nodes = append([]mergeQueueEntry(nil), final.Nodes...)
			final.Nodes[1].ID = "MQE_replaced"
			f.finalQueue = &final
		}},
		{"group evicted", "unknown", "subject_or_policy_changed", 2, func(f *groupFixtureAPI) {
			final := f.queue
			total := uint64(1)
			final.Total, final.Nodes = &total, final.Nodes[:1]
			f.finalQueue = &final
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := groupOptions()
			f := groupFixture(t, o)
			const runPath = "repos/example/repo/actions/runs/44"
			before := f.responses[runPath]
			failed := strings.Replace(before, `"conclusion":"success"`, `"conclusion":"failure"`, 1)
			f.responses[runPath] = failed
			f.responses[groupRunsPath] = strings.Replace(f.responses[groupRunsPath], before, failed, 1)
			if tc.change != nil {
				tc.change(&f)
			}
			got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
			wantReads := 2
			if tc.reason == "workflow_source_ref_changed" || tc.reason == "subject_or_policy_changed" {
				wantReads = 1
			}
			if code != tc.code || got.State != tc.state || got.Reason != tc.reason || got.ElapsedSeconds != nil ||
				f.calls[groupRunsPath] != wantReads || (got.Reason == "subject_or_policy_changed" && got.Queue != nil) {
				t.Fatalf("got %+v code=%d; want %s/%s code=%d after %d inventory reads", got, code, tc.state, tc.reason, tc.code, wantReads)
			}
		})
	}
}

func TestMergeGroupFailureCannotHideUnreadableRequiredWorkflowSource(t *testing.T) {
	o := groupOptions()
	f := groupFixture(t, o)
	const runPath = "repos/example/repo/actions/runs/44"
	before := f.responses[runPath]
	failed := strings.Replace(before, `"conclusion":"success"`, `"conclusion":"failure"`, 1)
	f.responses[runPath] = failed
	f.responses[groupRunsPath] = strings.Replace(f.responses[groupRunsPath], before, failed, 1)
	for i := 0; i < len(f.pages); i += 2 {
		f.pages[i] = strings.Replace(f.pages[i], fmt.Sprintf(`"path":%q}]`, feedbackWorkflow),
			fmt.Sprintf(`"path":%q},{"repository_id":116,"ref":"refs/heads/main","path":".github/workflows/other.yaml"}]`, feedbackWorkflow), 1)
	}
	got, code := inspectMergeGroupFeedback(t.Context(), &f, o, groupFixtureTime())
	if code != 2 || got.State != "unknown" || got.Reason != "required_workflows_unverified" ||
		got.ElapsedSeconds != nil || f.calls["repositories/116"] != 1 {
		t.Fatalf("later unreadable source was ignored: %+v code=%d", got, code)
	}
}

func TestMergeGroupAcceptsOnlyAnExplicitlyReviewedSkip(t *testing.T) {
	o := groupOptions()
	base := groupFixture(t, o)
	runPath := "repos/example/repo/actions/runs/44"
	jobsPath := runPath + "/jobs?filter=latest&per_page=100&page=1"
	catalogueOrigin := "repos/devantler-tech/.github/branches/main"
	catalogueOriginCompare := fmt.Sprintf("repos/devantler-tech/.github/compare/%s...%s?per_page=1", feedbackOldSource, feedbackNewSource)
	oldCompare := fmt.Sprintf("repos/example/catalogue/compare/%s...%s?per_page=1", feedbackOldSource, feedbackNewSource)
	blob := "repos/devantler-tech/.github/contents/" + feedbackWorkflow + "?ref=" + feedbackOldSource
	for _, test := range []struct {
		name, file, conclusion string
		want                   string
	}{
		{"earlier reviewed workflow", fmt.Sprintf(`{"type":"file","path":%q,"sha":"cae4d8942d43259ca7da38e70f9ff84596178a38"}`, feedbackWorkflow),
			"skipped", "over_budget"},
		{"reviewed protected workflow", fmt.Sprintf(`{"type":"file","path":%q,"sha":"d7d931710a9f4f75bba0569ab6658e5eab1f0275"}`, feedbackWorkflow),
			"skipped", "over_budget"},
		{"reviewed workflow with shared signature verification", fmt.Sprintf(`{"type":"file","path":%q,"sha":"4449455a760d3a0643ef34b74ed8d3ee8215e279"}`, feedbackWorkflow),
			"skipped", "over_budget"},
		{"unreviewed workflow revision", fmt.Sprintf(`{"type":"file","path":%q,"sha":%q}`, feedbackWorkflow, feedbackOldSource),
			"skipped", "unknown"},
		{"unverified file type", fmt.Sprintf(`{"type":"symlink","path":%q,"sha":"cae4d8942d43259ca7da38e70f9ff84596178a38"}`, feedbackWorkflow),
			"skipped", "unknown"},
		{"skipped run with a successful job", fmt.Sprintf(`{"type":"file","path":%q,"sha":"cae4d8942d43259ca7da38e70f9ff84596178a38"}`, feedbackWorkflow),
			"success", "unknown"},
	} {
		t.Run(test.name, func(t *testing.T) {
			f := groupFixture(t, o)
			f.responses["repositories/115"] = `{"id":115,"full_name":"devantler-tech/.github"}`
			f.responses[catalogueOrigin] = base.responses[feedbackSourcePath]
			f.responses[catalogueOriginCompare] = base.responses[oldCompare]
			f.source.File.Repo = "devantler-tech/.github"
			f.source.File.URL = strings.ReplaceAll(f.source.File.URL, "example/catalogue", f.source.File.Repo)
			f.responses[blob] = test.file
			previous := f.responses[runPath]
			f.responses[runPath] = strings.Replace(previous, `"conclusion":"success"`, `"conclusion":"skipped"`, 1)
			f.responses[groupRunsPath] = strings.Replace(f.responses[groupRunsPath], previous, f.responses[runPath], 1)
			f.responses[jobsPath] = strings.Replace(f.responses[jobsPath], `"conclusion":"success"`,
				fmt.Sprintf(`"conclusion":%q`, test.conclusion), 1)
			got, code := inspectMergeGroupFeedback(context.Background(), &f, o, groupFixtureTime())
			if test.want == "unknown" {
				if code != 2 || got.Reason != "required_workflows_unverified" || got.ElapsedSeconds != nil {
					t.Fatalf("unverified skip admitted: %+v code=%d", got, code)
				}
			} else if code != 1 || got.State != test.want || len(got.Workflows) != 1 ||
				got.Workflows[0].Run.State != "event_skipped" || got.LastRunID != 42 {
				t.Fatalf("reviewed event-specific skip rejected: %+v code=%d", got, code)
			}
		})
	}
}
