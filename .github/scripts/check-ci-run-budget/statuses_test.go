package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

const statusPrefix = "repos/example/repo/commits/" + head
const statusLegacyPath = statusPrefix + "/status?per_page=50&page=1"
const checkPath = statusPrefix + "/check-runs?check_name=CI+-+Required+Checks&filter=all&per_page=50"
const classicCheckPath = statusPrefix + "/check-runs?check_name=Required+legacy&filter=all&per_page=50"
const statusPRPath = "repos/example/repo/pulls/71"
const statusRunPath = "repos/example/repo/actions/runs/42"
const statusJobPath = "repos/example/repo/actions/jobs/101"

type statusFixtureAPI struct {
	policyFixtureAPI
	responses map[string]string
	changes   map[string]string
	calls     map[string]int
	failPath  string
}

func (f *statusFixtureAPI) read(ctx context.Context, path string) ([]byte, error) {
	if strings.Contains(path, "/rules/branches/") {
		return f.policyFixtureAPI.read(ctx, path)
	}
	f.calls[path]++
	response, found := f.responses[path]
	if next, changed := f.changes[path]; changed && f.calls[path] > 1 {
		response = next
	}
	if !found || path == f.failPath {
		return []byte(response), errors.New("fixture endpoint failed")
	}
	return []byte(response), nil
}

func statusFixture(o statusOptions) statusFixtureAPI {
	policy := policyFixture(o.policyOptions)
	policy.first.Ref.Classic = json.RawMessage(strings.ReplaceAll(policyFixtureClassic, `"databaseId":123`, `"databaseId":15368`))
	policy.final = policy.first
	policy.pages = append(policy.pages, policy.pages...)
	f := statusFixtureAPI{
		policyFixtureAPI: policy, responses: map[string]string{}, changes: map[string]string{}, calls: map[string]int{},
	}
	f.responses[statusPRPath] = fmt.Sprintf(`{"number":71,"state":"open","head":{"sha":%q},"base":{"sha":%q,"ref":"release/stable","repo":{"id":1234,"full_name":"example/repo"}}}`, o.head, o.baseSHA)
	f.responses[statusLegacyPath] = fmt.Sprintf(`{"sha":%q,"total_count":0,"statuses":[]}`, o.head)
	addStatusFixture(&f, checkPath, "CI - Required Checks", "workflows", 101, 42, 17)
	addStatusFixture(&f, classicCheckPath, "Required legacy", "required_workflows", 102, 43, 18)
	return f
}

func addStatusFixture(f *statusFixtureAPI, path, contextName, kind string, id, runID, suite uint64) {
	app := `{"id":15368,"slug":"github-actions"}`
	times := `"started_at":"2026-10-19T00:16:00Z","completed_at":"2026-10-19T00:16:14Z"`
	f.responses[path] = fmt.Sprintf(`{"total_count":1,"check_runs":[{"id":%d,"head_sha":%q,"name":%q,"status":"completed","conclusion":"success","check_suite":{"id":%d},"app":%s,"details_url":"https://github.com/example/repo/actions/runs/%d/job/%d",%s}]}`, id, head, contextName, suite, app, runID, id, times)
	f.responses[fmt.Sprintf("repos/example/repo/actions/jobs/%d", id)] = fmt.Sprintf(`{"id":%d,"name":%q,"head_sha":%q,"run_id":%d,"run_attempt":2,"status":"completed","conclusion":"success","check_run_url":"https://api.github.com/repos/example/repo/check-runs/%d","created_at":"2026-10-19T00:15:25Z",%s}`, id, contextName, head, runID, id, times)
	f.responses[fmt.Sprintf("repos/example/repo/actions/runs/%d", runID)] = fmt.Sprintf(`{"id":%d,"head_sha":%q,"check_suite_id":%d,"event":"pull_request","status":"completed","conclusion":"success","run_attempt":2,"path":".github/workflows/ci.yaml","workflow_id":123,"workflow_url":"https://api.github.com/repos/example/repo/actions/%s/123","repository":{"id":1234,"full_name":"example/repo"},"created_at":"2026-10-19T00:00:00Z","updated_at":"2026-10-19T06:00:00Z"}`, runID, head, suite, kind)
}

func statusFixtureOptions() statusOptions {
	return statusOptions{policyOptions: policyOptions{repository: "example/repo", branch: "release/stable", baseSHA: managedBase}, head: head, pullRequest: 71}
}

func TestStatusesMatchClassicAndRulesetRequirements(t *testing.T) {
	o := statusFixtureOptions()
	api := statusFixture(o)
	args := []string{"statuses", "--repository", o.repository, "--base-sha", o.baseSHA, "--base-branch", o.branch,
		"--head-sha", o.head, "--pull-request", "71"}
	var out bytes.Buffer
	if code := execute(args, &out, &api, time.Now()); code != 0 {
		t.Fatalf("exit %d: %s", code, &out)
	}
	var got statusReceipt
	if err := json.Unmarshal(out.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.State != "observed" || got.Scope != "pull_request_required_statuses" || len(got.Fingerprint) != 64 ||
		len(got.Statuses) != 2 || got.Statuses[0].Context != "CI - Required Checks" ||
		got.Statuses[0].WorkflowType != "repository" || got.Statuses[1].Context != "Required legacy" ||
		got.Statuses[1].WorkflowType != "ruleset" || got.Statuses[1].CheckID != 102 ||
		got.Statuses[0].Attempt != 2 || got.Statuses[0].CreatedAt != "2026-10-19T00:00:00Z" ||
		got.Statuses[0].JobCompletedAt != "2026-10-19T00:16:14Z" || api.calls[statusPRPath] != 2 ||
		api.calls[statusRunPath] != 2 || api.refReads != 4 {
		t.Fatalf("wrong status receipt: %+v", got)
	}
}

func TestStatusesRejectUncertainOrChangedEvidence(t *testing.T) {
	const lacksStatus = "required_statuses_unverified"
	const changedStatus = "required_statuses_changed"
	for _, tc := range []struct {
		name, path, old, replacement, reason string
		late, fail                           bool
	}{
		{name: "wrong PR head", path: statusPRPath, old: head, replacement: managedBase, reason: "pull_request_identity_unverified"},
		{name: "closed PR", path: statusPRPath, old: `"open"`, replacement: `"closed"`, reason: "pull_request_identity_unverified"},
		{name: "new PR head after checks", path: statusPRPath, old: head, replacement: managedBase, reason: "subject_or_policy_changed", late: true},
		{name: "missing context", path: classicCheckPath, old: `"total_count":1`, replacement: `"total_count":0`, reason: lacksStatus},
		{name: "ambiguous checks", path: checkPath, old: `"total_count":1`, replacement: `"total_count":2`, reason: lacksStatus},
		{name: "wrong producer", path: checkPath, old: `"id":15368`, replacement: `"id":1`, reason: lacksStatus},
		{name: "wrong check head", path: checkPath, old: head, replacement: managedBase, reason: lacksStatus},
		{name: "failed result", path: checkPath, old: `"success"`, replacement: `"failure"`, reason: lacksStatus},
		{name: "skipped result", path: checkPath, old: `"success"`, replacement: `"skipped"`, reason: lacksStatus},
		{name: "fake run link", path: checkPath, old: "github.com/example/repo/actions", replacement: "github.com/example/other/actions", reason: lacksStatus},
		{name: "wrong suite", path: statusRunPath, old: `"check_suite_id":17`, replacement: `"check_suite_id":18`, reason: lacksStatus},
		{name: "active parent reports terminal outcome", path: statusRunPath, old: `"status":"completed"`, replacement: `"status":"in_progress"`, reason: lacksStatus},
		{name: "failed parent run", path: statusRunPath, old: `"conclusion":"success"`, replacement: `"conclusion":"failure"`, reason: lacksStatus},
		{name: "job points to another check", path: statusJobPath, old: "/check-runs/101", replacement: "/check-runs/104", reason: lacksStatus},
		{name: "job times conflict", path: statusJobPath, old: "00:16:14Z", replacement: "00:16:21Z", reason: lacksStatus},
		{name: "reversed queue time", path: statusJobPath, old: "00:15:25Z", replacement: "00:16:12Z", reason: lacksStatus},
		{name: "attempt superseded", path: statusRunPath, old: `"run_attempt":2`, replacement: `"run_attempt":3`, reason: changedStatus, late: true},
		{name: "pending newer check appears", path: checkPath, old: `"total_count":1`, replacement: `"total_count":2`, reason: changedStatus, late: true},
		{name: "partial output before command failure", path: checkPath, reason: lacksStatus, fail: true},
		{name: "legacy context is also required", path: statusLegacyPath, old: `"total_count":0,"statuses":[]`, replacement: `"total_count":1,"statuses":[{"id":9,"context":"CI - Required Checks"}]`, reason: lacksStatus},
		{name: "partial legacy response", path: statusLegacyPath, old: `"total_count":0,"statuses":[]`, replacement: `"total_count":1,"statuses":[]`, reason: lacksStatus},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := statusFixtureOptions()
			api := statusFixture(o)
			switch {
			case tc.fail:
				api.failPath = tc.path
			case tc.late:
				api.changes[tc.path] = strings.ReplaceAll(api.responses[tc.path], tc.old, tc.replacement)
			default:
				api.responses[tc.path] = strings.ReplaceAll(api.responses[tc.path], tc.old, tc.replacement)
			}
			got, code := inspectStatuses(context.Background(), &api, o, time.Now())
			if code != 2 || got.Reason != tc.reason || len(got.Statuses) != 0 || got.Fingerprint != "" {
				t.Fatalf("accepted uncertain evidence: %+v exit=%d, want %s", got, code, tc.reason)
			}
		})
	}
}
