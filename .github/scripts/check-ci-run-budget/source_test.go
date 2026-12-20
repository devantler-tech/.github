package main

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

const sourceFile = "https://github.com/example/.github/blob/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/.github/workflows/ci.yaml"

func sourceOptions() options {
	o := fixtureOptions()
	o.workflowURL = "https://api.github.com/repos/example/repo/actions/required_workflows/123"
	o.workflowSourceURL = sourceFile
	return o
}

type sourceFixtureAPI struct {
	fixtureAPI
	source, finalSource workflowSource
	sourceErr           error
	sourceReads         int
}

func (f *sourceFixtureAPI) readWorkflowSource(_ context.Context, id string) (workflowSource, error) {
	f.sourceReads++
	if id != f.source.ID {
		return workflowSource{}, errors.New("unexpected node ID")
	}
	if f.sourceReads == 2 {
		return f.finalSource, f.sourceErr
	}
	return f.source, f.sourceErr
}

func sourceFixture(t *testing.T, o options) sourceFixtureAPI {
	t.Helper()
	api := sourceFixtureAPI{fixtureAPI: fixture(899)}
	api.run = change(t, api.run, func(v map[string]any) {
		v["workflow_url"] = o.workflowURL
		v["workflow_id"] = 123
		v["node_id"] = "WFR_test-123"
		v["check_suite_id"] = 17
	})
	api.source.ID = "WFR_test-123"
	api.source.DatabaseID = o.runID
	api.source.Event = o.event
	api.source.RunAttempt = o.attempt
	api.source.Workflow.DatabaseID = 123
	api.source.CheckSuite.DatabaseID = 17
	api.source.CheckSuite.Repository.Name = o.repository
	api.source.CheckSuite.Commit.OID = o.head
	api.source.File.Path = o.workflow
	api.source.File.Repo = "example/.github"
	api.source.File.URL = sourceFile
	api.finalSource = api.source
	return api
}

func TestWorkflowSourceRequiresAnImmutableIdentity(t *testing.T) {
	for _, url := range []string{
		"https://another.example/example/.github/blob/" + head + "/.github/workflows/ci.yaml",
		"https://github.com/example/.github/blob/main/.github/workflows/ci.yaml",
		"https://github.com/example/.github/blob/" + head + "/.github/workflows/another.yaml",
		"https://github.com/example/../blob/" + head + "/.github/workflows/ci.yaml",
		sourceFile + "?download=1",
	} {
		o := sourceOptions()
		o.workflowSourceURL = url
		f := fixture(899)
		got, code := inspect(context.Background(), o, &f, time.Now())
		if code != 2 || f.reads != 0 || got.Reason != "invalid_arguments" {
			t.Fatalf("%q was admitted: %+v code=%d reads=%d", url, got, code, f.reads)
		}
	}
	o := sourceOptions()
	o.workflowURL = ""
	f := fixture(899)
	got, code := inspect(context.Background(), o, &f, time.Now())
	if code != 2 || f.reads != 0 || got.Reason != "invalid_arguments" {
		t.Fatalf("source admitted without native workflow identity: %+v code=%d reads=%d", got, code, f.reads)
	}
}

func TestWorkflowSourceMustMatchStableNativeEvidence(t *testing.T) {
	for _, tc := range []struct {
		name   string
		change func(*sourceFixtureAPI)
		reason string
	}{
		{name: "accepted"},
		{name: "different attempt", change: func(f *sourceFixtureAPI) { f.source.RunAttempt++ }},
		{name: "different event", change: func(f *sourceFixtureAPI) { f.source.Event = "merge_group" }},
		{name: "different run", change: func(f *sourceFixtureAPI) { f.source.DatabaseID++ }},
		{name: "different workflow", change: func(f *sourceFixtureAPI) { f.source.Workflow.DatabaseID++ }},
		{name: "different suite", change: func(f *sourceFixtureAPI) { f.source.CheckSuite.DatabaseID++ }},
		{name: "different target", change: func(f *sourceFixtureAPI) { f.source.CheckSuite.Repository.Name = "example/other" }},
		{name: "different head", change: func(f *sourceFixtureAPI) { f.source.CheckSuite.Commit.OID = strings.Repeat("c", 40) }},
		{name: "different path", change: func(f *sourceFixtureAPI) { f.source.File.Path = ".github/workflows/other.yaml" }},
		{name: "different source repository", change: func(f *sourceFixtureAPI) { f.source.File.Repo = "example/repo" }},
		{name: "different source commit", change: func(f *sourceFixtureAPI) {
			f.source.File.URL = strings.ReplaceAll(sourceFile, strings.Repeat("b", 40), head)
		}},
		{name: "source error with plausible partial output", change: func(f *sourceFixtureAPI) {
			f.sourceErr = errors.New("read failed")
		}},
		{name: "source disappears after jobs", change: func(f *sourceFixtureAPI) { f.finalSource = workflowSource{} },
			reason: "final_workflow_source_unverified"},
		{name: "native suite changes after jobs", change: func(f *sourceFixtureAPI) {
			f.final = []byte(strings.ReplaceAll(string(f.run), `"check_suite_id":17`, `"check_suite_id":18`))
		}, reason: "run_changed_during_read"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := sourceOptions()
			f := sourceFixture(t, o)
			if tc.change != nil {
				tc.change(&f)
			}
			got, code := inspect(context.Background(), o, &f, time.Now())
			if tc.change == nil {
				if code != 0 || got.WorkflowSourceURL != sourceFile || f.sourceReads != 2 {
					t.Fatalf("verified source rejected: %+v code=%d reads=%d", got, code, f.sourceReads)
				}
				return
			}
			reason := tc.reason
			if reason == "" {
				reason = "workflow_source_unverified"
			}
			if code != 2 || got.Reason != reason || got.WorkflowSourceURL != "" || got.ElapsedSeconds != nil {
				t.Fatalf("unverified source admitted: %+v code=%d; want %s", got, code, reason)
			}
		})
	}
}
