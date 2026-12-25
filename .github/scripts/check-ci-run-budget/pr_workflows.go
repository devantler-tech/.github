// Package main correlates pull requests with their workflow runs.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"slices"
	"sort"
	"strings"
	"time"
)

type requiredWorkflow struct {
	RepositoryID uint64 `json:"repository_id"`
	Path         string `json:"path"`
	Ref          string `json:"ref"`
	SHA          string `json:"sha"`
}

type feedbackRequirements struct {
	StatusApps map[string]uint64
	Workflows  []requiredWorkflow
	Managed    []string
}

// feedbackPolicy enumerates every known CI requirement and refuses unfamiliar rule types.
func feedbackPolicy(policy *branchPolicy) (feedbackRequirements, error) {
	out := feedbackRequirements{}
	statuses, err := requiredStatuses(policy)
	if err != nil {
		return out, err
	}
	out.StatusApps = statuses
	var classic struct {
		Deployments bool `json:"requiresDeployments"`
	}
	if err := json.Unmarshal(policy.Classic, &classic); err != nil || classic.Deployments {
		return out, errors.New("classic deployment policy is unsupported")
	}
	for _, rule := range policy.Rules {
		var params branchRuleParameters
		switch rule.Type {
		case "workflows", "code_scanning":
			if err := json.Unmarshal(rule.Parameters, &params); err != nil {
				return out, err
			}
		}
		switch rule.Type {
		case "workflows":
			for _, workflow := range params.Workflows {
				if !slices.Contains(out.Workflows, workflow) {
					out.Workflows = append(out.Workflows, workflow)
				}
			}
		case "code_scanning":
			for _, scanner := range params.Scanners {
				if scanner.Tool != "CodeQL" {
					return out, errors.New("unsupported managed scanner")
				}
			}
			if !slices.Contains(out.Managed, "code-scanning") {
				out.Managed = append(out.Managed, "code-scanning")
			}
		case "code_quality":
			if !slices.Contains(out.Managed, "code-quality") {
				out.Managed = append(out.Managed, "code-quality")
			}
		case "required_status_checks", "merge_queue", "pull_request", "required_linear_history", "required_signatures",
			"creation", "update", "deletion", "non_fast_forward", "repository_name", "repository_transfer":
			// Status checks are collected above. The other rules are outside the PR CI clock.
		default:
			return out, errors.New("unsupported active branch rule")
		}
	}
	if len(out.StatusApps)+len(out.Workflows)+len(out.Managed) == 0 {
		return out, errors.New("empty CI policy")
	}
	return out, nil
}

type runPullRequest struct {
	Number uint64 `json:"number"`
	Head   struct {
		SHA string `json:"sha"`
	} `json:"head"`
	Base struct {
		Ref  string `json:"ref"`
		SHA  string `json:"sha"`
		Repo struct {
			ID uint64 `json:"id"`
		} `json:"repo"`
	} `json:"base"`
}

type candidateWorkflowRun struct {
	workflowRun
	PullRequests []runPullRequest `json:"pull_requests"`
}

func (r candidateWorkflowRun) belongsTo(o statusOptions, repoID uint64) bool {
	if o.groupBranch != "" {
		return r.Event == "merge_group" && r.HeadBranch == o.groupBranch && r.Head == o.head &&
			r.Repository.ID == repoID && r.Repository.Name == o.repository
	}
	for _, pr := range r.PullRequests {
		if pr.Number == o.pullRequest && pr.Head.SHA == o.head && pr.Base.Ref == o.branch &&
			pr.Base.SHA == o.baseSHA && pr.Base.Repo.ID == repoID {
			return true
		}
	}
	return false
}

// readFeedbackRuns checks the complete native event list, including pending and failed runs.
func readFeedbackRuns(ctx context.Context, api reader, o statusOptions, repoID uint64, event string) ([]candidateWorkflowRun, error) {
	const pageSize, limit = 50, 1000
	results := []candidateWorkflowRun{}
	seen := map[uint64]bool{}
	total := uint64(0)
	for page := 1; page <= limit/pageSize; page++ {
		var data struct {
			Total *uint64                `json:"total_count"`
			Runs  []candidateWorkflowRun `json:"workflow_runs"`
		}
		path := fmt.Sprintf("repos/%s/actions/runs?head_sha=%s&event=%s&per_page=%d&page=%d", o.repository, o.head, event, pageSize, page)
		if err := readJSON(ctx, api, path, &data); err != nil || data.Total == nil || *data.Total > limit || data.Runs == nil {
			return nil, errors.New("unavailable workflow run page")
		}
		if page == 1 {
			total = *data.Total
		}
		if total != *data.Total || uint64(len(data.Runs)) != min(pageSize, total-uint64(len(seen))) {
			return nil, errors.New("incomplete workflow run page")
		}
		for _, run := range data.Runs {
			if run.ID == 0 || seen[run.ID] || run.Attempt == 0 || run.Head != o.head || run.Event != event ||
				run.Repository.ID != repoID || run.Repository.Name != o.repository {
				return nil, errors.New("unexpected native workflow identity")
			}
			results = append(results, run)
			seen[run.ID] = true
		}
		if uint64(len(seen)) == total {
			sort.Slice(results, func(i, j int) bool { return results[i].ID < results[j].ID })
			return results, nil
		}
	}
	return nil, errors.New("workflow inventory limit exceeded")
}

type workflowSourceKey struct {
	RepositoryID uint64
	Ref          string
}

type workflowOrigin struct {
	Repository string
	Head       string
}

func readWorkflowOrigin(ctx context.Context, api reader, key workflowSourceKey) (workflowOrigin, bool) {
	var repo struct {
		ID   uint64 `json:"id"`
		Name string `json:"full_name"`
	}
	if err := readJSON(ctx, api, fmt.Sprintf("repositories/%d", key.RepositoryID), &repo); err != nil ||
		repo.ID != key.RepositoryID || repo.ID == 0 || !validRepository(repo.Name) {
		return workflowOrigin{}, false
	}
	if key.Ref == "" {
		return workflowOrigin{Repository: repo.Name}, true
	}
	name, branch := strings.CutPrefix(key.Ref, "refs/heads/")
	if !branch || !baseBranchPattern.MatchString(name) || strings.Contains(name, "..") || strings.HasSuffix(name, ".") {
		return workflowOrigin{}, false
	}
	var ref struct {
		Name      string `json:"name"`
		Protected bool   `json:"protected"`
		Commit    struct {
			SHA string `json:"sha"`
		} `json:"commit"`
	}
	path := fmt.Sprintf("repos/%s/branches/%s", repo.Name, url.PathEscape(name))
	if err := readJSON(ctx, api, path, &ref); err != nil || ref.Name != name ||
		!ref.Protected || !shaPattern.MatchString(ref.Commit.SHA) {
		return workflowOrigin{}, false
	}
	return workflowOrigin{Repository: repo.Name, Head: ref.Commit.SHA}, true
}

// workflowOriginsUnchanged reads every workflow source again, so a source that
// moved while the evidence was collected is noticed.
func workflowOriginsUnchanged(ctx context.Context, api reader, origins map[workflowSourceKey]workflowOrigin) bool {
	for key, initial := range origins {
		final, valid := readWorkflowOrigin(ctx, api, key)
		if !valid || initial != final {
			return false
		}
	}
	return true
}

func isWorkflowAncestor(ctx context.Context, api reader, repo, source, tip string) bool {
	if source == tip {
		return true
	}
	var comparison struct {
		Status string  `json:"status"`
		Ahead  *uint64 `json:"ahead_by"`
		Behind *uint64 `json:"behind_by"`
		Base   struct {
			SHA string `json:"sha"`
		} `json:"base_commit"`
		MergeBase struct {
			SHA string `json:"sha"`
		} `json:"merge_base_commit"`
	}
	path := fmt.Sprintf("repos/%s/compare/%s...%s?per_page=1", repo, source, tip)
	return readJSON(ctx, api, path, &comparison) == nil && comparison.Base.SHA == source && comparison.MergeBase.SHA == source &&
		comparison.Status == "ahead" && comparison.Ahead != nil && *comparison.Ahead > 0 &&
		comparison.Behind != nil && *comparison.Behind == 0
}

type workflowEvidence struct {
	Requirement requiredWorkflow `json:"requirement"`
	RefHead     string           `json:"source_ref_head,omitempty"`
	Run         receipt          `json:"run"`
}

type workflowCollection struct {
	Evidence []workflowEvidence
	Origins  map[workflowSourceKey]workflowOrigin
	Failed   bool
}

// collectRequiredWorkflows binds each policy entry to exactly one native execution.
// An ancestor of the protected ref records what actually ran, while a policy pin
// requires exact equality. No fetched file or API-supplied command is executed.
func collectRequiredWorkflows(ctx context.Context, api reader, o statusOptions, repoID uint64, wanted []requiredWorkflow,
	runs []candidateWorkflowRun, now time.Time) (workflowCollection, bool) {
	result := workflowCollection{Origins: make(map[workflowSourceKey]workflowOrigin)}
	sourceAPI, supported := api.(workflowSourceReader)
	if !supported && len(wanted) != 0 {
		return result, false
	}
	proven := map[[3]string]bool{}
	usedRuns := map[uint64]bool{}
	for _, want := range wanted {
		key := workflowSourceKey{want.RepositoryID, want.Ref}
		if want.SHA != "" {
			key.Ref = ""
		}
		origin, known := result.Origins[key]
		if !known {
			var valid bool
			origin, valid = readWorkflowOrigin(ctx, api, key)
			if !valid {
				return result, false
			}
			result.Origins[key] = origin
		}

		var selected candidateWorkflowRun
		var sourceURL string
		for _, candidate := range runs {
			prefix := "https://api.github.com/repos/" + o.repository + "/actions/required_workflows/"
			if candidate.Path != want.Path || !strings.HasPrefix(candidate.WorkflowURL, prefix) {
				continue
			}
			if !candidate.belongsTo(o, repoID) || !nodeIDPattern.MatchString(candidate.NodeID) {
				return result, false
			}
			source, err := sourceAPI.readWorkflowSource(ctx, candidate.NodeID)
			if err != nil || !validRepository(source.File.Repo) {
				return result, false
			}
			if source.File.Repo != origin.Repository {
				continue
			}
			if selected.ID != 0 {
				return result, false
			}
			selected, sourceURL = candidate, source.File.URL
		}
		if selected.ID == 0 || usedRuns[selected.ID] {
			return result, false
		}
		usedRuns[selected.ID] = true
		blobPath, matchesRepo := strings.CutPrefix(sourceURL, "https://github.com/"+origin.Repository+"/blob/")
		sha, path, hasPath := strings.Cut(blobPath, "/")
		if !matchesRepo || !hasPath || !shaPattern.MatchString(sha) || path != want.Path {
			return result, false
		}
		if want.SHA != "" {
			if sha != want.SHA {
				return result, false
			}
		} else {
			proof := [3]string{origin.Repository, sha, origin.Head}
			if !proven[proof] {
				if origin.Head == "" || !isWorkflowAncestor(ctx, api, origin.Repository, sha, origin.Head) {
					return result, false
				}
				proven[proof] = true
			}
		}
		runOptions := options{repository: o.repository, head: o.head, workflow: want.Path, event: o.event(),
			runID: selected.ID, attempt: selected.Attempt, workflowURL: selected.WorkflowURL, workflowSourceURL: sourceURL}
		if o.groupBranch != "" && selected.Conclusion == "skipped" {
			runOptions.approvedEventSkip = reviewedMergeGroupSkip(ctx, api, origin.Repository, path, sha)
		}
		measured, _ := inspect(ctx, runOptions, api, now)
		switch measured.State {
		case "within_budget", "over_budget", "event_skipped":
			result.Evidence = append(result.Evidence, workflowEvidence{want, origin.Head, measured})
		case "ci_failed":
			// A failure cannot establish the complete verdict until the other sources are verified.
			result.Failed = true
		default:
			return result, false
		}
	}
	return result, true
}
