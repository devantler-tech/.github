// Package main measures feedback delivered to pull requests.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"reflect"
	"slices"
	"time"
)

type feedbackReceipt struct {
	Schema         int                     `json:"schema"`
	State          string                  `json:"state"`
	Scope          string                  `json:"scope"`
	Reason         string                  `json:"reason"`
	Repository     string                  `json:"repository,omitempty"`
	PullRequest    uint64                  `json:"pull_request,omitempty"`
	Head           string                  `json:"head_sha,omitempty"`
	BaseBranch     string                  `json:"base_branch,omitempty"`
	BaseSHA        string                  `json:"base_sha,omitempty"`
	Fingerprint    string                  `json:"policy_sha256,omitempty"`
	BudgetSeconds  int                     `json:"budget_seconds"`
	ElapsedSeconds *float64                `json:"elapsed_seconds"`
	CreatedAt      string                  `json:"created_at,omitempty"`
	CompletedAt    string                  `json:"completed_at,omitempty"`
	LastRunID      uint64                  `json:"last_run_id,omitempty"`
	Statuses       []statusEvidence        `json:"statuses,omitempty"`
	Workflows      []workflowEvidence      `json:"workflows,omitempty"`
	Managed        []receipt               `json:"managed_analyses,omitempty"`
	RepositoryScan *repositoryScanEvidence `json:"repository_code_scanning,omitempty"`
	Queue          *mergeGroupIdentity     `json:"queue,omitempty"`
}

func collectFeedbackManaged(ctx context.Context, api reader, o statusOptions, services []string,
	runs []candidateWorkflowRun, now time.Time) ([]receipt, bool, bool) {
	var evidence []receipt
	for _, service := range services {
		subject := managedSubject{service: service, pullRequest: o.pullRequest, baseBranch: o.branch, baseSHA: o.baseSHA}
		workflow := subject.workflowPath()
		branch := fmt.Sprintf("refs/pull/%d/head", o.pullRequest)
		var selected candidateWorkflowRun
		for _, candidate := range runs {
			if candidate.Path != workflow || candidate.HeadBranch != branch {
				continue
			}
			if selected.ID != 0 {
				return nil, false, false
			}
			selected = candidate
		}
		if selected.ID == 0 {
			return nil, false, false
		}
		runOptions := options{repository: o.repository, head: o.head, workflow: workflow, event: "dynamic",
			runID: selected.ID, attempt: selected.Attempt, workflowURL: selected.WorkflowURL, managed: &subject}
		measured, _ := inspect(ctx, runOptions, api, now)
		switch measured.State {
		case "within_budget", "over_budget":
			evidence = append(evidence, measured)
		case "ci_failed":
			return nil, true, true
		default:
			return nil, false, false
		}
	}
	return evidence, true, false
}

func statusRunsMatchSubject(statuses []statusEvidence, runs []candidateWorkflowRun, o statusOptions, repoID uint64) bool {
	for _, status := range statuses {
		if !slices.ContainsFunc(runs, func(run candidateWorkflowRun) bool {
			return run.ID == status.RunID && run.Attempt == status.Attempt && run.CheckSuiteID == status.SuiteID &&
				run.Path == status.WorkflowPath && run.WorkflowURL == status.WorkflowURL && run.belongsTo(o, repoID)
		}) {
			return false
		}
	}
	return true
}

type feedbackClock struct {
	start, end time.Time
	lastRunID  uint64
}

func (c *feedbackClock) observe(created, completed string, runID uint64) bool {
	start, startErr := time.Parse(time.RFC3339Nano, created)
	end, endErr := time.Parse(time.RFC3339Nano, completed)
	if startErr != nil || endErr != nil || runID == 0 || end.Before(start) {
		return false
	}
	if c.start.IsZero() || start.Before(c.start) {
		c.start = start
	}
	if end.After(c.end) || (end.Equal(c.end) && runID < c.lastRunID) {
		c.end, c.lastRunID = end, runID
	}
	return true
}

func (r *feedbackReceipt) measure() int {
	var clock feedbackClock
	for _, status := range r.Statuses {
		if !clock.observe(status.CreatedAt, status.JobCompletedAt, status.RunID) {
			return 2
		}
	}
	for _, workflow := range r.Workflows {
		if !clock.observe(workflow.Run.CreatedAt, workflow.Run.CompletedAt, workflow.Run.RunID) {
			return 2
		}
	}
	for _, managed := range r.Managed {
		if !clock.observe(managed.CreatedAt, managed.CompletedAt, managed.RunID) {
			return 2
		}
	}
	if scan := r.RepositoryScan; scan != nil {
		if !clock.observe(scan.Run.CreatedAt, scan.Run.CompletedAt, scan.Run.RunID) ||
			!clock.observe(scan.Run.CreatedAt, scan.CheckCompleted, scan.Run.RunID) {
			return 2
		}
	}
	if clock.start.IsZero() || clock.end.IsZero() {
		return 2
	}
	elapsed := clock.end.Sub(clock.start)
	seconds := elapsed.Seconds()
	r.CreatedAt = clock.start.UTC().Format(time.RFC3339Nano)
	r.CompletedAt = clock.end.UTC().Format(time.RFC3339Nano)
	r.LastRunID, r.ElapsedSeconds = clock.lastRunID, &seconds
	r.State, r.Reason = "within_budget", "complete_pr_feedback_below_900_seconds"
	if elapsed >= 15*time.Minute {
		r.State, r.Reason = "over_budget", "optimize_required_pr_critical_path"
		return 1
	}
	return 0
}

func initialFeedbackReceipt() feedbackReceipt {
	return feedbackReceipt{
		Schema: 1, State: "unknown", Scope: "pull_request_ci_feedback",
		Reason: "invalid_arguments", BudgetSeconds: 900,
	}
}

func inspectPRFeedback(ctx context.Context, api reader, o statusOptions, now time.Time) (feedbackReceipt, int) {
	result := initialFeedbackReceipt()
	unknown := func(reason string) (feedbackReceipt, int) { result.Reason = reason; return result, 2 }
	if !o.policyOptions.valid() || !shaPattern.MatchString(o.head) || o.pullRequest == 0 {
		return result, 2
	}
	result.Repository, result.PullRequest, result.Head = o.repository, o.pullRequest, o.head
	result.BaseBranch, result.BaseSHA = o.branch, o.baseSHA
	policy, code := inspectPolicy(ctx, o.policyOptions, api)
	if code != 0 {
		return unknown("branch_policy_unverified")
	}
	repoID := policy.Policy.RepositoryID
	pr, valid := readStatusPullRequest(ctx, api, o, repoID)
	if !valid {
		return unknown("pull_request_identity_unverified")
	}
	required, err := feedbackPolicy(policy.Policy)
	if err != nil {
		return unknown("unsupported_or_empty_ci_policy")
	}
	pullRuns, err := readFeedbackRuns(ctx, api, o, repoID, "pull_request")
	if err != nil {
		return unknown("pull_request_runs_unverified")
	}
	var dynamicRuns []candidateWorkflowRun
	if len(required.Managed) != 0 {
		dynamicRuns, err = readFeedbackRuns(ctx, api, o, repoID, "dynamic")
		if err != nil {
			return unknown("managed_runs_unverified")
		}
	}
	statuses, valid := observeStatuses(ctx, api, o, repoID, required.StatusApps, now)
	if !valid || !statusRunsMatchSubject(statuses, pullRuns, o, repoID) {
		return unknown("required_statuses_unverified")
	}
	workflows, valid := collectRequiredWorkflows(ctx, api, o, repoID, required.Workflows, pullRuns, now)
	if !valid {
		return unknown("required_workflows_unverified")
	}
	var managed []receipt
	var managedFailed bool
	services := required.Managed
	var repositoryScan *repositoryScanEvidence
	var repositoryScanFailed bool
	if !workflows.Failed && usesRepositoryCodeQL(o, repoID, services, dynamicRuns) {
		services = slices.DeleteFunc(slices.Clone(services), func(service string) bool { return service == "code-scanning" })
		var scan repositoryScanEvidence
		scan, valid, repositoryScanFailed = collectRepositoryCodeQL(ctx, api, o, repoID, pullRuns, now)
		if !valid {
			return unknown("repository_code_scanning_unverified")
		}
		repositoryScan = &scan
	}
	if !workflows.Failed && !repositoryScanFailed {
		managed, valid, managedFailed = collectFeedbackManaged(ctx, api, o, services, dynamicRuns, now)
		if !valid {
			return unknown("managed_outcomes_unverified")
		}
	}

	pullAfter, err := readFeedbackRuns(ctx, api, o, repoID, "pull_request")
	if err != nil || !reflect.DeepEqual(pullRuns, pullAfter) {
		return unknown("pull_request_runs_changed")
	}
	if len(required.Managed) != 0 {
		dynamicAfter, err := readFeedbackRuns(ctx, api, o, repoID, "dynamic")
		if err != nil || !reflect.DeepEqual(dynamicRuns, dynamicAfter) {
			return unknown("managed_runs_changed")
		}
	}
	statusAfter, valid := observeStatuses(ctx, api, o, repoID, required.StatusApps, now)
	if !valid || !slices.Equal(statuses, statusAfter) {
		return unknown("required_statuses_changed")
	}
	for key, initial := range workflows.Origins {
		final, valid := readWorkflowOrigin(ctx, api, key)
		if !valid || initial != final {
			return unknown("workflow_source_ref_changed")
		}
	}
	if repositoryScan != nil {
		final, valid, failed := collectRepositoryCodeQL(ctx, api, o, repoID, pullAfter, now)
		if !valid || failed != repositoryScanFailed {
			return unknown("repository_code_scanning_changed")
		}
		// GitHub can regenerate its merge commit. Each read already verified
		// identical ordered parents and trees against the immutable scanned commit.
		repositoryScan.IntegrationSHA = final.IntegrationSHA
		if !reflect.DeepEqual(*repositoryScan, final) {
			return unknown("repository_code_scanning_changed")
		}
	}
	finalPolicy, code := inspectPolicy(ctx, o.policyOptions, api)
	prAfter, valid := readStatusPullRequest(ctx, api, o, repoID)
	if code != 0 || finalPolicy.Fingerprint != policy.Fingerprint || !valid || prAfter != pr {
		return unknown("subject_or_policy_changed")
	}
	switch {
	case workflows.Failed:
		result.State, result.Reason = "ci_failed", "required_workflow_failed"
		return result, 1
	case managedFailed:
		result.State, result.Reason = "ci_failed", "required_managed_analysis_failed"
		return result, 1
	case repositoryScanFailed:
		result.State, result.Reason = "ci_failed", "required_repository_code_scanning_failed"
		return result, 1
	}

	measured := result
	measured.Fingerprint, measured.Statuses = policy.Fingerprint, statuses
	measured.Workflows, measured.Managed = workflows.Evidence, managed
	measured.RepositoryScan = repositoryScan
	code = measured.measure()
	if code == 2 {
		return unknown("ci_clock_unverified")
	}
	return measured, code
}

func executePRFeedback(args []string, out io.Writer, api reader, now time.Time) int {
	flags := flag.NewFlagSet("check-ci-run-budget pull-request", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	var o statusOptions
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.head, "head-sha", "", "")
	flags.StringVar(&o.branch, "base-branch", "", "")
	flags.StringVar(&o.baseSHA, "base-sha", "", "")
	flags.Uint64Var(&o.pullRequest, "pull-request", 0, "")
	flags.BoolVar(&o.repositoryCodeQL, "repository-codeql", false, "")
	result := initialFeedbackReceipt()
	code := 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspectPRFeedback(ctx, api, o, now)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}
