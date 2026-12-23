package main

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

const ksailScanRepo = "devantler-tech/ksail"
const ksailScanRepoID = 737584922
const ksailScanFixturePrefix = "repos/" + ksailScanRepo
const ksailScanFixtureRun = ksailScanFixturePrefix + "/actions/runs/50"
const ksailScanFixtureUploads = ksailScanFixturePrefix + "/code-scanning/analyses?tool_name=CodeQL&ref=refs%2Fpull%2F71%2Fmerge&per_page=100&page=1"
const ksailScanFixtureCheck = ksailScanFixturePrefix + "/commits/" + head + "/check-runs?check_name=CodeQL&filter=all&per_page=100&page=1"
const ksailAnalyzedMerge = "4545454545454545454545454545454545454545"
const ksailCurrentMerge = "abababababababababababababababababababab"

func repositoryScanFixture(t *testing.T) (statusOptions, *feedbackFixtureAPI, []candidateWorkflowRun) {
	t.Helper()
	o := statusOptions{policyOptions: policyOptions{repository: ksailScanRepo, branch: "main", baseSHA: managedBase},
		head: head, pullRequest: 71}
	fixture := &feedbackFixtureAPI{statusFixtureAPI: statusFixtureAPI{responses: map[string]string{}, calls: map[string]int{}}}
	workflowURL := fmt.Sprintf("https://api.github.com/%s/actions/workflows/%d", ksailScanFixturePrefix, ksailScanWorkflowID)
	linkedPR := fmt.Sprintf(`[{"number":71,"head":{"sha":%q},"base":{"sha":%q,"ref":"main","repo":{"id":%d}}}]`,
		o.head, o.baseSHA, ksailScanRepoID)
	run := fmt.Sprintf(`{"id":50,"node_id":"WFR_codeql","check_suite_id":60,"run_attempt":1,
		"repository":{"id":%d,"full_name":%q},"head_sha":%q,"head_branch":"codex/fixture",
		"path":%q,"workflow_id":%d,"workflow_url":%q,"event":"pull_request",
		"status":"completed","conclusion":"success","created_at":"2026-10-19T00:00:00Z","pull_requests":%s}`,
		ksailScanRepoID, ksailScanRepo, head, ksailScanPath, ksailScanWorkflowID, workflowURL, linkedPR)
	var selected candidateWorkflowRun
	if err := json.Unmarshal([]byte(run), &selected); err != nil {
		t.Fatal(err)
	}
	fixture.responses[ksailScanFixtureRun] = run
	fixture.source.ID, fixture.source.DatabaseID = selected.NodeID, selected.ID
	fixture.source.Event, fixture.source.RunAttempt = selected.Event, selected.Attempt
	fixture.source.Workflow.DatabaseID, fixture.source.CheckSuite.DatabaseID = selected.WorkflowID, selected.CheckSuiteID
	fixture.source.CheckSuite.Repository.Name, fixture.source.CheckSuite.Commit.OID = ksailScanRepo, head
	fixture.source.File.Path, fixture.source.File.Repo = ksailScanPath, ksailScanRepo
	fixture.source.File.URL = "https://github.com/" + ksailScanRepo + "/blob/" + head + "/" + ksailScanPath

	var jobs, uploads []string
	for i, language := range ksailScanLanguages {
		jobs = append(jobs, fmt.Sprintf(`{"id":%d,"run_id":50,"run_attempt":1,"head_sha":%q,
			"name":"Analyze (%s)","status":"completed","conclusion":"success",
			"started_at":"2026-10-19T00:00:07Z","completed_at":"2026-10-19T00:%02d:00Z"}`, 101+i, head, language, 4+i*6))
		uploads = append(uploads, fmt.Sprintf(`{"id":%d,"ref":"refs/pull/71/merge","commit_sha":%q,
			"analysis_key":%q,"category":%q,"error":"","warning":"","tool":{"name":"CodeQL"},
			"created_at":"2026-10-19T00:%02d:59Z"}`, 200+i, ksailAnalyzedMerge,
			ksailScanPath+":analyze", "/language:"+language, 3+i*6))
	}
	fixture.responses[ksailScanFixtureRun+"/jobs?filter=latest&per_page=100&page=1"] =
		`{"total_count":3,"jobs":[` + strings.Join(jobs, ",") + "]}"
	fixture.responses[ksailScanFixtureUploads] = "[" + strings.Join(uploads, ",") + "]"
	fixture.responses[ksailScanFixturePrefix+"/code-scanning/default-setup"] = `{"state":"not-configured"}`
	fixture.responses[ksailScanFixturePrefix+"/git/ref/pull/71/merge"] = fmt.Sprintf(
		`{"ref":"refs/pull/71/merge","object":{"type":"commit","sha":%q}}`, ksailCurrentMerge)
	for _, sha := range []string{ksailAnalyzedMerge, ksailCurrentMerge} {
		fixture.responses[ksailScanFixturePrefix+"/git/commits/"+sha] = fmt.Sprintf(
			`{"sha":%q,"parents":[{"sha":%q},{"sha":%q}],"tree":{"sha":%q},"verification":{"verified":true,"reason":"valid"}}`,
			sha, o.baseSHA, head, ksailCurrentMerge)
	}
	for _, source := range []string{o.baseSHA, head, ksailAnalyzedMerge} {
		fixture.responses[ksailScanFixturePrefix+"/contents/"+ksailScanPath+"?ref="+source] = fmt.Sprintf(
			`{"path":%q,"type":"file","sha":%q}`, ksailScanPath, ksailAnalyzedMerge)
	}
	fixture.responses[ksailScanFixtureCheck] = fmt.Sprintf(`{"total_count":1,"check_runs":[{"id":210,
		"name":"CodeQL","head_sha":%q,"status":"completed","conclusion":"success","check_suite":{"id":61},
		"app":{"id":57789,"slug":"github-advanced-security"},"details_url":"https://github.com/%s/runs/210",
		"started_at":"2026-10-19T00:01:00Z","completed_at":"2026-10-19T00:01:05Z","pull_requests":%s}]}`,
		head, ksailScanRepo, linkedPR)
	return o, fixture, []candidateWorkflowRun{selected}
}

func TestRepositoryCodeQLBindsIntegrationAndMeasuresLastAnalysis(t *testing.T) {
	o, fixture, runs := repositoryScanFixture(t)
	got, valid, failed := collectRepositoryCodeQL(context.Background(), fixture, o, ksailScanRepoID, runs, time.Now())
	if !valid || failed || got.AnalyzedSHA != ksailAnalyzedMerge || got.IntegrationSHA != ksailCurrentMerge ||
		len(got.AnalysisIDs) != 3 || got.AnalysisIDs[1] != 201 || got.CheckID != 210 {
		t.Fatalf("unexpected repository CodeQL evidence %+v, valid %t, failed %t", got, valid, failed)
	}
	report := initialFeedbackReceipt()
	report.RepositoryScan = &got
	if code := report.measure(); code != 1 || report.ElapsedSeconds == nil || *report.ElapsedSeconds != 960 {
		t.Fatalf("the clock must include the final analysis job: %+v, exit %d", report, code)
	}
}

// lateFailedUpload is what a cancelled Go scan leaves behind, second seconds after the
// fixture's run was created. That run's first scan job starts after seven.
func lateFailedUpload(sha string, second int) string {
	return fmt.Sprintf(`{"id":300,"ref":"refs/pull/71/merge","commit_sha":%q,"analysis_key":%q,
		"category":"/language:go","error":"unsuccessful execution","warning":"","tool":{"name":"CodeQL"},
		"created_at":"2026-10-19T00:00:%02dZ"}`, sha, ksailScanPath+":analyze", second)
}

func TestRepositoryCodeQLIgnoresLateUploadFromAnEarlierCommit(t *testing.T) {
	o, fixture, runs := repositoryScanFixture(t)
	fixture.responses[ksailScanFixtureUploads] = strings.Replace(
		fixture.responses[ksailScanFixtureUploads], "[{", "["+lateFailedUpload(ksailCurrentMerge, 3)+",{", 1)
	got, valid, failed := collectRepositoryCodeQL(context.Background(), fixture, o, ksailScanRepoID, runs, time.Now())
	if !valid || failed || len(got.AnalysisIDs) != 3 || got.AnalysisIDs[1] != 201 {
		t.Fatalf("an earlier commit's late upload hid this run's scan: %+v, valid %t, failed %t", got, valid, failed)
	}
}

func TestRepositoryCodeQLRefusesUnboundEvidence(t *testing.T) {
	for _, test := range []struct {
		name, path, old, updated string
	}{
		{"wrong merge base", "/git/commits/" + ksailAnalyzedMerge, managedBase, head},
		{"different integration tree", "/git/commits/" + ksailAnalyzedMerge, `"tree":{"sha":"` + ksailCurrentMerge, `"tree":{"sha":"` + ksailAnalyzedMerge},
		{"unverified merge commit", "/git/commits/" + ksailAnalyzedMerge, `"verified":true`, `"verified":false`},
		{"candidate changed workflow", "/contents/" + ksailScanPath + "?ref=" + head, ksailAnalyzedMerge, ksailCurrentMerge},
		{"default setup active", "/code-scanning/default-setup", "not-configured", "configured"},
		{"wrong check provider", strings.TrimPrefix(ksailScanFixtureCheck, ksailScanFixturePrefix), "57789", "15368"},
		{"pending check", strings.TrimPrefix(ksailScanFixtureCheck, ksailScanFixturePrefix), `"conclusion":"success"`, `"conclusion":null`},
		{"duplicate analysis ID", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), `"id":201`, `"id":200`},
		{"unknown language", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), "/language:go", "/language:rust"},
		{"analysis did not succeed", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), `"error":""`, `"error":"timed out"`},
		{"missing error state", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), `"error":"",`, ""},
		{"stale analysis from the same commit", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), "2026-10-19T00:09:59Z", "2026-10-18T23:59:59Z"},
		{"late failed upload after the scan started", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), "[{", "[" + lateFailedUpload(ksailCurrentMerge, 8) + ",{"},
		{"late failed upload for the same commit", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), "[{", "[" + lateFailedUpload(ksailAnalyzedMerge, 3) + ",{"},
		{"upload from another job", strings.TrimPrefix(ksailScanFixtureUploads, ksailScanFixturePrefix), "2026-10-19T00:03:59Z", "2026-10-19T00:04:59Z"},
	} {
		t.Run(test.name, func(t *testing.T) {
			o, fixture, runs := repositoryScanFixture(t)
			path := ksailScanFixturePrefix + test.path
			if !strings.Contains(fixture.responses[path], test.old) {
				t.Fatalf("fixture missing expected field at %s", path)
			}
			fixture.responses[path] = strings.Replace(fixture.responses[path], test.old, test.updated, 1)
			if got, valid, failed := collectRepositoryCodeQL(context.Background(), fixture, o, ksailScanRepoID, runs, time.Now()); valid || failed {
				t.Fatalf("accepted unbound evidence: %+v", got)
			}
		})
	}
}

func TestKnownRepositoryCodeQLRequiresOneOriginalRun(t *testing.T) {
	o, fixture, runs := repositoryScanFixture(t)
	for _, supplied := range [][]candidateWorkflowRun{nil, append(runs, runs[0])} {
		if _, valid, _ := collectRepositoryCodeQL(context.Background(), fixture, o, ksailScanRepoID, supplied, time.Now()); valid {
			t.Fatal("accepted missing or duplicate run")
		}
	}
	runs[0].Attempt = 2
	if _, valid, _ := collectRepositoryCodeQL(context.Background(), fixture, o, ksailScanRepoID, runs, time.Now()); valid {
		t.Fatal("accepted an analysis without original-attempt binding")
	}
	runs[0].Path = "dynamic/github-code-scanning/codeql"
	services := []string{"code-scanning", "code-quality"}
	if !usesRepositoryCodeQL(o, ksailScanRepoID, services, nil) ||
		usesRepositoryCodeQL(o, ksailScanRepoID, services, runs) ||
		usesRepositoryCodeQL(o, ksailScanRepoID, []string{"code-quality"}, nil) {
		t.Fatal("unexpected repository-owned scan selection")
	}
	o.repository = "example/repo"
	if usesRepositoryCodeQL(o, ksailScanRepoID, services, nil) {
		t.Fatal("repository-owned scanning must stay on the enrolled repository")
	}
}
