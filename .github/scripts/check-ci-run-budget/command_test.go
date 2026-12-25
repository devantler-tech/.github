package main

import (
	"bytes"
	"slices"
	"testing"
	"time"
)

// TestPullRequestCommandsShareArgumentRulesAndSubject holds the commands that share
// one option parser and receipt header to exact output for refused and accepted arguments.
func TestPullRequestCommandsShareArgumentRulesAndSubject(t *testing.T) {
	valid := []string{"--repository", "example/repo", "--head-sha", head, "--base-branch", "main", "--base-sha", managedBase, "--pull-request", "71"}
	budget := `,"budget_seconds":900,"elapsed_seconds":null`
	for _, tc := range []struct {
		name, scope, ending string
		command             []string
	}{
		{"statuses", "pull_request_required_statuses", "", []string{"statuses"}},
		{"pull-request", "pull_request_ci_feedback", budget, []string{"pull-request"}},
		{"merge-group", "merge_group_ci_feedback", budget, []string{"merge-group", "--pr-head-sha", groupPRHead}},
	} {
		start := `{"schema":1,"state":"unknown","scope":"` + tc.scope + `","reason":"`
		refused := start + `invalid_arguments"` + tc.ending + "}\n"
		// The offline reader has no branch metadata, so accepted arguments stop there.
		accepted := start + `branch_policy_unverified","repository":"example/repo","pull_request":71,"head_sha":"` + head +
			`","base_branch":"main","base_sha":"` + managedBase + `"` + tc.ending + "}\n"
		for name, args := range map[string][]string{
			"complete":           valid,
			"trailing argument":  append(slices.Clone(valid), "extra"),
			"unknown flag":       append(slices.Clone(valid), "--extra"),
			"no pull request":    valid[:8],
			"malformed head":     append(slices.Clone(valid), "--head-sha", "main"),
			"malformed base SHA": append(slices.Clone(valid), "--base-sha", "main"),
		} {
			t.Run(tc.name+" "+name, func(t *testing.T) {
				want := refused
				if name == "complete" {
					want = accepted
				}
				f := fixture(899)
				var out bytes.Buffer
				code := execute(append(slices.Clone(tc.command), args...), &out, &f, time.Now())
				if code != 2 || out.String() != want || f.reads != 0 {
					t.Fatalf("got %s code=%d reads=%d; want %s", out.String(), code, f.reads, want)
				}
			})
		}
	}
}
