// Package main evaluates whether CI checks deliver feedback within their declared budgets.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

type options struct {
	repository, head, workflow, event string
	runID, attempt                    uint64
	workflowURL, workflowSourceURL    string
	managed                           *managedSubject
	approvedEventSkip                 bool
}

type reader interface {
	read(context.Context, string) ([]byte, error)
}

type receipt struct {
	Schema            int      `json:"schema"`
	State             string   `json:"state"`
	Scope             string   `json:"scope"`
	Reason            string   `json:"reason"`
	Repository        string   `json:"repository,omitempty"`
	RunID             uint64   `json:"run_id,omitempty"`
	Attempt           uint64   `json:"attempt,omitempty"`
	Head              string   `json:"head_sha,omitempty"`
	WorkflowURL       string   `json:"workflow_url,omitempty"`
	WorkflowSourceURL string   `json:"workflow_source_url,omitempty"`
	ManagedService    string   `json:"managed_service,omitempty"`
	PullRequest       uint64   `json:"pull_request,omitempty"`
	BaseBranch        string   `json:"base_branch,omitempty"`
	BaseSHA           string   `json:"base_sha,omitempty"`
	CreatedAt         string   `json:"created_at,omitempty"`
	CompletedAt       string   `json:"completed_at,omitempty"`
	Jobs              int      `json:"jobs,omitempty"`
	BudgetSeconds     int      `json:"budget_seconds"`
	ElapsedSeconds    *float64 `json:"elapsed_seconds"`
}

type workflowRun struct {
	ID           uint64 `json:"id"`
	Attempt      uint64 `json:"run_attempt"`
	NodeID       string `json:"node_id"`
	CheckSuiteID uint64 `json:"check_suite_id"`
	Repository   struct {
		ID   uint64 `json:"id"`
		Name string `json:"full_name"`
	} `json:"repository"`
	Head        string `json:"head_sha"`
	HeadBranch  string `json:"head_branch"`
	Path        string `json:"path"`
	WorkflowID  uint64 `json:"workflow_id"`
	WorkflowURL string `json:"workflow_url"`
	Event       string `json:"event"`
	Status      string `json:"status"`
	Conclusion  string `json:"conclusion"`
	CreatedAt   string `json:"created_at"`
}

type job struct {
	ID          uint64  `json:"id"`
	RunID       uint64  `json:"run_id"`
	Attempt     uint64  `json:"run_attempt"`
	Head        string  `json:"head_sha"`
	Status      string  `json:"status"`
	Conclusion  string  `json:"conclusion"`
	StartedAt   *string `json:"started_at"`
	CompletedAt *string `json:"completed_at"`
}

type jobsPage struct {
	Total *uint64 `json:"total_count"`
	Jobs  []job   `json:"jobs"`
}

var repositoryPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}$`)
var shaPattern = regexp.MustCompile(`^[a-f0-9]{40}$`)
var workflowPattern = regexp.MustCompile(`^\.github/workflows/[A-Za-z0-9_-][A-Za-z0-9_.-]*\.ya?ml$`)

// valid admits only complete native identities and supported CI events.
func (o options) valid() bool {
	if !validRepository(o.repository) || !shaPattern.MatchString(o.head) || o.runID == 0 || o.attempt == 0 {
		return false
	}
	if o.managed != nil {
		return o.managed.valid(o)
	}
	return workflowPattern.MatchString(o.workflow) && (o.event == "pull_request" || o.event == "merge_group")
}

func validRepository(repository string) bool {
	return repositoryPattern.MatchString(repository) &&
		!strings.HasSuffix(repository, "/.") && !strings.HasSuffix(repository, "/..")
}

// expectedWorkflowID validates the native repository or ruleset workflow URL as identity data.
func (o options) expectedWorkflowID() (uint64, bool) {
	if o.workflowURL == "" {
		return 0, true
	}
	path, matched := strings.CutPrefix(o.workflowURL, "https://api.github.com/repos/"+o.repository+"/actions/")
	kind, id, separated := strings.Cut(path, "/")
	if !matched || !separated || (kind != "workflows" && kind != "required_workflows") {
		return 0, false
	}
	workflowID, err := strconv.ParseUint(id, 10, 64)
	return workflowID, err == nil && workflowID > 0 && strconv.FormatUint(workflowID, 10) == id
}

// readJSON rejects failed, oversized or malformed metadata without exposing it.
func readJSON(ctx context.Context, api reader, path string, out any) error {
	data, err := api.read(ctx, path)
	if err != nil {
		return fmt.Errorf("metadata read failed")
	}
	if len(data) > 8<<20 {
		return fmt.Errorf("metadata response too large")
	}
	if err := json.Unmarshal(data, out); err != nil {
		return fmt.Errorf("invalid metadata")
	}
	return nil
}

// inspect binds complete native evidence to one stable run and its original clock.
// Exit codes distinguish an under-budget success, a failed verdict and unknown data.
func inspect(ctx context.Context, o options, api reader, now time.Time) (receipt, int) {
	result := receipt{Schema: 1, State: "unknown", Scope: "single_workflow_run", Reason: "invalid_arguments", BudgetSeconds: 900}
	if o.managed != nil {
		result.Scope = "single_managed_analysis_run"
	}
	unknown := func(reason string) (receipt, int) { result.Reason = reason; return result, 2 }
	if !o.valid() {
		return result, 2
	}
	workflowID, valid := o.expectedWorkflowID()
	if !valid {
		return result, 2
	}
	sourceRepo, valid := o.expectedSourceRepository()
	if !valid {
		return result, 2
	}
	result.Repository = o.repository
	result.RunID = o.runID
	result.Attempt = o.attempt
	result.Head = o.head
	path := fmt.Sprintf("repos/%s/actions/runs/%d", o.repository, o.runID)
	var run workflowRun
	if err := readJSON(ctx, api, path, &run); err != nil {
		return unknown("run_read_failed")
	}
	if run.ID != o.runID || run.Attempt != o.attempt || run.Repository.Name != o.repository ||
		run.Head != o.head || run.Path != o.workflow || run.Event != o.event || run.Status != "completed" {
		return unknown("run_identity_or_state_mismatch")
	}
	if workflowID != 0 && (run.WorkflowID != workflowID || run.WorkflowURL != o.workflowURL) {
		return unknown("workflow_identity_mismatch")
	}
	if sourceRepo != "" && !verifyWorkflowSource(ctx, api, o, run, sourceRepo) {
		return unknown("workflow_source_unverified")
	}
	if o.managed != nil && !verifyManagedAnalysis(ctx, api, o, run) {
		return unknown("managed_analysis_identity_unverified")
	}
	created, err := time.Parse(time.RFC3339Nano, run.CreatedAt)
	if err != nil || created.Year() < 2008 || created.After(now.Add(5*time.Second)) {
		return unknown("invalid_creation_time")
	}
	revalidateRun := func() string {
		if sourceRepo != "" && !verifyWorkflowSource(ctx, api, o, run, sourceRepo) {
			return "final_workflow_source_unverified"
		}
		var final workflowRun
		if err := readJSON(ctx, api, path, &final); err != nil {
			return "final_run_read_failed"
		}
		if final != run {
			return "run_changed_during_read"
		}
		if o.managed != nil && !verifyManagedAnalysis(ctx, api, o, final) {
			return "managed_analysis_identity_changed"
		}
		return ""
	}
	if run.Conclusion == "failure" || run.Conclusion == "cancelled" || run.Conclusion == "timed_out" || run.Conclusion == "action_required" {
		if reason := revalidateRun(); reason != "" {
			return unknown(reason)
		}
		result.State = "ci_failed"
		result.Reason = "workflow_did_not_succeed"
		return result, 1
	}
	skipped := o.event == "merge_group" && o.approvedEventSkip && run.Conclusion == "skipped"
	if run.Conclusion != "success" && !skipped {
		return unknown("workflow_result_unknown")
	}
	var expected uint64
	seen := map[uint64]bool{}
	var ended time.Time
	successful := false
	for page := 1; page <= 100; page++ {
		var data jobsPage
		if err := readJSON(ctx, api, fmt.Sprintf("%s/jobs?filter=latest&per_page=100&page=%d", path, page), &data); err != nil {
			return unknown("jobs_read_failed")
		}
		if data.Total == nil || *data.Total == 0 || *data.Total > 10000 {
			return unknown("invalid_job_count")
		}
		if page == 1 {
			expected = *data.Total
		}
		if *data.Total != expected {
			return unknown("job_count_changed")
		}
		remaining := expected - uint64(len(seen))
		wanted := remaining
		if wanted > 100 {
			wanted = 100
		}
		if uint64(len(data.Jobs)) != wanted {
			return unknown("incomplete_job_page")
		}
		for _, j := range data.Jobs {
			if j.ID == 0 || seen[j.ID] || j.RunID != o.runID || j.Attempt == 0 || j.Attempt > o.attempt || j.Head != o.head || j.Status != "completed" {
				return unknown("job_identity_or_state_mismatch")
			}
			seen[j.ID] = true
			if (j.Conclusion != "success" && j.Conclusion != "skipped") || (skipped && j.Conclusion != "skipped") {
				return unknown("job_did_not_succeed")
			}
			if j.CompletedAt == nil {
				return unknown("missing_job_times")
			}
			end, err := time.Parse(time.RFC3339Nano, *j.CompletedAt)
			if err != nil || end.Before(created) || end.After(now.Add(5*time.Second)) {
				return unknown("invalid_job_times")
			}
			if j.Conclusion == "success" {
				if j.StartedAt == nil {
					return unknown("missing_job_times")
				}
				start, err := time.Parse(time.RFC3339Nano, *j.StartedAt)
				if err != nil || start.Before(created) || end.Before(start) {
					return unknown("invalid_job_times")
				}
				successful = true
			}
			// A native skip has no execution interval. GitHub may stamp its
			// synthetic start after completion; only its terminal time counts.
			if end.After(ended) {
				ended = end
			}
		}
		if uint64(len(seen)) == expected {
			break
		}
	}
	if uint64(len(seen)) != expected || ended.IsZero() || (!successful && !skipped) {
		return unknown("incomplete_jobs")
	}
	if reason := revalidateRun(); reason != "" {
		return unknown(reason)
	}
	if o.managed != nil {
		result.ManagedService = o.managed.service
		result.PullRequest = o.managed.pullRequest
		result.BaseBranch = o.managed.baseBranch
		result.BaseSHA = o.managed.baseSHA
	}
	elapsed := ended.Sub(created)
	seconds := elapsed.Seconds()
	result.CreatedAt = created.UTC().Format(time.RFC3339Nano)
	result.CompletedAt = ended.UTC().Format(time.RFC3339Nano)
	result.WorkflowURL = o.workflowURL
	result.WorkflowSourceURL = o.workflowSourceURL
	result.Jobs = len(seen)
	result.ElapsedSeconds = &seconds
	if skipped {
		result.State, result.Reason = "event_skipped", "reviewed_merge_group_skip"
		return result, 0
	}
	result.State = "within_budget"
	result.Reason = "completed_workflow_below_900_seconds"
	if elapsed >= 15*time.Minute {
		result.State = "over_budget"
		result.Reason = "optimize_or_redesign_workflow"
		return result, 1
	}
	return result, 0
}

type commandAPI struct{ program string }

type boundedBuffer struct{ bytes.Buffer }

// Write limits captured metadata so a child command cannot grow memory unboundedly.
func (b *boundedBuffer) Write(p []byte) (int, error) {
	if b.Len()+len(p) > 8<<20 {
		return 0, fmt.Errorf("metadata response too large")
	}
	return b.Buffer.Write(p)
}

// read performs a bounded GitHub-only GET and discards incomplete or failed output.
func (a commandAPI) read(ctx context.Context, path string) ([]byte, error) {
	return a.request(ctx, "--method", "GET", "--", path)
}

func (a commandAPI) request(ctx context.Context, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, a.program, append([]string{"api", "--hostname", "github.com"}, args...)...)
	cmd.Env = append(os.Environ(), "GH_PROMPT_DISABLED=1", "GH_DEBUG=")
	cmd.WaitDelay = 2 * time.Second
	var output boundedBuffer
	cmd.Stdout = &output
	cmd.Stderr = io.Discard
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("metadata command failed")
	}
	return output.Bytes(), nil
}

// execute validates CLI arguments and writes one sanitized single-run receipt.
func execute(args []string, out io.Writer, api reader, now time.Time) int {
	if len(args) > 0 && args[0] == "startup" {
		return executeStartup(args[1:], out, api)
	}
	if len(args) > 0 && args[0] == "policy" {
		return executePolicy(args[1:], out, api)
	}

	if len(args) > 0 && args[0] == "statuses" {
		return executeStatuses(args[1:], out, api, now)
	}

	if len(args) > 0 && args[0] == "pull-request" {
		return executePRFeedback(args[1:], out, api, now)
	}
	if len(args) > 0 && args[0] == "merge-group" {
		return executeMergeGroupFeedback(args[1:], out, api, now)
	}

	flags := flag.NewFlagSet("check-ci-run-budget", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	var o options
	if len(args) > 0 && args[0] == "managed" {
		args = args[1:]
		o.managed = &managedSubject{}
		flags.StringVar(&o.managed.service, "service", "", "")
		flags.Uint64Var(&o.managed.pullRequest, "pull-request", 0, "")
		flags.StringVar(&o.managed.baseBranch, "base-branch", "", "")
		flags.StringVar(&o.managed.baseSHA, "base-sha", "", "")
	} else {
		flags.StringVar(&o.workflow, "workflow-path", "", "")
		flags.StringVar(&o.workflowSourceURL, "workflow-source-url", "", "")
		flags.StringVar(&o.event, "event", "", "")
	}
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.head, "head-sha", "", "")
	flags.StringVar(&o.workflowURL, "workflow-url", "", "")
	flags.Uint64Var(&o.runID, "run-id", 0, "")
	flags.Uint64Var(&o.attempt, "attempt", 0, "")
	result := receipt{Schema: 1, State: "unknown", Scope: "single_workflow_run", Reason: "invalid_arguments", BudgetSeconds: 900}
	code := 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		if o.managed != nil {
			o.event = "dynamic"
			o.workflow = o.managed.workflowPath()
		}
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspect(ctx, o, api, now)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}

// main connects the native CLI reader to the process exit status.
func main() {
	os.Exit(execute(os.Args[1:], os.Stdout, commandAPI{program: "gh"}, time.Now()))
}
