package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

const policyFixtureRules = `[
  {"ruleset_id":5,"ruleset_source":"example","ruleset_source_type":"Organization","type":"workflows",
   "parameters":{"workflows":[{"repository_id":115,"ref":"refs/heads/main","path":".github/workflows/ci.yaml"}]}},
  {"ruleset_id":6,"ruleset_source":"example","ruleset_source_type":"Organization","type":"required_status_checks",
   "parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"CI - Required Checks","integration_id":15368}]}},
  {"ruleset_id":7,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_scanning",
   "parameters":{"code_scanning_tools":[{"tool":"CodeQL","alerts_threshold":"all","security_alerts_threshold":"all"}]}},
  {"ruleset_id":8,"ruleset_source":"example","ruleset_source_type":"Organization","type":"code_quality","parameters":{"severity":"all"}},
  {"ruleset_id":9,"ruleset_source":"example","ruleset_source_type":"Organization","type":"future_gate","parameters":{"target":15007200127383541}}
]`

const policyFixtureClassic = `{"id":"BPR_example","requiresStatusChecks":true,"requiresStrictStatusChecks":false,
 "requiredStatusCheckContexts":["Required legacy"],"requiredStatusChecks":[{"context":"Required legacy","app":{"databaseId":123}}],
 "requiresDeployments":true,"requiredDeploymentEnvironments":["staging"]}`

type policyFixtureAPI struct {
	first, final  policyRepository
	pages         []string
	failedPage    int
	pageReads     int
	pageNumber    int
	refReads      int
	finalRefError bool
}

func policyFixture(o policyOptions) policyFixtureAPI {
	repo := policyRepository{Name: o.repository, ID: 1234}
	repo.Ref.Name = o.branch
	repo.Ref.Prefix = "refs/heads/"
	repo.Ref.Target.OID = o.baseSHA
	repo.Ref.Classic = json.RawMessage(policyFixtureClassic)
	return policyFixtureAPI{
		first: repo, final: repo,
		pages: []string{policyFixtureRules, "[]", policyFixtureRules, "[]"},
	}
}

func (f *policyFixtureAPI) readPolicyRepository(_ context.Context, _ policyOptions) (policyRepository, error) {
	f.refReads++
	if f.refReads == 1 {
		return f.first, nil
	}
	if f.finalRefError {
		return f.final, errors.New("fixture partial source before failure")
	}
	return f.final, nil
}

func (f *policyFixtureAPI) read(_ context.Context, path string) ([]byte, error) {
	const prefix = "repos/example/repo/rules/branches/release%2Fstable?per_page=100&page="
	f.pageNumber++
	if path != fmt.Sprintf("%s%d", prefix, f.pageNumber) || f.pageReads == len(f.pages) {
		return nil, errors.New("unexpected fixture route or extra page")
	}
	data := []byte(f.pages[f.pageReads])
	f.pageReads++
	if string(data) == "[]" {
		f.pageNumber = 0
	}
	if f.pageReads == f.failedPage {
		return data, errors.New("fixture plausible page before failure")
	}
	return data, nil
}

func TestPolicyObservesRulesAndClassicWithoutATimingVerdict(t *testing.T) {
	o := policyOptions{repository: "example/repo", branch: "release/stable", baseSHA: head}
	f := policyFixture(o)
	args := []string{"policy", "--repository", o.repository, "--base-branch", o.branch, "--base-sha", o.baseSHA}
	var out bytes.Buffer
	if code := execute(args, &out, &f, time.Time{}); code != 0 {
		t.Fatalf("unexpected exit %d: %s", code, &out)
	}
	var got policyReceipt
	if err := json.Unmarshal(out.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.State != "observed" || got.Scope != "branch_policy_snapshot" || got.Policy == nil ||
		got.Policy.RepositoryID != 1234 || len(got.Policy.Rules) != 5 || f.refReads != 2 || f.pageReads != 4 ||
		len(got.Fingerprint) != 64 || got.BaseSHA != head || got.BaseBranch != o.branch {
		t.Fatalf("incomplete policy: %+v", got)
	}
	for _, field := range []string{"15007200127383541", "future_gate", "CodeQL", "15368", "Required legacy", "115", "staging"} {
		if !bytes.Contains(out.Bytes(), []byte(field)) {
			t.Errorf("missing %q in receipt: %s", field, &out)
		}
	}
	if bytes.Contains(out.Bytes(), []byte("within_budget")) || bytes.Contains(out.Bytes(), []byte("elapsed_seconds")) {
		t.Fatalf("policy alone supplied a timing verdict: %s", &out)
	}
}

func TestPolicyRejectsUnboundIncompleteAndChangingEvidence(t *testing.T) {
	o := policyOptions{repository: "example/repo", branch: "release/stable", baseSHA: head}
	for _, tc := range []struct {
		name   string
		change func(*policyFixtureAPI)
		reason string
	}{
		{"wrong base", func(f *policyFixtureAPI) { f.first.Ref.Target.OID = strings.Repeat("b", 40) }, "base_identity_or_classic_policy_unverified"},
		{"wrong repo", func(f *policyFixtureAPI) { f.first.Name = "example/other" }, "base_identity_or_classic_policy_unverified"},
		{"missing classic field", func(f *policyFixtureAPI) { f.first.Ref.Classic = nil }, "base_identity_or_classic_policy_unverified"},
		{"missing classic app identity", func(f *policyFixtureAPI) {
			f.first.Ref.Classic = json.RawMessage(strings.ReplaceAll(policyFixtureClassic, `,"app":{"databaseId":123}`, ""))
		}, "base_identity_or_classic_policy_unverified"},
		{"branches change", func(f *policyFixtureAPI) { f.final.Ref.Target.OID = strings.Repeat("b", 40) }, "base_or_classic_policy_changed"},
		{"classic changes", func(f *policyFixtureAPI) { f.final.Ref.Classic = json.RawMessage("null") }, "base_or_classic_policy_changed"},
		{"plausible final branch before failure", func(f *policyFixtureAPI) { f.finalRefError = true }, "base_or_classic_policy_changed"},
		{"rule thresholds change", func(f *policyFixtureAPI) {
			f.pages[2] = strings.ReplaceAll(policyFixtureRules, `"severity":"all"`, `"severity":"errors"`)
		}, "branch_rules_changed"},
		{"missing status context", func(f *policyFixtureAPI) {
			f.pages[0] = strings.ReplaceAll(policyFixtureRules, `"context":"CI - Required Checks",`, "")
		}, "branch_rules_unverified"},
		{"missing workflow source", func(f *policyFixtureAPI) {
			f.pages[0] = strings.ReplaceAll(policyFixtureRules, `"repository_id":115,`, "")
		}, "branch_rules_unverified"},
		{"duplicate ruleset and type", func(f *policyFixtureAPI) {
			f.pages[0] = strings.ReplaceAll(policyFixtureRules, `"ruleset_id":8`, `"ruleset_id":7`)
			f.pages[0] = strings.ReplaceAll(f.pages[0], `"type":"code_quality","parameters":{"severity":"all"}`,
				`"type":"code_scanning","parameters":{"code_scanning_tools":[{"tool":"Other","alerts_threshold":"all","security_alerts_threshold":"all"}]}`)
		}, "branch_rules_unverified"},
		{"missing terminal array", func(f *policyFixtureAPI) { f.pages[1] = "null" }, "branch_rules_unverified"},
		{"final page command failure", func(f *policyFixtureAPI) { f.failedPage = 4 }, "final_branch_rules_unverified"},
		{"short nonterminal page", func(f *policyFixtureAPI) { f.pages[1] = policyFixtureRules }, "branch_rules_unverified"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := policyFixture(o)
			tc.change(&f)
			got, code := inspectPolicy(context.Background(), o, &f)
			if code != 2 || got.Reason != tc.reason || got.Policy != nil || got.Fingerprint != "" {
				t.Fatalf("invalid evidence admitted: %+v code=%d; want %s", got, code, tc.reason)
			}
		})
	}
}

func TestPolicyConfirmsMultiplePagesAndNormalizesRuleOrder(t *testing.T) {
	o := policyOptions{repository: "example/repo", branch: "release/stable", baseSHA: head}
	f := policyFixture(o)
	f.first.Ref.Classic, f.final.Ref.Classic = json.RawMessage("null"), json.RawMessage("null")
	rows := make([]string, 100)
	for i := range rows {
		rows[i] = fmt.Sprintf(`{"ruleset_id":%d,"ruleset_source":"example","ruleset_source_type":"Organization","type":"creation"}`, 100+i)
	}
	first := "[" + strings.Join(rows, ",") + "]"
	rows[0], rows[99] = rows[99], rows[0]
	final := "[" + strings.Join(rows, ",") + "]"
	f.pages = []string{first, policyFixtureRules, "[]", final, policyFixtureRules, "[]"}
	got, code := inspectPolicy(context.Background(), o, &f)
	if code != 0 || got.Policy == nil || len(got.Policy.Rules) != 105 || f.pageReads != 6 {
		t.Fatalf("complete pages were rejected: %+v code=%d reads=%d", got, code, f.pageReads)
	}
}

func TestPolicyRejectsUnsafeBaseBeforeReading(t *testing.T) {
	o := policyOptions{repository: "example/repo", branch: "release/../main", baseSHA: head}
	f := policyFixture(o)
	got, code := inspectPolicy(context.Background(), o, &f)
	if code != 2 || got.Reason != "invalid_arguments" || f.refReads != 0 || f.pageReads != 0 {
		t.Fatalf("unsafe ref made a request: %+v", got)
	}
}
