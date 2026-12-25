package main

import (
	"os"
	"strings"
	"testing"
)

const goValidation = ".github/workflows/validate-go-project.yaml"

func catalogueWorkflow(t *testing.T, path string) string {
	t.Helper()
	text, err := os.ReadFile("../../../" + path)
	if err != nil {
		t.Fatal(err)
	}
	return string(text)
}

// This fails in the pull request that changes a skip condition, so the reviewed list
// can no longer fall behind the workflows without anyone noticing.
func TestReviewedSkipConditionsMatchTheCatalogueWorkflows(t *testing.T) {
	for path, condition := range reviewedSkipConditions {
		if !everyJobSkips(catalogueWorkflow(t, path), condition) {
			t.Errorf("%s no longer skips every merge group job by its reviewed condition; review the change, then update reviewedSkipConditions", path)
		}
	}
}

func TestSkipSurvivesOnlyEditsOutsideTheCondition(t *testing.T) {
	condition := reviewedSkipConditions[goValidation]
	text := catalogueWorkflow(t, goValidation)
	const skip = "      && github.event_name != 'merge_group'\n"
	for _, test := range []struct {
		name, old, replacement string
		want                   bool
	}{
		{"unrelated edit", "timeout-minutes: 5\n", "timeout-minutes: 6\n", true},
		{"new job behind the gate", "\n  tidy:\n", "\n  extra:\n    needs: [tidy]\n    if: ${{ always() }}\n    runs-on: ubuntu-latest\n\n  tidy:\n", true},
		{"event no longer skipped", skip, "", false},
		{"skip widened", skip, skip + "      && github.actor != 'someone'\n", false},
		{"comment inside the folded condition", skip, "      # merge groups\n" + skip, false},
		{"new job outside the gate", "\n  tidy:\n", "\n  extra:\n    if: ${{ false }}\n    runs-on: ubuntu-latest\n\n  tidy:\n", false},
		{"new job without a condition", "\n  tidy:\n", "\n  extra:\n    runs-on: ubuntu-latest\n\n  tidy:\n", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if strings.Count(text, test.old) == 0 {
				t.Fatalf("the workflow no longer contains %q", test.old)
			}
			if got := everyJobSkips(strings.Replace(text, test.old, test.replacement, 1), condition); got != test.want {
				t.Fatalf("got skip=%v, want %v", got, test.want)
			}
		})
	}
}

func TestJobGatesRefuseLayoutsTheyCannotRead(t *testing.T) {
	const condition = "github.event_name != 'merge_group'"
	const job = "jobs:\n  a:\n    if: " + condition + "\n    runs-on: x\n"
	for _, test := range []struct {
		name, workflow string
		want           bool
	}{
		{"plain", job, true},
		{"expression", "jobs:\n  a:\n    if: ${{ " + condition + " }}\n", true},
		{"literal block", "jobs:\n  a:\n    if: |\n      " + condition + "\n", true},
		{"expression in a block without its last newline", "jobs:\n  a:\n    if: |-\n      ${{ " + condition + " }}\n", true},
		{"expression in a folded block without its last newline", "jobs:\n  a:\n    if: >-\n      ${{ " + condition + " }}\n", true},
		{"expression in a block that keeps its last newline", "jobs:\n  a:\n    if: |\n      ${{ " + condition + " }}\n", false},
		{"expression in a folded block that keeps its last newline", "jobs:\n  a:\n    if: >\n      ${{ " + condition + " }}\n", false},
		{"listed needs", job + "  b:\n    needs:\n      - a\n", true},
		{"wrapped needs", job + "  b:\n    needs:\n      [\n        a,\n      ]\n", true},
		{"single need", job + "  b:\n    needs: a\n", true},
		{"block text that looks like a job", job + "    steps:\n      - run: |\n          b:\n          if: false\n", true},
		{"no jobs", "name: x\n", false},
		{"empty jobs", "jobs:\n", false},
		{"unknown need", job + "  b:\n    needs: [c]\n", false},
		{"jobs that wait for each other", job + "  b:\n    needs: [c]\n  c:\n    needs: [b]\n", false},
		{"repeated job", job + "  a:\n    runs-on: x\n", false},
		{"repeated condition", job + "    if: always()\n", false},
		{"repeated jobs block", job + "jobs:\n  b:\n    runs-on: x\n", false},
		{"quoted condition key", "jobs:\n  a:\n    \"if\": " + condition + "\n", false},
		{"quoted job name", job + "  \"b\":\n    runs-on: x\n", false},
		{"quoted jobs key", job + "\"jobs\":\n  b:\n    runs-on: x\n", false},
		{"inline job", job + "  b: { runs-on: x }\n", false},
		{"inline jobs", "jobs: { a: { if: x } }\n", false},
		{"merged keys", "jobs:\n  a:\n    <<: *shared\n    if: " + condition + "\n", false},
		{"aliased condition", "jobs:\n  a:\n    if: *shared\n", false},
		{"condition continued on the next line", "jobs:\n  a:\n    if: " + condition + "\n      || true\n", false},
		{"condition with a comment", "jobs:\n  a:\n    if: " + condition + " # why\n", false},
		{"two expressions", "jobs:\n  a:\n    if: ${{ " + condition + " }} ${{ true }}\n", false},
		{"deeper job names", "jobs:\n    a:\n      if: " + condition + "\n", false},
		{"three spaces", job + "   b:\n    runs-on: x\n", false},
		{"tab", job + "\tb:\n", false},
		{"carriage return", "jobs:\n  a:\r\n    if: " + condition + "\r\n", false},
	} {
		t.Run(test.name, func(t *testing.T) {
			if got := everyJobSkips(test.workflow, condition); got != test.want {
				t.Fatalf("got skip=%v, want %v", got, test.want)
			}
		})
	}
}

func TestOnlyTheCatalogueCanHaveReviewedSkips(t *testing.T) {
	for _, test := range []struct {
		repository, path, revision string
		want                       bool
	}{
		{"devantler-tech/.github", feedbackWorkflow, feedbackOldSource, true},
		{"example/catalogue", feedbackWorkflow, feedbackOldSource, false},
		{"devantler-tech/.github", ".github/workflows/ci.yaml", feedbackOldSource, false},
		{"devantler-tech/.github", feedbackWorkflow, "main", false},
	} {
		response := strings.Replace(contentsResponse(t, "file", catalogueWorkflow(t, feedbackWorkflow)), feedbackWorkflow, test.path, 1)
		api := statusFixtureAPI{}
		api.responses = map[string]string{"repos/" + test.repository + "/contents/" + test.path + "?ref=" + test.revision: response}
		api.calls = map[string]int{}
		if got := reviewedMergeGroupSkip(t.Context(), &api, test.repository, test.path, test.revision); got != test.want {
			t.Errorf("%s %s at %s: got skip=%v, want %v", test.repository, test.path, test.revision, got, test.want)
		}
	}
}
