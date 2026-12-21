// Package main validates the declared migration of workflows between runners.
package main

import (
	"fmt"
	"regexp"
	"strings"
)

type runnerMigration struct {
	Job     string `json:"job"`
	Fixture string `json:"fixture"`
}

var reusableWorkflowPath = regexp.MustCompile(`^\.github/workflows/[a-z0-9][a-z0-9-]*\.yaml$`)
var reusableJobID = regexp.MustCompile(`^[a-z0-9][a-z0-9-]*$`)

func validateRunnerMigrations(i inventory, w workflow) error {
	for path, migration := range i.RunnerMigrations {
		fixture, exists := w.Jobs[migration.Fixture]
		_, preserved := i.Preserved[migration.Fixture]
		if !reusableWorkflowPath.MatchString(path) || path == ".github/workflows/ci.yaml" ||
			!reusableJobID.MatchString(migration.Job) || !exists || !preserved ||
			fixture.Uses != "$/"+path || fixture.If != "${{ "+scheduling+" }}" ||
			fixture.Needs != nil || fixture.ContinueOnError != nil {
			return fmt.Errorf("runner migration for %s has no independently scheduled native fixture", path)
		}
		for id, caller := range w.Jobs {
			if id != migration.Fixture && (caller.Uses == "$/"+path || caller.Uses == "./"+path) {
				return fmt.Errorf("runner migration for %s has an additional native caller %s", path, id)
			}
		}
	}
	return nil
}

// Admit only a byte-for-byte match after replacing the reviewed job's x64
// runner line. Formatting changes and other edits retain full coverage.
func (m runnerMigration) admits(before, after []byte) bool {
	beforeLines := strings.Split(string(before), "\n")
	afterLines := strings.Split(string(after), "\n")
	if len(beforeLines) != len(afterLines) {
		return false
	}
	inJobs, inJob := false, false
	for index, line := range beforeLines {
		switch {
		case line == "jobs:":
			inJobs, inJob = true, false
		case line != "" && line[0] != ' ' && line[0] != '#':
			inJobs, inJob = false, false
		case inJobs && strings.HasPrefix(line, "  ") && !strings.HasPrefix(line, "   "):
			inJob = line == "  "+m.Job+":"
		case inJob && (line == "    runs-on: ubuntu-latest" || line == "    runs-on: ubuntu-24.04"):
			switch afterLines[index] {
			case "    runs-on: ubuntu-24.04-arm",
				"    runs-on: ${{ github.event.repository.visibility == 'public' && 'ubuntu-24.04-arm' || 'ubuntu-latest' }}":
				beforeLines[index] = afterLines[index]
				return strings.Join(beforeLines, "\n") == string(after)
			default:
				return false
			}
		}
	}
	return false
}
