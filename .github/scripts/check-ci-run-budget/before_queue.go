// Package main proves which checks ran on a pull request before it entered the queue.
package main

import (
	"context"
	"fmt"
	"slices"
	"time"
)

// beforeQueueEvidence lists the required checks that merge groups skip and that ran on
// the pull request instead. They finished before the queue, so they are outside its clock.
type beforeQueueEvidence struct {
	PullBase  string             `json:"pull_request_base_sha"`
	Workflows []workflowEvidence `json:"workflows,omitempty"`
	Managed   []receipt          `json:"managed_analyses,omitempty"`
}

const codeQuality = "code-quality"

// collectBeforeQueue looks for the real run of every check that this merge group skipped.
// GitHub's own rule record is no substitute: it reports Code Quality as passed even for
// pull requests on which the analysis never ran. A missing, skipped, failed or later run
// therefore withholds the verdict, and the returned reason says which kind it was.
func collectBeforeQueue(ctx context.Context, api reader, o mergeGroupOptions, repoID uint64, required feedbackRequirements,
	group []workflowEvidence, enqueuedAt string, now time.Time) (*beforeQueueEvidence, string) {
	var skipped []requiredWorkflow
	for _, workflow := range group {
		if workflow.Run.State == "event_skipped" {
			skipped = append(skipped, workflow.Requirement)
		}
	}
	quality := slices.Contains(required.Managed, codeQuality)
	if len(skipped) == 0 && !quality {
		return nil, ""
	}
	pull, valid := beforeQueueSubject(ctx, api, o, repoID)
	if !valid {
		return nil, "pull_request_before_queue_unverified"
	}
	result := &beforeQueueEvidence{PullBase: pull.baseSHA}
	if len(skipped) != 0 {
		runs, err := readFeedbackRuns(ctx, api, pull, repoID, "pull_request")
		if err != nil {
			return nil, "skipped_workflows_unproven_before_queue"
		}
		workflows, valid := collectRequiredWorkflows(ctx, api, pull, repoID, skipped, runs, now)
		if !valid || workflows.Failed || slices.ContainsFunc(workflows.Evidence, func(workflow workflowEvidence) bool {
			return !finishedBefore(workflow.Run, enqueuedAt)
		}) {
			return nil, "skipped_workflows_unproven_before_queue"
		}
		result.Workflows = workflows.Evidence
	}
	if quality {
		// An analysis of the integration commit itself would belong in the queue's clock.
		ownRuns, err := readFeedbackRuns(ctx, api, o.statusOptions, repoID, "dynamic")
		subject := managedSubject{service: codeQuality}
		if err != nil || slices.ContainsFunc(ownRuns, func(run candidateWorkflowRun) bool { return run.Path == subject.workflowPath() }) {
			return nil, "merge_group_code_quality_unsupported"
		}
		runs, err := readFeedbackRuns(ctx, api, pull, repoID, "dynamic")
		if err != nil {
			return nil, "code_quality_unproven_before_queue"
		}
		managed, valid, failed := collectFeedbackManaged(ctx, api, pull, []string{codeQuality}, runs, now)
		if !valid || failed || len(managed) != 1 || !finishedBefore(managed[0], enqueuedAt) {
			return nil, "code_quality_unproven_before_queue"
		}
		result.Managed = managed
	}
	return result, ""
}

// beforeQueueSubject names the pull request as it stood outside the queue. Its recorded
// base can be older than the protected commit that the queue builds on.
func beforeQueueSubject(ctx context.Context, api reader, o mergeGroupOptions, repoID uint64) (statusOptions, bool) {
	var pr managedPullRequest
	if readJSON(ctx, api, fmt.Sprintf("repos/%s/pulls/%d", o.repository, o.pullRequest), &pr) != nil ||
		!shaPattern.MatchString(pr.Base.SHA) {
		return statusOptions{}, false
	}
	pull := o.statusOptions
	pull.head, pull.baseSHA, pull.groupBranch = o.prHead, pr.Base.SHA, ""
	_, valid := readStatusPullRequest(ctx, api, pull, repoID)
	return pull, valid
}

func finishedBefore(run receipt, enqueuedAt string) bool {
	completed, completedErr := time.Parse(time.RFC3339Nano, run.CompletedAt)
	enqueued, enqueuedErr := time.Parse(time.RFC3339Nano, enqueuedAt)
	return completedErr == nil && enqueuedErr == nil && !completed.After(enqueued)
}
