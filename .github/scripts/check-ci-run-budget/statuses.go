// Package main interprets GitHub check and status outcomes for budget checks.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"maps"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"
)

type statusOptions struct {
	policyOptions
	head             string
	pullRequest      uint64
	groupBranch      string
	repositoryCodeQL bool
}

func (o statusOptions) event() string {
	if o.groupBranch != "" {
		return "merge_group"
	}
	return "pull_request"
}

type statusReceipt struct {
	Schema      int              `json:"schema"`
	State       string           `json:"state"`
	Scope       string           `json:"scope"`
	Reason      string           `json:"reason"`
	Repository  string           `json:"repository,omitempty"`
	PullRequest uint64           `json:"pull_request,omitempty"`
	Head        string           `json:"head_sha,omitempty"`
	BaseBranch  string           `json:"base_branch,omitempty"`
	BaseSHA     string           `json:"base_sha,omitempty"`
	Fingerprint string           `json:"policy_sha256,omitempty"`
	Statuses    []statusEvidence `json:"statuses,omitempty"`
}

type statusEvidence struct {
	Context        string `json:"context"`
	IntegrationID  uint64 `json:"integration_id"`
	CheckID        uint64 `json:"check_id"`
	SuiteID        uint64 `json:"suite_id"`
	RunID          uint64 `json:"run_id"`
	Attempt        uint64 `json:"attempt"`
	WorkflowURL    string `json:"workflow_url"`
	WorkflowPath   string `json:"workflow_path"`
	WorkflowType   string `json:"workflow_type"`
	CreatedAt      string `json:"created_at"`
	JobQueuedAt    string `json:"job_created_at"`
	JobStartedAt   string `json:"job_started_at"`
	JobCompletedAt string `json:"job_completed_at"`
}

type nativeStatusCheck struct {
	ID         uint64 `json:"id"`
	Name       string `json:"name"`
	Head       string `json:"head_sha"`
	Status     string `json:"status"`
	Conclusion string `json:"conclusion"`
	Details    string `json:"details_url"`
	Start      string `json:"started_at"`
	End        string `json:"completed_at"`
	CheckSuite struct {
		ID uint64 `json:"id"`
	} `json:"check_suite"`
	App struct {
		ID   uint64 `json:"id"`
		Slug string `json:"slug"`
	} `json:"app"`
}

type nativeStatusJob struct {
	job
	Name        string `json:"name"`
	CheckRunURL string `json:"check_run_url"`
	CreatedAt   string `json:"created_at"`
}

func requiredStatuses(policy *branchPolicy) (map[string]uint64, error) {
	want := make(map[string]uint64)
	remember := func(name string, id uint64) error {
		if prior := want[name]; prior != 0 && id != 0 && prior != id {
			return errors.New("conflicting required status integrations")
		}
		want[name] = max(want[name], id)
		return nil
	}
	for _, rule := range policy.Rules {
		if rule.Type != "required_status_checks" {
			continue
		}
		var params branchRuleParameters
		if err := json.Unmarshal(rule.Parameters, &params); err != nil {
			return nil, err
		}
		for _, required := range params.Statuses {
			var id uint64
			if required.IntegrationID != nil {
				id = *required.IntegrationID
			}
			if err := remember(required.Context, id); err != nil {
				return nil, err
			}
		}
	}
	var classic struct {
		Required bool `json:"requiresStatusChecks"`
		Checks   []struct {
			Context string `json:"context"`
			App     struct {
				ID uint64 `json:"databaseId"`
			} `json:"app"`
		} `json:"requiredStatusChecks"`
	}
	if err := json.Unmarshal(policy.Classic, &classic); err != nil {
		return nil, err
	}
	if classic.Required {
		for _, check := range classic.Checks {
			if err := remember(check.Context, check.App.ID); err != nil {
				return nil, err
			}
		}
	}
	return want, nil
}

func readStatusPullRequest(ctx context.Context, api reader, o statusOptions, repoID uint64) (managedPullRequest, bool) {
	var pr managedPullRequest
	prPath := fmt.Sprintf("repos/%s/pulls/%d", o.repository, o.pullRequest)
	err := readJSON(ctx, api, prPath, &pr)
	return pr, err == nil && pr.Number == o.pullRequest && pr.State == "open" && pr.Head.SHA == o.head &&
		pr.Base.Repo.ID == repoID && pr.Base.Repo.Name == o.repository && pr.Base.Branch == o.branch && pr.Base.SHA == o.baseSHA
}

// rejectLegacyStatuses checks the complete legacy status view. A same-name status
// can also be required by GitHub, so the Actions check alone cannot prove it.
func rejectLegacyStatuses(ctx context.Context, api reader, prefix string, head string, want map[string]uint64) bool {
	const size, maxStatuses = 50, 5000
	var total uint64
	seen := map[uint64]bool{}
	for page := 1; page <= maxStatuses/size; page++ {
		var data struct {
			SHA      string  `json:"sha"`
			Total    *uint64 `json:"total_count"`
			Statuses []struct {
				ID      uint64 `json:"id"`
				Context string `json:"context"`
			} `json:"statuses"`
		}
		path := fmt.Sprintf("%s/status?per_page=%d&page=%d", prefix, size, page)
		if err := readJSON(ctx, api, path, &data); err != nil ||
			data.SHA != head || data.Total == nil || *data.Total > maxStatuses || data.Statuses == nil {
			return false
		}
		if page == 1 {
			total = *data.Total
		}
		if *data.Total != total || uint64(len(data.Statuses)) != min(size, total-uint64(len(seen))) {
			return false
		}
		for _, item := range data.Statuses {
			if item.ID == 0 || seen[item.ID] || !validPolicyText(item.Context) {
				return false
			}
			if _, required := want[item.Context]; required {
				return false
			}
			seen[item.ID] = true
		}
		if uint64(len(seen)) == total {
			return true
		}
	}
	return false
}

func statusRunID(repository string, check nativeStatusCheck) (uint64, bool) {
	route, ok := strings.CutPrefix(check.Details, "https://github.com/"+repository+"/actions/runs/")
	number, suffix, found := strings.Cut(route, "/")
	id, err := strconv.ParseUint(number, 10, 64)
	return id, ok && found && err == nil && id > 0 && strconv.FormatUint(id, 10) == number &&
		suffix == "job/"+strconv.FormatUint(check.ID, 10)
}

func verifyStatusJob(ctx context.Context, api reader, o statusOptions, repoID uint64, check nativeStatusCheck, now time.Time) (statusEvidence, bool) {
	result := statusEvidence{}
	runID, valid := statusRunID(o.repository, check)
	if !valid {
		return result, false
	}
	prefix := "repos/" + o.repository
	var nativeJob nativeStatusJob
	jobPath := fmt.Sprintf("%s/actions/jobs/%d", prefix, check.ID)
	if err := readJSON(ctx, api, jobPath, &nativeJob); err != nil ||
		nativeJob.ID != check.ID || nativeJob.RunID != runID || nativeJob.Attempt == 0 ||
		nativeJob.Head != o.head || nativeJob.Name != check.Name || nativeJob.Status != "completed" ||
		nativeJob.Conclusion != "success" ||
		nativeJob.CheckRunURL != fmt.Sprintf("https://api.github.com/%s/check-runs/%d", prefix, check.ID) ||
		nativeJob.StartedAt == nil || *nativeJob.StartedAt != check.Start ||
		nativeJob.CompletedAt == nil || *nativeJob.CompletedAt != check.End {
		return result, false
	}
	var run workflowRun
	runPath := fmt.Sprintf("%s/actions/runs/%d", prefix, runID)
	if err := readJSON(ctx, api, runPath, &run); err != nil || run.ID != runID ||
		run.Repository.ID != repoID || run.Repository.Name != o.repository || run.Head != o.head ||
		run.Event != o.event() || run.Attempt != nativeJob.Attempt || run.CheckSuiteID != check.CheckSuite.ID ||
		!workflowPattern.MatchString(run.Path) || run.WorkflowID == 0 {
		return result, false
	}
	// This rule requires a named job. Other jobs in its workflow may still
	// be running. Workflow rules are verified as complete runs separately.
	switch run.Status {
	case "completed":
		if run.Conclusion != "success" {
			return result, false
		}
	case "requested", "queued", "pending", "waiting", "in_progress":
		if run.Conclusion != "" {
			return result, false
		}
	default:
		return result, false
	}
	// The native workflow URL may use a repository-owned or ruleset workflow ID.
	workflow := options{repository: o.repository, workflowURL: run.WorkflowURL}
	if id, valid := workflow.expectedWorkflowID(); !valid || id != run.WorkflowID {
		return result, false
	}
	created, errCreated := time.Parse(time.RFC3339Nano, run.CreatedAt)
	queued, errQueued := time.Parse(time.RFC3339Nano, nativeJob.CreatedAt)
	start, errStart := time.Parse(time.RFC3339Nano, check.Start)
	end, errEnd := time.Parse(time.RFC3339Nano, check.End)
	if errCreated != nil || errQueued != nil || errStart != nil || errEnd != nil ||
		created.Year() < 2008 || queued.Before(created) || start.Before(queued) || end.Before(start) ||
		end.After(now.Add(5*time.Second)) {
		return result, false
	}
	workflowType := "repository"
	if strings.Contains(run.WorkflowURL, "/actions/required_workflows/") {
		workflowType = "ruleset"
	}
	return statusEvidence{
		Context: check.Name, IntegrationID: check.App.ID, CheckID: check.ID, SuiteID: check.CheckSuite.ID,
		RunID: runID, Attempt: run.Attempt, WorkflowURL: run.WorkflowURL, WorkflowPath: run.Path, WorkflowType: workflowType,
		CreatedAt: run.CreatedAt, JobQueuedAt: nativeJob.CreatedAt, JobStartedAt: check.Start, JobCompletedAt: check.End,
	}, true
}

func observeStatuses(ctx context.Context, api reader, o statusOptions, repoID uint64, want map[string]uint64, now time.Time) ([]statusEvidence, bool) {
	prefix := fmt.Sprintf("repos/%s/commits/%s", o.repository, o.head)
	if !rejectLegacyStatuses(ctx, api, prefix, o.head, want) {
		return nil, false
	}
	var evidence []statusEvidence
	for _, name := range slices.Sorted(maps.Keys(want)) {
		var data struct {
			Total  *uint64             `json:"total_count"`
			Checks []nativeStatusCheck `json:"check_runs"`
		}
		path := prefix + "/check-runs?check_name=" + url.QueryEscape(name) + "&filter=all&per_page=50"
		if err := readJSON(ctx, api, path, &data); err != nil || data.Total == nil ||
			*data.Total != 1 || len(data.Checks) != 1 {
			return nil, false
		}
		check := data.Checks[0]
		if check.ID == 0 || check.CheckSuite.ID == 0 || check.Name != name || check.Head != o.head ||
			check.App.ID != 15368 || check.App.Slug != "github-actions" || (want[name] != 0 && check.App.ID != want[name]) ||
			check.Status != "completed" || check.Conclusion != "success" {
			return nil, false
		}
		record, valid := verifyStatusJob(ctx, api, o, repoID, check, now)
		if !valid {
			return nil, false
		}
		evidence = append(evidence, record)
	}
	return evidence, true
}

func inspectStatuses(ctx context.Context, api reader, o statusOptions, now time.Time) (statusReceipt, int) {
	result := statusReceipt{Schema: 1, State: "unknown", Scope: "pull_request_required_statuses", Reason: "invalid_arguments"}
	unknown := func(reason string) (statusReceipt, int) { result.Reason = reason; return result, 2 }
	if !o.policyOptions.valid() || !shaPattern.MatchString(o.head) || o.pullRequest == 0 {
		return result, 2
	}
	result.Repository, result.PullRequest, result.Head = o.repository, o.pullRequest, o.head
	result.BaseBranch, result.BaseSHA = o.branch, o.baseSHA
	policy, code := inspectPolicy(ctx, o.policyOptions, api)
	if code != 0 {
		return unknown("branch_policy_unverified")
	}
	pr, valid := readStatusPullRequest(ctx, api, o, policy.Policy.RepositoryID)
	if !valid {
		return unknown("pull_request_identity_unverified")
	}
	want, err := requiredStatuses(policy.Policy)
	if err != nil || len(want) == 0 {
		return unknown("required_status_policy_incomplete")
	}
	first, valid := observeStatuses(ctx, api, o, policy.Policy.RepositoryID, want, now)
	if !valid {
		return unknown("required_statuses_unverified")
	}
	final, valid := observeStatuses(ctx, api, o, policy.Policy.RepositoryID, want, now)
	if !valid || !slices.Equal(first, final) {
		return unknown("required_statuses_changed")
	}
	policyAfter, code := inspectPolicy(ctx, o.policyOptions, api)
	prAfter, valid := readStatusPullRequest(ctx, api, o, policy.Policy.RepositoryID)
	if code != 0 || policyAfter.Fingerprint != policy.Fingerprint || !valid || prAfter != pr {
		return unknown("subject_or_policy_changed")
	}
	result.State, result.Reason = "observed", "stable_required_statuses"
	result.Fingerprint, result.Statuses = policy.Fingerprint, first
	return result, 0
}

func executeStatuses(args []string, out io.Writer, api reader, now time.Time) int {
	flags := flag.NewFlagSet("check-ci-run-budget statuses", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	var o statusOptions
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.head, "head-sha", "", "")
	flags.StringVar(&o.branch, "base-branch", "", "")
	flags.StringVar(&o.baseSHA, "base-sha", "", "")
	flags.Uint64Var(&o.pullRequest, "pull-request", 0, "")
	result := statusReceipt{Schema: 1, State: "unknown", Scope: "pull_request_required_statuses", Reason: "invalid_arguments"}
	code := 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspectStatuses(ctx, api, o, now)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}
