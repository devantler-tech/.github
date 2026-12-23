// Package main records repository CodeQL observations for budget checks.
package main

import (
	"context"
	"fmt"
	"net/url"
	"slices"
	"strings"
	"time"
)

const ksailScanPath = ".github/workflows/codeql.yaml"
const ksailScanWorkflowID = 349033782

var ksailScanLanguages = []string{"actions", "go", "javascript-typescript"}

type repositoryScanEvidence struct {
	Run            receipt  `json:"run"`
	WorkflowBlob   string   `json:"workflow_blob"`
	IntegrationSHA string   `json:"integration_sha"`
	AnalyzedSHA    string   `json:"analyzed_sha"`
	CheckID        uint64   `json:"check_id"`
	CheckCompleted string   `json:"check_completed_at"`
	AnalysisIDs    []uint64 `json:"analysis_ids"`
}

// Only the repository and protected workflow whose coverage was checked are enrolled.
func usesRepositoryCodeQL(o statusOptions, repoID uint64, services []string, dynamicRuns []candidateWorkflowRun) bool {
	return o.repository == "devantler-tech/ksail" && repoID == 737584922 && o.branch == "main" &&
		slices.Contains(services, "code-scanning") && !slices.ContainsFunc(dynamicRuns, func(run candidateWorkflowRun) bool {
		return run.Path == "dynamic/github-code-scanning/codeql"
	})
}

type scanIntegration struct {
	SHA     string `json:"sha"`
	Parents []struct {
		SHA string `json:"sha"`
	} `json:"parents"`
	Tree struct {
		SHA string `json:"sha"`
	} `json:"tree"`
	Verification struct {
		Verified bool   `json:"verified"`
		Reason   string `json:"reason"`
	} `json:"verification"`
}

func readScanIntegration(ctx context.Context, api reader, prefix, sha string, o statusOptions) (scanIntegration, bool) {
	var commit scanIntegration
	if !shaPattern.MatchString(sha) || readJSON(ctx, api, prefix+"/git/commits/"+sha, &commit) != nil {
		return commit, false
	}
	return commit, commit.SHA == sha && shaPattern.MatchString(commit.Tree.SHA) && len(commit.Parents) == 2 &&
		commit.Parents[0].SHA == o.baseSHA && commit.Parents[1].SHA == o.head &&
		commit.Verification.Verified && commit.Verification.Reason == "valid"
}

func readScanWorkflowBlob(ctx context.Context, api reader, prefix, sourceSHA string) string {
	var file struct {
		Path string `json:"path"`
		Type string `json:"type"`
		SHA  string `json:"sha"`
	}
	path := prefix + "/contents/" + ksailScanPath + "?ref=" + sourceSHA
	if readJSON(ctx, api, path, &file) != nil || file.Type != "file" || file.Path != ksailScanPath || !shaPattern.MatchString(file.SHA) {
		return ""
	}
	return file.SHA
}

type scanWindow struct {
	from, to time.Time
}

func scanLanguageWindows(ctx context.Context, api reader, runPath string, selected candidateWorkflowRun,
	created, completed time.Time) (map[string]scanWindow, bool) {
	var page struct {
		Total *uint64           `json:"total_count"`
		Jobs  []nativeStatusJob `json:"jobs"`
	}
	if readJSON(ctx, api, runPath+"/jobs?filter=latest&per_page=100&page=1", &page) != nil ||
		page.Total == nil || *page.Total != uint64(len(ksailScanLanguages)) || len(page.Jobs) != len(ksailScanLanguages) {
		return nil, false
	}
	windows := make(map[string]scanWindow, len(ksailScanLanguages))
	seen := make(map[uint64]bool)
	for _, j := range page.Jobs {
		if j.ID == 0 || seen[j.ID] || j.RunID != selected.ID || j.Attempt != selected.Attempt || j.Head != selected.Head ||
			j.Status != "completed" || j.Conclusion != "success" || j.StartedAt == nil || j.CompletedAt == nil {
			return nil, false
		}
		index := slices.IndexFunc(ksailScanLanguages, func(language string) bool { return j.Name == "Analyze ("+language+")" })
		if index < 0 {
			return nil, false
		}
		language := ksailScanLanguages[index]
		from, startErr := time.Parse(time.RFC3339Nano, *j.StartedAt)
		to, endErr := time.Parse(time.RFC3339Nano, *j.CompletedAt)
		if _, duplicate := windows[language]; duplicate || startErr != nil || endErr != nil ||
			from.Before(created) || to.Before(from) || to.After(completed) {
			return nil, false
		}
		windows[language] = scanWindow{from: from, to: to}
		seen[j.ID] = true
	}
	return windows, true
}

type nativeCodeAnalysis struct {
	ID        uint64  `json:"id"`
	Ref       string  `json:"ref"`
	SHA       string  `json:"commit_sha"`
	Key       string  `json:"analysis_key"`
	Category  string  `json:"category"`
	Error     *string `json:"error"`
	Warning   *string `json:"warning"`
	CreatedAt string  `json:"created_at"`
	Tool      struct {
		Name string `json:"name"`
	} `json:"tool"`
}

// A cancelled run for an earlier commit can still upload its failed analysis after this
// run was created. This run cannot upload before its first language job starts, so
// everything older than that belongs to another run.
func readRepositoryAnalyses(ctx context.Context, api reader, prefix, ref string, completed time.Time,
	windows map[string]scanWindow) (string, []uint64, bool) {
	const pageSize, limit = 100, 1000
	path := prefix + "/code-scanning/analyses?tool_name=CodeQL&ref=" + url.QueryEscape(ref)
	ids := make(map[string]uint64, len(windows))
	seen := make(map[uint64]bool)
	olderCommits := make(map[string]bool)
	var analyzed string
	firstStart := completed
	for _, window := range windows {
		if window.from.Before(firstStart) {
			firstStart = window.from
		}
	}
	for page := 1; page <= limit/pageSize; page++ {
		var batch []nativeCodeAnalysis
		if readJSON(ctx, api, fmt.Sprintf("%s&per_page=%d&page=%d", path, pageSize, page), &batch) != nil ||
			batch == nil || len(batch) > pageSize {
			return "", nil, false
		}
		for _, item := range batch {
			uploaded, err := time.Parse(time.RFC3339Nano, item.CreatedAt)
			if err != nil || item.ID == 0 || seen[item.ID] || item.Ref != ref ||
				item.Tool.Name != "CodeQL" || !shaPattern.MatchString(item.SHA) {
				return "", nil, false
			}
			seen[item.ID] = true
			if uploaded.After(completed) {
				return "", nil, false
			}
			if uploaded.Before(firstStart) {
				olderCommits[item.SHA] = true
				continue
			}
			language, recognized := strings.CutPrefix(item.Category, "/language:")
			window, expected := windows[language]
			if !recognized || !expected || ids[language] != 0 || item.Key != ksailScanPath+":analyze" ||
				item.Error == nil || *item.Error != "" || item.Warning == nil || *item.Warning != "" ||
				uploaded.Before(window.from) || uploaded.After(window.to) ||
				(analyzed != "" && item.SHA != analyzed) {
				return "", nil, false
			}
			analyzed, ids[language] = item.SHA, item.ID
		}
		if len(batch) < pageSize {
			if len(ids) != len(windows) || analyzed == "" || olderCommits[analyzed] {
				return "", nil, false
			}
			evidence := make([]uint64, 0, len(windows))
			for _, language := range ksailScanLanguages {
				evidence = append(evidence, ids[language])
			}
			return analyzed, evidence, true
		}
	}
	return "", nil, false
}

func readScanCheck(ctx context.Context, api reader, prefix string, o statusOptions, repoID uint64, created, now time.Time) (nativeStatusCheck, bool) {
	var page struct {
		Total  *uint64 `json:"total_count"`
		Checks []struct {
			nativeStatusCheck
			PullRequests []runPullRequest `json:"pull_requests"`
		} `json:"check_runs"`
	}
	path := prefix + "/commits/" + o.head + "/check-runs?check_name=CodeQL&filter=all&per_page=100&page=1"
	if readJSON(ctx, api, path, &page) != nil || page.Total == nil || *page.Total != 1 || len(page.Checks) != 1 {
		return nativeStatusCheck{}, false
	}
	selected := page.Checks[0]
	check := selected.nativeStatusCheck
	start, startErr := time.Parse(time.RFC3339Nano, check.Start)
	end, endErr := time.Parse(time.RFC3339Nano, check.End)
	match := candidateWorkflowRun{PullRequests: selected.PullRequests}
	return check, check.ID > 0 && check.CheckSuite.ID > 0 && check.Name == "CodeQL" && check.Head == o.head &&
		check.App.ID == 57789 && check.App.Slug == "github-advanced-security" && check.Status == "completed" &&
		check.Conclusion == "success" && check.Details == fmt.Sprintf("https://github.com/%s/runs/%d", o.repository, check.ID) &&
		match.belongsTo(o, repoID) && startErr == nil && endErr == nil && !start.Before(created) && !end.Before(start) &&
		!end.After(now.Add(5*time.Second))
}

func collectRepositoryCodeQL(ctx context.Context, api reader, o statusOptions, repoID uint64,
	runs []candidateWorkflowRun, now time.Time) (repositoryScanEvidence, bool, bool) {
	var result repositoryScanEvidence
	var selected candidateWorkflowRun
	for _, candidate := range runs {
		if candidate.Path != ksailScanPath && candidate.WorkflowID != ksailScanWorkflowID {
			continue
		}
		if selected.ID != 0 || candidate.Path != ksailScanPath || candidate.WorkflowID != ksailScanWorkflowID ||
			candidate.Attempt != 1 || !candidate.belongsTo(o, repoID) {
			return result, false, false
		}
		selected = candidate
	}
	if selected.ID == 0 {
		return result, false, false
	}
	prefix := "repos/" + o.repository
	var setup struct {
		State string `json:"state"`
	}
	if readJSON(ctx, api, prefix+"/code-scanning/default-setup", &setup) != nil || setup.State != "not-configured" {
		return result, false, false
	}

	blob := readScanWorkflowBlob(ctx, api, prefix, o.baseSHA)
	if blob == "" || readScanWorkflowBlob(ctx, api, prefix, o.head) != blob {
		return result, false, false
	}
	opts := options{repository: o.repository, head: o.head, workflow: selected.Path, event: "pull_request",
		runID: selected.ID, attempt: selected.Attempt, workflowURL: selected.WorkflowURL,
		workflowSourceURL: "https://github.com/" + o.repository + "/blob/" + o.head + "/" + selected.Path}
	run, _ := inspect(ctx, opts, api, now)
	switch run.State {
	case "ci_failed":
		return result, true, true
	case "within_budget", "over_budget":
	default:
		return result, false, false
	}

	created, startErr := time.Parse(time.RFC3339Nano, run.CreatedAt)
	completed, endErr := time.Parse(time.RFC3339Nano, run.CompletedAt)
	if startErr != nil || endErr != nil {
		return result, false, false
	}
	runPath := fmt.Sprintf("%s/actions/runs/%d", prefix, selected.ID)
	windows, valid := scanLanguageWindows(ctx, api, runPath, selected, created, completed)
	if !valid {
		return result, false, false
	}
	ref := fmt.Sprintf("refs/pull/%d/merge", o.pullRequest)
	analyzedSHA, ids, valid := readRepositoryAnalyses(ctx, api, prefix, ref, completed, windows)
	if !valid {
		return result, false, false
	}
	var mergeRef struct {
		Ref    string `json:"ref"`
		Object struct {
			Type string `json:"type"`
			SHA  string `json:"sha"`
		} `json:"object"`
	}
	if readJSON(ctx, api, fmt.Sprintf("%s/git/ref/pull/%d/merge", prefix, o.pullRequest), &mergeRef) != nil ||
		mergeRef.Ref != ref || mergeRef.Object.Type != "commit" {
		return result, false, false
	}
	active, activeOK := readScanIntegration(ctx, api, prefix, mergeRef.Object.SHA, o)
	analyzed, analyzedOK := readScanIntegration(ctx, api, prefix, analyzedSHA, o)
	if !activeOK || !analyzedOK || active.Tree.SHA != analyzed.Tree.SHA ||
		readScanWorkflowBlob(ctx, api, prefix, analyzedSHA) != blob {
		return result, false, false
	}
	check, valid := readScanCheck(ctx, api, prefix, o, repoID, created, now)
	if !valid {
		return result, false, false
	}
	return repositoryScanEvidence{Run: run, WorkflowBlob: blob, IntegrationSHA: active.SHA, AnalyzedSHA: analyzedSHA,
		CheckID: check.ID, CheckCompleted: check.End, AnalysisIDs: ids}, true, false
}
