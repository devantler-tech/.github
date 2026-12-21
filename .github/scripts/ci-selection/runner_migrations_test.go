package main

import (
	"strings"
	"testing"
)

func TestRunnerMigrationRequiresIndependentFixture(t *testing.T) {
	const path = ".github/workflows/validate-retired-repo-links.yaml"
	const fixtureID = "test-retired-link-consumer-workflow"
	for _, tc := range []struct {
		name   string
		mutate func(*inventory, *workflow)
	}{
		{name: "native caller"},
		{name: "missing", mutate: func(_ *inventory, w *workflow) { delete(w.Jobs, fixtureID) }},
		{name: "not preserved", mutate: func(i *inventory, _ *workflow) { delete(i.Preserved, fixtureID) }},
		{name: "conditional", mutate: func(_ *inventory, w *workflow) {
			fixture := w.Jobs[fixtureID]
			fixture.If = "${{ false }}"
			w.Jobs[fixtureID] = fixture
		}},
		{name: "unbound", mutate: func(_ *inventory, w *workflow) {
			fixture := w.Jobs[fixtureID]
			fixture.Uses = "$/.github/workflows/other.yaml"
			w.Jobs[fixtureID] = fixture
		}},
		{name: "tolerated failure", mutate: func(_ *inventory, w *workflow) {
			fixture := w.Jobs[fixtureID]
			fixture.ContinueOnError = true
			w.Jobs[fixtureID] = fixture
		}},
		{name: "additional caller", mutate: func(_ *inventory, w *workflow) {
			w.Jobs["test-other"] = job{Uses: "./" + path}
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			fixture := job{Uses: "$/" + path, If: "${{ " + scheduling + " }}"}
			i := inventory{
				Preserved:        map[string]job{fixtureID: fixture},
				RunnerMigrations: map[string]runnerMigration{path: {Fixture: fixtureID, Job: "retired-repo-links"}},
			}
			w := workflow{Jobs: map[string]job{fixtureID: fixture}}
			if tc.mutate != nil {
				tc.mutate(&i, &w)
			}
			if err := validateRunnerMigrations(i, w); (err != nil) != (tc.mutate != nil) {
				t.Fatalf("fixture validation: %v", err)
			}
		})
	}
}

func TestRunnerMigrationChecksExactJobAndBytes(t *testing.T) {
	const before = "name: Fixture\njobs:\n  guarded:\n    runs-on: ubuntu-latest\n    steps: []\n  other:\n    runs-on: ubuntu-latest\n"
	const oldLabel = "    runs-on: ubuntu-latest"
	migration := runnerMigration{Job: "guarded"}
	arm := strings.Replace(before, oldLabel, "    runs-on: ubuntu-24.04-arm", 1)
	publicArm := strings.Replace(before, oldLabel,
		"    runs-on: ${{ github.event.repository.visibility == 'public' && 'ubuntu-24.04-arm' || 'ubuntu-latest' }}", 1)
	for _, tc := range []struct {
		name, after string
		want        bool
	}{
		{"Arm64 label", arm, true},
		{"public Arm64 with private x64 fallback", publicArm, true},
		{"extra source edit", strings.Replace(arm, "steps: []", "steps: [{}]", 1), false},
		{"different job", strings.Replace(before, "other:\n"+oldLabel, "other:\n    runs-on: ubuntu-24.04-arm", 1), false},
		{"different runner", strings.Replace(before, oldLabel, "    runs-on: self-hosted", 1), false},
		{"no change", before, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := migration.admits([]byte(before), []byte(tc.after)); got != tc.want {
				t.Fatalf("admission = %t, want %t", got, tc.want)
			}
		})
	}
}
