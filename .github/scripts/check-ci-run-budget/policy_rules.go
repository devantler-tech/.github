package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"unicode"
)

type branchRuleParameters struct {
	Workflows []struct {
		RepositoryID uint64 `json:"repository_id"`
		Path         string `json:"path"`
		Ref          string `json:"ref"`
		SHA          string `json:"sha"`
	} `json:"workflows"`
	Statuses []struct {
		Context       string  `json:"context"`
		IntegrationID *uint64 `json:"integration_id"`
	} `json:"required_status_checks"`
	Strict   *bool `json:"strict_required_status_checks_policy"`
	Scanners []struct {
		Tool              string `json:"tool"`
		AlertsThreshold   string `json:"alerts_threshold"`
		SecurityThreshold string `json:"security_alerts_threshold"`
	} `json:"code_scanning_tools"`
	Severity string `json:"severity"`
}

func validPolicyText(s string) bool {
	return strings.TrimSpace(s) != "" && len(s) <= 512 && !strings.ContainsFunc(s, unicode.IsControl)
}

// validBranchRule checks native identities and the fields needed to identify CI requirements.
func validBranchRule(rule branchRule) bool {
	if rule.RulesetID == 0 || !ruleTypePattern.MatchString(rule.Type) || !validPolicyText(rule.Source) {
		return false
	}
	switch rule.SourceType {
	case "Repository", "Organization", "Enterprise":
	default:
		return false
	}
	var parameters branchRuleParameters
	switch rule.Type {
	case "workflows", "required_status_checks", "code_scanning", "code_quality":
		if err := json.Unmarshal(rule.Parameters, &parameters); err != nil {
			return false
		}
	}
	switch rule.Type {
	case "workflows":
		seen := map[string]bool{}
		for _, workflow := range parameters.Workflows {
			key := fmt.Sprintf("%d:%s:%s:%s", workflow.RepositoryID, workflow.Path, workflow.Ref, workflow.SHA)
			if seen[key] || workflow.RepositoryID == 0 || !workflowPattern.MatchString(workflow.Path) ||
				(workflow.Ref != "" && !validPolicyText(workflow.Ref)) ||
				(workflow.SHA != "" && !shaPattern.MatchString(workflow.SHA)) {
				return false
			}
			seen[key] = true
		}
		return len(parameters.Workflows) > 0
	case "required_status_checks":
		seen := map[string]bool{}
		for _, status := range parameters.Statuses {
			if seen[status.Context] || !validPolicyText(status.Context) ||
				(status.IntegrationID != nil && *status.IntegrationID == 0) {
				return false
			}
			seen[status.Context] = true
		}
		return parameters.Statuses != nil && parameters.Strict != nil
	case "code_scanning":
		seen := map[string]bool{}
		for _, scanner := range parameters.Scanners {
			if seen[scanner.Tool] || !validPolicyText(scanner.Tool) ||
				!validPolicyText(scanner.AlertsThreshold) || !validPolicyText(scanner.SecurityThreshold) {
				return false
			}
			seen[scanner.Tool] = true
		}
		return len(parameters.Scanners) > 0
	case "code_quality":
		return validPolicyText(parameters.Severity)
	}
	// Preserve unfamiliar rules so a downstream consumer has to account for them.
	return true
}

func normalizeClassicPolicy(raw json.RawMessage) (json.RawMessage, error) {
	var classic struct {
		ID       string   `json:"id"`
		Required *bool    `json:"requiresStatusChecks"`
		Strict   *bool    `json:"requiresStrictStatusChecks"`
		Contexts []string `json:"requiredStatusCheckContexts"`
		Checks   []struct {
			Context string          `json:"context"`
			App     json.RawMessage `json:"app"`
		} `json:"requiredStatusChecks"`
		RequiresDeployments *bool    `json:"requiresDeployments"`
		Environments        []string `json:"requiredDeploymentEnvironments"`
	}
	if err := json.Unmarshal(raw, &classic); err != nil ||
		!nodeIDPattern.MatchString(classic.ID) || classic.Required == nil || classic.Strict == nil || classic.RequiresDeployments == nil {
		return nil, fmt.Errorf("invalid classic branch protection")
	}
	if (*classic.Required && (len(classic.Checks) == 0 || len(classic.Checks) != len(classic.Contexts))) ||
		(*classic.RequiresDeployments && len(classic.Environments) == 0) {
		return nil, fmt.Errorf("incomplete classic requirements")
	}
	for _, environment := range classic.Environments {
		if !validPolicyText(environment) {
			return nil, fmt.Errorf("invalid required deployment environment")
		}
	}
	contexts := map[string]bool{}
	for _, context := range classic.Contexts {
		if contexts[context] || !validPolicyText(context) {
			return nil, fmt.Errorf("invalid required status context")
		}
		contexts[context] = true
	}
	for _, check := range classic.Checks {
		if !contexts[check.Context] {
			return nil, fmt.Errorf("classic status check identity mismatch")
		}
		delete(contexts, check.Context)
		if string(check.App) != "null" {
			var app struct {
				ID uint64 `json:"databaseId"`
			}
			if err := json.Unmarshal(check.App, &app); err != nil || app.ID == 0 {
				return nil, fmt.Errorf("invalid classic status integration")
			}
		}
	}
	return canonicalObject(raw)
}
