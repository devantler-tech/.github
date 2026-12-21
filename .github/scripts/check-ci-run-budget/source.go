// Package main retrieves the observations used by budget checks.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"strings"
)

const workflowSourceQuery = `query($run: ID!) {
  node(id: $run) {
    ... on WorkflowRun {
      id
      databaseId
      event
      runAttempt
      file { path repositoryName repositoryFileUrl }
      workflow { databaseId }
      checkSuite { databaseId repository { nameWithOwner } commit { oid } }
    }
  }
}`

var nodeIDPattern = regexp.MustCompile(`^[A-Za-z0-9_+=/-]{1,256}$`)

type workflowSource struct {
	ID         string `json:"id"`
	DatabaseID uint64 `json:"databaseId"`
	Event      string `json:"event"`
	RunAttempt uint64 `json:"runAttempt"`
	File       struct {
		Path string `json:"path"`
		Repo string `json:"repositoryName"`
		URL  string `json:"repositoryFileUrl"`
	} `json:"file"`
	Workflow struct {
		DatabaseID uint64 `json:"databaseId"`
	} `json:"workflow"`
	CheckSuite struct {
		DatabaseID uint64 `json:"databaseId"`
		Repository struct {
			Name string `json:"nameWithOwner"`
		} `json:"repository"`
		Commit struct {
			OID string `json:"oid"`
		} `json:"commit"`
	} `json:"checkSuite"`
}

type workflowSourceReader interface {
	readWorkflowSource(context.Context, string) (workflowSource, error)
}

// expectedSourceRepository admits an immutable GitHub file URL as identity data.
func (o options) expectedSourceRepository() (string, bool) {
	if o.workflowSourceURL == "" {
		return "", true
	}
	url, githubURL := strings.CutPrefix(o.workflowSourceURL, "https://github.com/")
	repo, versionedPath, blob := strings.Cut(url, "/blob/")
	sha, path, hasPath := strings.Cut(versionedPath, "/")
	return repo, o.workflowURL != "" && githubURL && blob && hasPath &&
		validRepository(repo) && shaPattern.MatchString(sha) && path == o.workflow
}

// verifyWorkflowSource cross-checks the native run and suite before accepting the source file.
func verifyWorkflowSource(ctx context.Context, api reader, o options, run workflowRun, repo string) bool {
	sourceAPI, supported := api.(workflowSourceReader)
	if !supported || !nodeIDPattern.MatchString(run.NodeID) || run.CheckSuiteID == 0 {
		return false
	}
	source, err := sourceAPI.readWorkflowSource(ctx, run.NodeID)
	return err == nil && source.ID == run.NodeID && source.DatabaseID == run.ID &&
		source.Event == run.Event && source.RunAttempt == run.Attempt &&
		source.Workflow.DatabaseID == run.WorkflowID && source.CheckSuite.DatabaseID == run.CheckSuiteID &&
		source.CheckSuite.Repository.Name == run.Repository.Name && source.CheckSuite.Commit.OID == run.Head &&
		source.File.Path == o.workflow && source.File.Repo == repo && source.File.URL == o.workflowSourceURL
}

// readWorkflowSource queries a fixed GitHub API using the opaque native node ID.
func (a commandAPI) readWorkflowSource(ctx context.Context, nodeID string) (workflowSource, error) {
	var data struct {
		Node *workflowSource `json:"node"`
	}
	if err := a.readGraphQL(ctx, &data, workflowSourceQuery, "run="+nodeID); err != nil || data.Node == nil {
		return workflowSource{}, fmt.Errorf("invalid workflow source metadata")
	}
	return *data.Node, nil
}

func (a commandAPI) readGraphQL(ctx context.Context, out any, query string, variables ...string) error {
	args := []string{"graphql", "-f", "query=" + query}
	for _, variable := range variables {
		args = append(args, "-f", variable)
	}
	data, err := a.request(ctx, args...)
	if err != nil {
		return err
	}
	var response struct {
		Data   json.RawMessage   `json:"data"`
		Errors []json.RawMessage `json:"errors"`
	}
	if err := json.Unmarshal(data, &response); err != nil || len(response.Errors) != 0 ||
		len(response.Data) == 0 || string(response.Data) == "null" || json.Unmarshal(response.Data, out) != nil {
		return fmt.Errorf("invalid GitHub GraphQL metadata")
	}
	return nil
}
