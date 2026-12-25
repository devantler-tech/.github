// Package main measures CI feedback for merge groups.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"io"
	"reflect"
	"slices"
	"time"
)

func initialMergeGroupReceipt() feedbackReceipt {
	return feedbackReceipt{
		Schema: 1, State: "unknown", Scope: "merge_group_ci_feedback",
		Reason: "invalid_arguments", BudgetSeconds: 900,
	}
}

func inspectMergeGroupFeedback(ctx context.Context, api reader, o mergeGroupOptions, now time.Time) (feedbackReceipt, int) {
	result := initialMergeGroupReceipt()
	unknown := func(reason string) (feedbackReceipt, int) { result.Reason = reason; return result, 2 }
	if !o.policyOptions.valid() || !shaPattern.MatchString(o.head) || !shaPattern.MatchString(o.prHead) ||
		o.pullRequest == 0 || o.head == o.baseSHA || o.head == o.prHead {
		return result, 2
	}
	result.Repository, result.PullRequest, result.Head = o.repository, o.pullRequest, o.head
	result.BaseBranch, result.BaseSHA = o.branch, o.baseSHA

	policy, code := inspectPolicy(ctx, o.policyOptions, api)
	if code != 0 {
		return unknown("branch_policy_unverified")
	}
	if !slices.ContainsFunc(policy.Policy.Rules, func(rule branchRule) bool { return rule.Type == "merge_queue" }) {
		return unknown("merge_queue_policy_absent")
	}
	required, err := feedbackPolicy(policy.Policy)
	if err != nil {
		return unknown("unsupported_or_empty_ci_policy")
	}
	repoID := policy.Policy.RepositoryID
	group, valid := readMergeGroup(ctx, api, o, repoID, now)
	if !valid {
		return unknown("merge_group_identity_unverified")
	}
	result.Queue, result.Fingerprint = &group, policy.Fingerprint
	o.groupBranch = group.GroupBranch

	runs, err := readFeedbackRuns(ctx, api, o.statusOptions, repoID, "merge_group")
	if err != nil {
		return unknown("merge_group_runs_unverified")
	}
	currentRuns, valid := currentMergeGroupRuns(runs, o.statusOptions, repoID, group.EnqueuedAt)
	if !valid {
		return unknown("merge_group_runs_unverified")
	}
	statuses, valid := observeStatuses(ctx, api, o.statusOptions, repoID, required.StatusApps, now)
	if !valid || !statusRunsMatchSubject(statuses, currentRuns, o.statusOptions, repoID) {
		return unknown("required_statuses_unverified")
	}
	workflows, valid := collectRequiredWorkflows(ctx, api, o.statusOptions, repoID, required.Workflows, currentRuns, now)
	if !valid {
		return unknown("required_workflows_unverified")
	}
	if !workflows.Failed && len(statuses) == 0 && !slices.ContainsFunc(workflows.Evidence, func(workflow workflowEvidence) bool {
		return workflow.Run.State != "event_skipped"
	}) {
		return unknown("no_executed_required_checks")
	}
	if !verifyGroupStatusSources(ctx, api, o.statusOptions, statuses, currentRuns, workflows.Evidence) {
		return unknown("required_status_sources_unverified")
	}
	// GitHub documents that its code scanning rules do not apply to merge groups.
	// Its Code Quality rule blocks while a result is missing, yet groups merge before
	// any analysis of their commit has started, so that rule is not evaluated on them
	// either (docs/ci-feedback-budget.md). Do not infer it for other managed analyses.
	for _, service := range required.Managed {
		if service != "code-scanning" && service != "code-quality" {
			return unknown("merge_group_managed_outcomes_unverified")
		}
	}

	finalStatuses, valid := observeStatuses(ctx, api, o.statusOptions, repoID, required.StatusApps, now)
	if !valid || !slices.Equal(statuses, finalStatuses) ||
		!verifyGroupStatusSources(ctx, api, o.statusOptions, finalStatuses, currentRuns, workflows.Evidence) {
		return unknown("required_statuses_changed")
	}
	for key, initial := range workflows.Origins {
		final, valid := readWorkflowOrigin(ctx, api, key)
		if !valid || initial != final {
			return unknown("workflow_source_ref_changed")
		}
	}
	finalPolicy, code := inspectPolicy(ctx, o.policyOptions, api)
	finalGroup, valid := readMergeGroup(ctx, api, o, repoID, now)
	if code != 0 || finalPolicy.Fingerprint != policy.Fingerprint || !valid || finalGroup != group {
		result.Queue = nil
		return unknown("subject_or_policy_changed")
	}
	finalRuns, err := readFeedbackRuns(ctx, api, o.statusOptions, repoID, "merge_group")
	finalCurrentRuns, valid := currentMergeGroupRuns(finalRuns, o.statusOptions, repoID, group.EnqueuedAt)
	if err != nil || !valid || !reflect.DeepEqual(currentRuns, finalCurrentRuns) {
		return unknown("merge_group_runs_changed")
	}
	if workflows.Failed {
		result.State, result.Reason = "ci_failed", "required_workflow_failed"
		return result, 1
	}

	measured := result
	measured.Statuses, measured.Workflows = statuses, workflows.Evidence
	code = measured.measure()
	switch code {
	case 0:
		measured.Reason = "complete_merge_group_feedback_below_900_seconds"
	case 1:
		measured.Reason = "optimize_required_merge_group_critical_path"
	default:
		return unknown("ci_clock_unverified")
	}
	return measured, code
}

func currentMergeGroupRuns(runs []candidateWorkflowRun, o statusOptions, repoID uint64, enqueuedAt string) ([]candidateWorkflowRun, bool) {
	enqueued, err := time.Parse(time.RFC3339Nano, enqueuedAt)
	if err != nil {
		return nil, false
	}
	current := make([]candidateWorkflowRun, 0, len(runs))
	for _, run := range runs {
		created, err := time.Parse(time.RFC3339Nano, run.CreatedAt)
		if err != nil || !run.belongsTo(o, repoID) {
			return nil, false
		}
		// Re-enqueuing the same integration can leave previous run records.
		if !created.Before(enqueued) {
			current = append(current, run)
		}
	}
	return current, len(current) > 0
}

func verifyGroupStatusSources(ctx context.Context, api reader, o statusOptions, statuses []statusEvidence,
	runs []candidateWorkflowRun, workflows []workflowEvidence) bool {
	for _, status := range statuses {
		if status.WorkflowType == "ruleset" {
			if !slices.ContainsFunc(workflows, func(workflow workflowEvidence) bool {
				return workflow.Run.RunID == status.RunID && workflow.Run.Attempt == status.Attempt
			}) {
				return false
			}
			continue
		}
		if !slices.ContainsFunc(runs, func(run candidateWorkflowRun) bool {
			if run.ID != status.RunID {
				return false
			}
			options := options{repository: o.repository, head: o.head, workflow: run.Path,
				workflowSourceURL: "https://github.com/" + o.repository + "/blob/" + o.head + "/" + run.Path}
			return verifyWorkflowSource(ctx, api, options, run.workflowRun, o.repository)
		}) {
			return false
		}
	}
	return true
}

func executeMergeGroupFeedback(args []string, out io.Writer, api reader, now time.Time) int {
	flags := flag.NewFlagSet("check-ci-run-budget merge-group", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	var o mergeGroupOptions
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.head, "head-sha", "", "")
	flags.StringVar(&o.prHead, "pr-head-sha", "", "")
	flags.StringVar(&o.branch, "base-branch", "", "")
	flags.StringVar(&o.baseSHA, "base-sha", "", "")
	flags.Uint64Var(&o.pullRequest, "pull-request", 0, "")
	result := initialMergeGroupReceipt()
	code := 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspectMergeGroupFeedback(ctx, api, o, now)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}

// reviewedMergeGroupSkip admits only the checked contents of catalogue
// workflows whose reviewed event conditions deliberately skip all group jobs.
// A changed workflow must be qualified again rather than trusting its name.
func reviewedMergeGroupSkip(ctx context.Context, api reader, repository, path, revision string) bool {
	if repository != "devantler-tech/.github" || !shaPattern.MatchString(revision) {
		return false
	}
	var allowedBlobs []string
	switch path {
	case ".github/workflows/dependency-review.yaml":
		allowedBlobs = []string{"0763d09ee208c62dccf792663f9492ff727faea2"}
	case ".github/workflows/validate-go-project.yaml":
		allowedBlobs = []string{
			"cae4d8942d43259ca7da38e70f9ff84596178a38",
			"d7d931710a9f4f75bba0569ab6658e5eab1f0275",
			"4449455a760d3a0643ef34b74ed8d3ee8215e279",
		}
	default:
		return false
	}
	var file struct {
		Type string `json:"type"`
		Path string `json:"path"`
		SHA  string `json:"sha"`
	}
	route := "repos/" + repository + "/contents/" + path + "?ref=" + revision
	return readJSON(ctx, api, route, &file) == nil && file.Type == "file" && file.Path == path &&
		slices.Contains(allowedBlobs, file.SHA)
}
