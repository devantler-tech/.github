package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"
)

const managedBase = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const managedURL = "https://api.github.com/repos/example/repo/actions/workflows/123"

func managedFixtureOptions(service string) options {
	o := fixtureOptions()
	o.event = "dynamic"
	o.workflowURL = managedURL
	o.managed = &managedSubject{service: service, pullRequest: 71, baseBranch: "main", baseSHA: managedBase}
	o.workflow = o.managed.workflowPath()
	return o
}

type managedFixtureAPI struct {
	fixtureAPI
	workflow, suite, pr []byte
	finalPR             []byte
	prReads             int
	failSuite           bool
}

func (f *managedFixtureAPI) read(ctx context.Context, path string) ([]byte, error) {
	switch path {
	case "repos/example/repo/actions/workflows/123":
		return f.workflow, nil
	case "repos/example/repo/check-suites/17":
		if f.failSuite {
			return f.suite, errors.New("fixture returned partial check suite data")
		}
		return f.suite, nil
	case "repos/example/repo/pulls/71":
		f.prReads++
		if f.prReads > 1 && f.finalPR != nil {
			return f.finalPR, nil
		}
		return f.pr, nil
	default:
		return f.fixtureAPI.read(ctx, path)
	}
}

func managedFixture(t *testing.T, o options, seconds int) managedFixtureAPI {
	t.Helper()
	api := managedFixtureAPI{fixtureAPI: fixture(seconds)}
	api.run = change(t, api.run, func(v map[string]any) {
		v["workflow_url"] = managedURL
		v["workflow_id"] = 123
		v["check_suite_id"] = 17
		v["head_branch"] = "refs/pull/71/head"
		v["path"] = o.workflow
		v["event"] = "dynamic"
		v["repository"] = map[string]any{"id": 101, "full_name": o.repository}
	})
	api.workflow = []byte(`{"id":123,"path":"` + o.workflow + `","state":"active","url":"` + managedURL + `"}`)
	api.suite = []byte(`{"id":17,"head_sha":"` + head + `","head_branch":"refs/pull/71/head","status":"completed",` +
		`"conclusion":"success","app":{"id":15368,"slug":"github-actions"},"repository":{"id":101,"full_name":"example/repo"}}`)
	api.pr = []byte(`{"number":71,"state":"open","head":{"sha":"` + head + `"},"base":{"ref":"main","sha":"` + managedBase +
		`","repo":{"id":101,"full_name":"example/repo"}}}`)
	return api
}

func TestManagedAnalysisUsesNativeJobClock(t *testing.T) {
	for _, tc := range []struct {
		service, state string
		seconds, code  int
	}{
		{"code-quality", "within_budget", 899, 0},
		{"code-scanning", "over_budget", 900, 1},
	} {
		t.Run(tc.service, func(t *testing.T) {
			o := managedFixtureOptions(tc.service)
			api := managedFixture(t, o, tc.seconds)
			args := []string{"managed", "--service", tc.service, "--repository", o.repository, "--head-sha", head,
				"--pull-request", "71", "--base-branch", "main", "--base-sha", managedBase, "--run-id", "42",
				"--attempt", "1", "--workflow-url", managedURL}
			var out bytes.Buffer
			code := execute(args, &out, &api, time.Now())
			var got receipt
			if err := json.Unmarshal(out.Bytes(), &got); err != nil {
				t.Fatal(err)
			}
			if code != tc.code || got.State != tc.state || got.Scope != "single_managed_analysis_run" ||
				got.ManagedService != tc.service || got.PullRequest != 71 || got.BaseBranch != "main" ||
				got.BaseSHA != managedBase || api.prReads != 2 || got.WorkflowURL != managedURL ||
				got.ElapsedSeconds == nil || *got.ElapsedSeconds != float64(tc.seconds) {
				t.Fatalf("unexpected managed receipt: %+v code=%d PR reads=%d", got, code, api.prReads)
			}
		})
	}
}

func TestManagedAnalysisRejectsUnboundEvidence(t *testing.T) {
	for _, tc := range []struct {
		name, reason string
		adjust       func(*managedFixtureAPI)
	}{
		{"ordinary PR event", "run_identity_or_state_mismatch", func(f *managedFixtureAPI) {
			f.run = []byte(strings.ReplaceAll(string(f.run), `"dynamic"`, `"pull_request"`))
		}},
		{"scheduled or wrong PR ref", "managed_analysis_identity_unverified", func(f *managedFixtureAPI) {
			f.run = []byte(strings.ReplaceAll(string(f.run), "refs/pull/71/head", "main"))
		}},
		{"other service in workflow catalog", "managed_analysis_identity_unverified", func(f *managedFixtureAPI) {
			f.workflow = []byte(strings.ReplaceAll(string(f.workflow), "code-quality", "code-scanning"))
		}},
		{"wrong check publisher", "managed_analysis_identity_unverified", func(f *managedFixtureAPI) {
			f.suite = []byte(strings.ReplaceAll(string(f.suite), "15368", "27121"))
		}},
		{"partial plausible suite", "managed_analysis_identity_unverified", func(f *managedFixtureAPI) {
			f.failSuite = true
		}},
		{"stale PR base", "managed_analysis_identity_unverified", func(f *managedFixtureAPI) {
			f.pr = []byte(strings.ReplaceAll(string(f.pr), managedBase, head))
		}},
		{"PR retargeted late", "managed_analysis_identity_changed", func(f *managedFixtureAPI) {
			f.finalPR = []byte(strings.ReplaceAll(string(f.pr), `"ref":"main"`, `"ref":"next"`))
		}},
		{"PR closed late", "managed_analysis_identity_changed", func(f *managedFixtureAPI) {
			f.finalPR = []byte(strings.ReplaceAll(string(f.pr), `"open"`, `"closed"`))
		}},
		{"head superseded", "managed_analysis_identity_changed", func(f *managedFixtureAPI) {
			f.finalPR = []byte(strings.ReplaceAll(string(f.pr), head, strings.Repeat("c", 40)))
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := managedFixtureOptions("code-quality")
			api := managedFixture(t, o, 899)
			tc.adjust(&api)
			got, code := inspect(context.Background(), o, &api, time.Now())
			if code != 2 || got.Reason != tc.reason || got.ElapsedSeconds != nil || got.WorkflowURL != "" || got.ManagedService != "" {
				t.Fatalf("unbound managed run admitted: %+v code=%d; want %s", got, code, tc.reason)
			}
		})
	}
}

func TestFailedManagedAnalysisRevalidatesItsEvidence(t *testing.T) {
	for _, tc := range []struct {
		name, state, reason string
		code                int
		change              func(*managedFixtureAPI)
	}{
		{"stable", "ci_failed", "workflow_did_not_succeed", 1, nil},
		{"attempt changed", "unknown", "run_changed_during_read", 2, func(f *managedFixtureAPI) {
			f.final = bytes.Replace(f.run, []byte(`"run_attempt":1`), []byte(`"run_attempt":2`), 1)
		}},
		{"head moved", "unknown", "managed_analysis_identity_changed", 2, func(f *managedFixtureAPI) {
			f.finalPR = bytes.Replace(f.pr, []byte(head), []byte(strings.Repeat("c", 40)), 1)
		}},
		{"retargeted", "unknown", "managed_analysis_identity_changed", 2, func(f *managedFixtureAPI) {
			f.finalPR = bytes.Replace(f.pr, []byte(`"ref":"main"`), []byte(`"ref":"next"`), 1)
		}},
		{"closed", "unknown", "managed_analysis_identity_changed", 2, func(f *managedFixtureAPI) {
			f.finalPR = bytes.Replace(f.pr, []byte(`"state":"open"`), []byte(`"state":"closed"`), 1)
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := managedFixtureOptions("code-quality")
			api := managedFixture(t, o, 0)
			api.run = bytes.Replace(api.run, []byte(`"conclusion":"success"`), []byte(`"conclusion":"failure"`), 1)
			api.suite = bytes.Replace(api.suite, []byte(`"conclusion":"success"`), []byte(`"conclusion":"failure"`), 1)
			api.page = nil // Failure receipts make no claim about elapsed time or jobs.
			if tc.change != nil {
				tc.change(&api)
			}
			got, code := inspect(t.Context(), o, &api, time.Now())
			if code != tc.code || got.State != tc.state || got.Reason != tc.reason || got.ElapsedSeconds != nil || api.reads != 2 {
				t.Fatalf("got %+v code=%d run reads=%d; want %s/%s code=%d", got, code, api.reads, tc.state, tc.reason, tc.code)
			}
			if tc.name == "stable" && api.prReads != 2 {
				t.Fatalf("failed analysis did not confirm the PR identity: %d reads", api.prReads)
			}
		})
	}
}

func TestManagedAnalysisRequiresTheNativeWorkflowAndCurrentPRArguments(t *testing.T) {
	for _, tc := range []struct {
		name   string
		adjust func(*options)
	}{
		{"absent workflow URL", func(o *options) { o.workflowURL = "" }},
		{"ruleset workflow URL", func(o *options) {
			o.workflowURL = strings.ReplaceAll(o.workflowURL, "/workflows/", "/required_workflows/")
		}},
		{"unknown service", func(o *options) { o.managed.service = "other" }},
		{"absent PR number", func(o *options) { o.managed.pullRequest = 0 }},
		{"absent base revision", func(o *options) { o.managed.baseSHA = "" }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			o := managedFixtureOptions("code-quality")
			api := managedFixture(t, o, 899)
			tc.adjust(&o)
			got, code := inspect(context.Background(), o, &api, time.Now())
			if code != 2 || got.Reason != "invalid_arguments" || api.reads != 0 {
				t.Fatalf("invalid managed invocation was admitted: %+v code=%d", got, code)
			}
		})
	}
}
