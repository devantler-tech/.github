// Package main shares the steps that every budget check command takes.
package main

import (
	"context"
	"encoding/json"
	"flag"
	"io"
	"time"
)

// runCommand parses one read-only command and writes exactly one receipt.
// Arguments that do not parse print the refused receipt without any reads.
func runCommand[Receipt any](flags *flag.FlagSet, args []string, out io.Writer, refused Receipt,
	inspect func(context.Context) (Receipt, int)) int {
	flags.SetOutput(io.Discard)
	result, code := refused, 2
	if err := flags.Parse(args); err == nil && flags.NArg() == 0 {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		result, code = inspect(ctx)
	}
	if err := json.NewEncoder(out).Encode(result); err != nil {
		return 2
	}
	return code
}

// bindFlags registers the flags that name one pull request and its base.
func (o *statusOptions) bindFlags(flags *flag.FlagSet) {
	flags.StringVar(&o.repository, "repository", "", "")
	flags.StringVar(&o.head, "head-sha", "", "")
	flags.StringVar(&o.branch, "base-branch", "", "")
	flags.StringVar(&o.baseSHA, "base-sha", "", "")
	flags.Uint64Var(&o.pullRequest, "pull-request", 0, "")
}

func (o statusOptions) valid() bool {
	return o.policyOptions.valid() && shaPattern.MatchString(o.head) && o.pullRequest != 0
}

// pullRequestReceipt holds the leading fields of every pull request receipt.
type pullRequestReceipt struct {
	Schema      int    `json:"schema"`
	State       string `json:"state"`
	Scope       string `json:"scope"`
	Reason      string `json:"reason"`
	Repository  string `json:"repository,omitempty"`
	PullRequest uint64 `json:"pull_request,omitempty"`
	Head        string `json:"head_sha,omitempty"`
	BaseBranch  string `json:"base_branch,omitempty"`
	BaseSHA     string `json:"base_sha,omitempty"`
	Fingerprint string `json:"policy_sha256,omitempty"`
}

func refusedPullRequestReceipt(scope string) pullRequestReceipt {
	return pullRequestReceipt{Schema: 1, State: "unknown", Scope: scope, Reason: "invalid_arguments"}
}

// observePolicy names the pull request in the receipt and reads its branch policy.
// Without a policy the receipt keeps the reason and the caller must stop.
func (r *pullRequestReceipt) observePolicy(ctx context.Context, api reader, o statusOptions) (policyReceipt, bool) {
	if !o.valid() {
		return policyReceipt{}, false
	}
	r.Repository, r.PullRequest, r.Head = o.repository, o.pullRequest, o.head
	r.BaseBranch, r.BaseSHA = o.branch, o.baseSHA
	policy, code := inspectPolicy(ctx, o.policyOptions, api)
	if code != 0 {
		r.Reason = "branch_policy_unverified"
		return policyReceipt{}, false
	}
	return policy, true
}
