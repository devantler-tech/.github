// Package main recognizes workflows whose own conditions skip every merge group job.
package main

import (
	"context"
	"encoding/base64"
	"errors"
	"regexp"
	"slices"
	"strings"
)

// reviewedSkipConditions names the one job condition per workflow that was reviewed
// to skip merge groups. A changed condition must be reviewed again before its skip
// counts. Other edits to the workflow need no new review.
var reviewedSkipConditions = map[string]string{
	".github/workflows/dependency-review.yaml": "(github.event_name == 'pull_request' || github.event_name == 'pull_request_target') && " +
		"!(startsWith(github.head_ref, 'release-please--') && github.event.pull_request.head.repo.full_name == github.repository)",
	".github/workflows/validate-go-project.yaml": "(inputs.working-directory != '' || github.repository != 'devantler-tech/.github') && " +
		"github.event_name != 'merge_group'",
}

// reviewedMergeGroupSkip reads the workflow at the immutable commit that ran and
// admits its skip only when the reviewed condition stands in front of every job.
func reviewedMergeGroupSkip(ctx context.Context, api reader, repository, path, revision string) bool {
	condition, known := reviewedSkipConditions[path]
	if !known || repository != "devantler-tech/.github" || !shaPattern.MatchString(revision) {
		return false
	}
	var file struct {
		Type     string `json:"type"`
		Path     string `json:"path"`
		Encoding string `json:"encoding"`
		Content  string `json:"content"`
	}
	route := "repos/" + repository + "/contents/" + path + "?ref=" + revision
	if readJSON(ctx, api, route, &file) != nil || file.Type != "file" || file.Path != path || file.Encoding != "base64" {
		return false
	}
	text, err := base64.StdEncoding.DecodeString(strings.ReplaceAll(file.Content, "\n", ""))
	return err == nil && everyJobSkips(string(text), condition)
}

type jobGate struct {
	condition string
	needs     []string
}

// everyJobSkips reports whether each job carries the condition itself or waits for a
// job that does. A job outside that chain could have run, so its skip proves nothing.
func everyJobSkips(workflow, condition string) bool {
	gates, err := readJobGates(workflow)
	if err != nil {
		return false
	}
	gated := map[string]bool{}
	for changed := true; changed; {
		changed = false
		for name, gate := range gates {
			if !gated[name] && (gate.condition == condition ||
				slices.ContainsFunc(gate.needs, func(need string) bool { return gated[need] })) {
				gated[name], changed = true, true
			}
		}
	}
	return len(gates) != 0 && len(gated) == len(gates)
}

var (
	jobNamePattern     = regexp.MustCompile(`^  ([A-Za-z_][A-Za-z0-9_-]*):$`)
	jobPropertyPattern = regexp.MustCompile(`^    ([a-z][a-z-]*):(?: (.*))?$`)
	jobReference       = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_-]*$`)
	errJobGates        = errors.New("unsupported workflow layout")
)

// readJobGates reads the conditions and dependencies of a workflow's jobs. It accepts
// only the plain layout that the catalogue's formatter writes and refuses anything
// else, because a misread condition could admit a check that never ran.
func readJobGates(workflow string) (map[string]jobGate, error) {
	gates := map[string]jobGate{}
	lines := strings.Split(workflow, "\n")
	inJobs, seenJobs, current := false, false, ""
	properties := map[string]bool{}
	for i := 0; i < len(lines); i++ {
		line := lines[i]
		content := strings.TrimLeft(line, " ")
		indent := len(line) - len(content)
		if strings.HasPrefix(content, "\t") || strings.HasSuffix(line, "\r") {
			return nil, errJobGates
		}
		if content == "" || strings.HasPrefix(content, "#") {
			continue
		}
		if indent == 0 {
			inJobs = line == "jobs:"
			if (inJobs && seenJobs) || (!inJobs && strings.Contains(strings.SplitN(line, ":", 2)[0], "jobs")) {
				return nil, errJobGates
			}
			seenJobs, current = seenJobs || inJobs, ""
			continue
		}
		if !inJobs || indent > 4 {
			continue
		}
		if name := jobNamePattern.FindStringSubmatch(line); name != nil {
			if _, repeated := gates[name[1]]; repeated {
				return nil, errJobGates
			}
			current, properties = name[1], map[string]bool{}
			gates[current] = jobGate{}
			continue
		}
		property := jobPropertyPattern.FindStringSubmatch(line)
		if property == nil || current == "" || properties[property[1]] {
			return nil, errJobGates
		}
		properties[property[1]] = true
		if property[1] != "if" && property[1] != "needs" {
			continue
		}
		var nested []string
		for i+1 < len(lines) && (strings.TrimSpace(lines[i+1]) == "" || strings.HasPrefix(lines[i+1], "     ")) {
			i++
			if value := strings.TrimSpace(lines[i]); value != "" {
				nested = append(nested, value)
			}
		}
		gate := gates[current]
		var err error
		if property[1] == "if" {
			gate.condition, err = readCondition(property[2], nested)
		} else {
			gate.needs, err = readNeeds(property[2], nested)
		}
		if err != nil {
			return nil, err
		}
		gates[current] = gate
	}
	if len(gates) == 0 {
		return nil, errJobGates
	}
	return gates, nil
}

func readCondition(value string, nested []string) (string, error) {
	// These blocks keep their last newline. After an expression in ${{ }} that newline
	// makes the condition a text, which GitHub always reads as true.
	keepsNewline := value == ">" || value == "|"
	switch value {
	case ">", ">-", "|", "|-":
		value = strings.Join(nested, " ")
	default:
		// A plain scalar must stay on its line and carry no YAML syntax of its own.
		if value == "" || len(nested) != 0 || strings.ContainsAny(value[:1], `"'&*!|>%@[{`) || strings.Contains(value, " #") {
			return "", errJobGates
		}
	}
	value = strings.Join(strings.Fields(value), " ")
	if inner, opened := strings.CutPrefix(value, "${{ "); opened {
		inner, closed := strings.CutSuffix(inner, " }}")
		if keepsNewline || !closed || strings.Contains(inner, "${{") || strings.Contains(inner, "}}") {
			return "", errJobGates
		}
		value = inner
	}
	if value == "" {
		return "", errJobGates
	}
	return value, nil
}

func readNeeds(value string, nested []string) ([]string, error) {
	// The formatter wraps a long bracketed list over several lines.
	if value == "" && len(nested) != 0 && strings.HasPrefix(nested[0], "[") {
		value, nested = strings.Join(nested, " "), nil
	}
	var needs []string
	list, opened := strings.CutPrefix(value, "[")
	list, closed := strings.CutSuffix(list, "]")
	switch {
	case value == "":
		for _, item := range nested {
			name, listed := strings.CutPrefix(item, "- ")
			if !listed {
				return nil, errJobGates
			}
			needs = append(needs, name)
		}
	case len(nested) != 0 || opened != closed:
		return nil, errJobGates
	case opened:
		for _, name := range strings.Split(strings.TrimSuffix(strings.TrimSpace(list), ","), ",") {
			needs = append(needs, strings.TrimSpace(name))
		}
	default:
		needs = []string{value}
	}
	if len(needs) == 0 || slices.ContainsFunc(needs, func(name string) bool { return !jobReference.MatchString(name) }) {
		return nil, errJobGates
	}
	return needs, nil
}
