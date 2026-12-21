// Package main loads managed repository inputs for CI budget checks.
package main

import (
	"context"
	"fmt"
	"strings"
)

type managedSubject struct {
	service     string
	pullRequest uint64
	baseBranch  string
	baseSHA     string
}

func (s managedSubject) workflowPath() string {
	switch s.service {
	case "code-scanning":
		return "dynamic/github-code-scanning/codeql"
	case "code-quality":
		return "dynamic/github-code-quality/codeql"
	}
	return ""
}

func (s managedSubject) valid(o options) bool {
	base := policyOptions{repository: o.repository, branch: s.baseBranch, baseSHA: s.baseSHA}
	return s.pullRequest > 0 && base.valid() && o.event == "dynamic" &&
		o.workflow != "" && o.workflow == s.workflowPath() && o.workflowSourceURL == "" &&
		strings.HasPrefix(o.workflowURL, "https://api.github.com/repos/"+o.repository+"/actions/workflows/")
}

type managedWorkflow struct {
	ID    uint64 `json:"id"`
	Path  string `json:"path"`
	State string `json:"state"`
	URL   string `json:"url"`
}

type managedCheckSuite struct {
	ID         uint64 `json:"id"`
	Head       string `json:"head_sha"`
	HeadBranch string `json:"head_branch"`
	Status     string `json:"status"`
	Conclusion string `json:"conclusion"`
	App        struct {
		ID   uint64 `json:"id"`
		Slug string `json:"slug"`
	} `json:"app"`
	Repository struct {
		ID   uint64 `json:"id"`
		Name string `json:"full_name"`
	} `json:"repository"`
}

type managedPullRequest struct {
	Number uint64 `json:"number"`
	State  string `json:"state"`
	Head   struct {
		SHA string `json:"sha"`
	} `json:"head"`
	Base struct {
		Branch string `json:"ref"`
		SHA    string `json:"sha"`
		Repo   struct {
			ID   uint64 `json:"id"`
			Name string `json:"full_name"`
		} `json:"repo"`
	} `json:"base"`
}

// verifyManagedAnalysis binds a generated CodeQL run to its workflow, check suite and open PR.
func verifyManagedAnalysis(ctx context.Context, api reader, o options, run workflowRun) bool {
	subject := o.managed
	branch := fmt.Sprintf("refs/pull/%d/head", subject.pullRequest)
	if run.HeadBranch != branch || run.CheckSuiteID == 0 || run.Repository.ID == 0 {
		return false
	}
	prefix := "repos/" + o.repository
	var workflow managedWorkflow
	workflowPath := fmt.Sprintf("%s/actions/workflows/%d", prefix, run.WorkflowID)
	if err := readJSON(ctx, api, workflowPath, &workflow); err != nil ||
		workflow.ID != run.WorkflowID || workflow.Path != run.Path || workflow.State != "active" || workflow.URL != run.WorkflowURL {
		return false
	}
	var suite managedCheckSuite
	suitePath := fmt.Sprintf("%s/check-suites/%d", prefix, run.CheckSuiteID)
	if err := readJSON(ctx, api, suitePath, &suite); err != nil ||
		suite.ID != run.CheckSuiteID || suite.Head != run.Head || suite.HeadBranch != branch ||
		suite.Repository.ID != run.Repository.ID || suite.Repository.Name != o.repository ||
		suite.App.ID != 15368 || suite.App.Slug != "github-actions" ||
		suite.Status != run.Status || suite.Conclusion != run.Conclusion {
		return false
	}
	var pr managedPullRequest
	prPath := fmt.Sprintf("%s/pulls/%d", prefix, subject.pullRequest)
	return readJSON(ctx, api, prPath, &pr) == nil &&
		pr.Number == subject.pullRequest && pr.State == "open" && pr.Head.SHA == o.head &&
		pr.Base.Repo.ID == run.Repository.ID && pr.Base.Repo.Name == o.repository &&
		pr.Base.Branch == subject.baseBranch && pr.Base.SHA == subject.baseSHA
}
