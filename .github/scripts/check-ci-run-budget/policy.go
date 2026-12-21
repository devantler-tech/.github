// Package main reads the policy that defines CI feedback budgets.
package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"net/url"
	"regexp"
	"sort"
	"strings"
	"time"
)

const branchPolicyQuery = `query($owner: String!, $name: String!, $ref: String!) {
  repository(owner: $owner, name: $name) {
    nameWithOwner
    databaseId
    ref(qualifiedName: $ref) {
      name
      prefix
      target { oid }
      branchProtectionRule {
        id
        requiresStatusChecks
        requiresStrictStatusChecks
        requiredStatusCheckContexts
        requiredStatusChecks { context app { databaseId } }
        requiresDeployments
        requiredDeploymentEnvironments
      }
    }
  }
}`

var baseBranchPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_./-]{0,254}$`)
var ruleTypePattern = regexp.MustCompile(`^[a-z][a-z0-9_]{0,79}$`)

type policyOptions struct {
	repository, branch, baseSHA string
}

type policyReceipt struct {
	Schema      int           `json:"schema"`
	State       string        `json:"state"`
	Scope       string        `json:"scope"`
	Reason      string        `json:"reason"`
	Repository  string        `json:"repository,omitempty"`
	BaseBranch  string        `json:"base_branch,omitempty"`
	BaseSHA     string        `json:"base_sha,omitempty"`
	Fingerprint string        `json:"policy_sha256,omitempty"`
	Policy      *branchPolicy `json:"policy,omitempty"`
}

type branchPolicy struct {
	RepositoryID uint64          `json:"repository_id"`
	Rules        []branchRule    `json:"rulesets"`
	Classic      json.RawMessage `json:"classic"`
}

type branchRule struct {
	RulesetID  uint64          `json:"ruleset_id"`
	Source     string          `json:"ruleset_source"`
	SourceType string          `json:"ruleset_source_type"`
	Type       string          `json:"type"`
	Parameters json.RawMessage `json:"parameters,omitempty"`
}

type baseRef struct {
	Name   string `json:"name"`
	Prefix string `json:"prefix"`
	Target struct {
		OID string `json:"oid"`
	} `json:"target"`
	Classic json.RawMessage `json:"branchProtectionRule"`
}

type policyRepository struct {
	Name string  `json:"nameWithOwner"`
	ID   uint64  `json:"databaseId"`
	Ref  baseRef `json:"ref"`
}

type policyRefReader interface {
	readPolicyRepository(context.Context, policyOptions) (policyRepository, error)
}

func (o policyOptions) valid() bool {
	if !validRepository(o.repository) || !shaPattern.MatchString(o.baseSHA) ||
		!baseBranchPattern.MatchString(o.branch) || strings.Contains(o.branch, "..") || strings.HasSuffix(o.branch, ".") {
		return false
	}
	for _, part := range strings.Split(o.branch, "/") {
		if part == "" || strings.HasPrefix(part, ".") || strings.HasSuffix(part, ".lock") {
			return false
		}
	}
	return true
}

func (a commandAPI) readPolicyRepository(ctx context.Context, o policyOptions) (policyRepository, error) {
	owner, name, _ := strings.Cut(o.repository, "/")
	var data struct {
		Repository policyRepository `json:"repository"`
	}
	err := a.readGraphQL(ctx, &data, branchPolicyQuery, "owner="+owner, "name="+name, "ref=refs/heads/"+o.branch)
	return data.Repository, err
}

// canonicalObject orders object keys without changing numbers or array order.
func canonicalObject(raw json.RawMessage) (json.RawMessage, error) {
	var object map[string]any
	decoder := json.NewDecoder(bytes.NewReader(raw))
	decoder.UseNumber()
	if err := decoder.Decode(&object); err != nil || object == nil {
		return nil, fmt.Errorf("invalid native policy object")
	}
	return json.Marshal(object)
}

func normalizeBasePolicy(repo policyRepository, o policyOptions) (policyRepository, bool) {
	if repo.ID == 0 || repo.Name != o.repository || repo.Ref.Name != o.branch ||
		repo.Ref.Prefix != "refs/heads/" || repo.Ref.Target.OID != o.baseSHA {
		return repo, false
	}
	if string(repo.Ref.Classic) == "null" {
		return repo, true
	}
	classic, err := normalizeClassicPolicy(repo.Ref.Classic)
	repo.Ref.Classic = classic
	return repo, err == nil
}

// readBranchRules explicitly confirms the last page and refuses duplicate rule identities.
func readBranchRules(ctx context.Context, api reader, o policyOptions) ([]branchRule, error) {
	const pageSize = 100
	var lastLength = pageSize
	rules := []branchRule{}
	identities := map[string]bool{}
	for page := 1; page <= 20; page++ {
		path := fmt.Sprintf("repos/%s/rules/branches/%s?per_page=%d&page=%d", o.repository, url.PathEscape(o.branch), pageSize, page)
		var rows []branchRule
		if err := readJSON(ctx, api, path, &rows); err != nil || rows == nil || len(rows) > pageSize {
			return nil, fmt.Errorf("invalid branch rules page")
		}
		if len(rows) == 0 {
			sort.Slice(rules, func(i, j int) bool {
				if rules[i].RulesetID == rules[j].RulesetID {
					return rules[i].Type < rules[j].Type
				}
				return rules[i].RulesetID < rules[j].RulesetID
			})
			return rules, nil
		}
		if lastLength < pageSize {
			return nil, fmt.Errorf("incomplete branch rules page")
		}
		lastLength = len(rows)
		for _, row := range rows {
			identity := fmt.Sprintf("%d:%s", row.RulesetID, row.Type)
			if identities[identity] || !validBranchRule(row) {
				return nil, fmt.Errorf("invalid or duplicate branch rule")
			}
			identities[identity] = true
			if len(row.Parameters) != 0 && string(row.Parameters) != "null" {
				var err error
				row.Parameters, err = canonicalObject(row.Parameters)
				if err != nil {
					return nil, err
				}
			} else {
				row.Parameters = nil
			}
			rules = append(rules, row)
		}
	}
	return nil, fmt.Errorf("branch rules pagination limit exceeded")
}

func inspectPolicy(ctx context.Context, o policyOptions, api reader) (policyReceipt, int) {
	result := policyReceipt{Schema: 1, State: "unknown", Scope: "branch_policy_snapshot", Reason: "invalid_arguments"}
	if !o.valid() {
		return result, 2
	}
	result.Repository, result.BaseBranch, result.BaseSHA = o.repository, o.branch, o.baseSHA
	unknown := func(reason string) (policyReceipt, int) { result.Reason = reason; return result, 2 }
	refAPI, supported := api.(policyRefReader)
	if !supported {
		return unknown("branch_metadata_unavailable")
	}
	base, err := refAPI.readPolicyRepository(ctx, o)
	base, valid := normalizeBasePolicy(base, o)
	if err != nil || !valid {
		return unknown("base_identity_or_classic_policy_unverified")
	}
	rules, err := readBranchRules(ctx, api, o)
	if err != nil {
		return unknown("branch_rules_unverified")
	}
	finalRules, err := readBranchRules(ctx, api, o)
	if err != nil {
		return unknown("final_branch_rules_unverified")
	}
	final, err := refAPI.readPolicyRepository(ctx, o)
	final, valid = normalizeBasePolicy(final, o)
	if err != nil || !valid || base.ID != final.ID || !bytes.Equal(base.Ref.Classic, final.Ref.Classic) {
		return unknown("base_or_classic_policy_changed")
	}
	policy := branchPolicy{RepositoryID: base.ID, Rules: rules, Classic: base.Ref.Classic}
	finalPolicy := branchPolicy{RepositoryID: final.ID, Rules: finalRules, Classic: final.Ref.Classic}
	encoded, err := json.Marshal(policy)
	finalEncoded, finalErr := json.Marshal(finalPolicy)
	if err != nil || finalErr != nil || !bytes.Equal(encoded, finalEncoded) {
		return unknown("branch_rules_changed")
	}
	result.State = "observed"
	result.Reason = "stable_branch_policy"
	result.Fingerprint = fmt.Sprintf("%x", sha256.Sum256(encoded))
	result.Policy = &policy
	return result, 0
}

func executePolicy(args []string, out io.Writer, api reader) int {
	flags := flag.NewFlagSet("check-ci-run-budget policy", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	var o policyOptions
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.branch, "base-branch", "", "")
	flags.StringVar(&o.baseSHA, "base-sha", "", "")
	result := policyReceipt{Schema: 1, State: "unknown", Scope: "branch_policy_snapshot", Reason: "invalid_arguments"}
	code := 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspectPolicy(ctx, o, api)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}
