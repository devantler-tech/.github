package guard

import (
	"compress/gzip"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"strings"
	"testing"
)

func request(t *testing.T, g http.Handler, method, path, body string) *httptest.ResponseRecorder {
	t.Helper()
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.Header.Set("Authorization", "token fixture-token")
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	return w
}
func fixtureGuard(t *testing.T, upstream http.HandlerFunc) *guard {
	t.Helper()
	s := httptest.NewServer(upstream)
	t.Cleanup(s.Close)
	u, _ := url.Parse(s.URL)
	return newGuard(config{API: u, Repository: "offline/fixture", Server: "https://example.invalid", Token: "fixture-token", SHA: strings.Repeat("1", 40)}, s.Client())
}

// countWrites counts every request that could change something before answering it.
func countWrites(writes *int, answer http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" {
			*writes++
		}
		answer(w, r)
	}
}

// listThenCloseIssue asks for the open issues, tries to close issue 11, and returns the list response.
func listThenCloseIssue(t *testing.T, g http.Handler) *httptest.ResponseRecorder {
	t.Helper()
	list := request(t, g, "GET", "/repos/offline/fixture/issues?per_page=100&page=1&state=open", "")
	request(t, g, "PATCH", "/repos/offline/fixture/issues/11", `{"state":"closed"}`)
	return list
}
func TestFailedSearchNeverAuthorizesCreation(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, countWrites(&writes, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(503)
		io.WriteString(w, `{"message":"unavailable"}`)
	}))
	request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", "")
	request(t, g, "POST", "/repos/offline/fixture/issues", `{"title":"Task","body":"source","labels":[],"assignees":[]}`)
	if writes != 0 {
		t.Fatalf("failed duplicate evidence allowed %d mutation(s)", writes)
	}
	if g.verdict() == nil {
		t.Fatal("failed search reported success")
	}
}
func TestFailedCloseNeverAuthorizesComment(t *testing.T) {
	writes := []string{}
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			io.WriteString(w, `[{"number":11,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/11"}]`)
			return
		}
		writes = append(writes, r.Method+" "+r.URL.Path)
		w.WriteHeader(422)
		io.WriteString(w, `{"message":"rejected"}`)
	})
	request(t, g, "GET", "/repos/offline/fixture/issues?per_page=100&page=1&state=open", "")
	request(t, g, "PATCH", "/repos/offline/fixture/issues/11", `{"state":"closed"}`)
	request(t, g, "POST", "/repos/offline/fixture/issues/11/comments", `{"body":"Closed in 1111111111111111111111111111111111111111."}`)
	if len(writes) != 1 {
		t.Fatalf("rejected close forwarded follow-up writes: %v", writes)
	}
	if g.verdict() == nil {
		t.Fatal("rejected close reported success")
	}
}
func TestFailedCommentPreservesCompletedCloseAndFails(t *testing.T) {
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case "GET":
			io.WriteString(w, `[{"number":11,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/11"}]`)
		case "PATCH":
			io.WriteString(w, `{"number":11,"state":"closed"}`)
		case "POST":
			w.WriteHeader(422)
			io.WriteString(w, `{"message":"rejected"}`)
		}
	})
	request(t, g, "GET", "/repos/offline/fixture/issues?per_page=100&page=1&state=open", "")
	request(t, g, "PATCH", "/repos/offline/fixture/issues/11", `{"state":"closed"}`)
	request(t, g, "POST", "/repos/offline/fixture/issues/11/comments", `{"body":"Closed in 1111111111111111111111111111111111111111."}`)
	if !g.closed[11] || g.verdict() == nil {
		t.Fatalf("completed close or failed-comment evidence lost: closed=%v verdict=%v", g.closed, g.verdict())
	}
}
func TestHealthyCreationAndDuplicateEvidence(t *testing.T) {
	for _, duplicate := range []bool{false, true} {
		t.Run(fmt.Sprint(duplicate), func(t *testing.T) {
			writes := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method == "GET" {
					if duplicate {
						io.WriteString(w, `{"total_count":1,"incomplete_results":false,"items":[{"number":7,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/7"}]}`)
					} else {
						io.WriteString(w, `{"total_count":0,"incomplete_results":false,"items":[]}`)
					}
					return
				}
				writes++
				w.WriteHeader(201)
				io.WriteString(w, `{"number":8}`)
			})
			w := request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", "")
			if w.Code != 200 {
				t.Fatalf("healthy search failed: %d %s", w.Code, w.Body.String())
			}
			if !duplicate {
				w = request(t, g, "POST", "/repos/offline/fixture/issues", `{"title":"Task","body":"source","labels":[],"assignees":[]}`)
				if w.Code != 201 {
					t.Fatalf("healthy creation failed: %d %s", w.Code, w.Body.String())
				}
			}
			if g.verdict() != nil || writes != map[bool]int{false: 1, true: 0}[duplicate] {
				t.Fatalf("healthy result failed: %v writes=%d", g.verdict(), writes)
			}
		})
	}
}
func TestIncompleteSearchCannotAuthorizeMutation(t *testing.T) {
	for _, body := range []string{`{"total_count":0,"incomplete_results":true,"items":[]}`, `{"items":[]}`, `{"total_count":1,"incomplete_results":false,"items":[]}`, `{"total_count":1001,"incomplete_results":false,"items":[]}`, `{"total_count":0,"incomplete_results":false,"items":null}`, `{"total_count":0,"incomplete_results":false,"items":[]} trailing`} {
		t.Run(body, func(t *testing.T) {
			writes := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "GET" {
					writes++
				}
				io.WriteString(w, body)
			})
			request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", "")
			request(t, g, "POST", "/repos/offline/fixture/issues", `{"title":"Task","body":"source","labels":[],"assignees":[]}`)
			if writes != 0 || g.verdict() == nil {
				t.Fatalf("incomplete search authorized mutation: writes=%d verdict=%v", writes, g.verdict())
			}
		})
	}
}
func TestSearchCompletesEveryPageBeforeReturning(t *testing.T) {
	pages := 0
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		pages++
		if r.URL.Query().Get("page") == "2" {
			io.WriteString(w, `{"total_count":2,"incomplete_results":false,"items":[{"number":8,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/8"}]}`)
			return
		}
		w.Header().Set("Link", fmt.Sprintf("<http://%s/search/issues?q=repo%%3Aoffline%%2Ffixture+is%%3Aissue+in%%3Atitle+Task&per_page=30&page=2>; rel=\"next\"", r.Host))
		io.WriteString(w, `{"total_count":2,"incomplete_results":false,"items":[{"number":7,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/7"}]}`)
	})
	w := request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", "")
	var body struct{ Items []json.RawMessage }
	if json.Unmarshal(w.Body.Bytes(), &body) != nil || w.Code != 200 || len(body.Items) != 2 || pages != 2 || w.Header().Get("Link") != "" {
		t.Fatalf("partial duplicate evidence returned: pages=%d response=%d %s", pages, w.Code, w.Body.String())
	}
}
func TestFailedLaterIssuePageDeniesClosure(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, countWrites(&writes, func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("page") == "2" {
			w.WriteHeader(503)
			return
		}
		w.Header().Set("Link", fmt.Sprintf("<http://%s/repos/offline/fixture/issues?per_page=100&page=2&state=open>; rel=\"next\"", r.Host))
		io.WriteString(w, `[{"number":11,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/11"}]`)
	}))
	w := listThenCloseIssue(t, g)
	if w.Code < 400 || writes != 0 || g.verdict() == nil {
		t.Fatalf("partial issue evidence authorized closure: %d writes=%d", w.Code, writes)
	}
}
func TestUnexpectedRoutesAndCredentialsNeverReachUpstream(t *testing.T) {
	for _, spec := range []struct{ method, path, token string }{{"POST", "/repos/other/fixture/issues", "token fixture-token"}, {"DELETE", "/repos/offline/fixture/issues/7", "token fixture-token"}, {"GET", "/search/issues?q=repo%3Aother%2Ffixture+is%3Aissue+in%3Atitle+Task", "token fixture-token"}, {"GET", "/repos/offline/fixture/issues", "token wrong"}} {
		t.Run(spec.method+spec.path+spec.token, func(t *testing.T) {
			calls := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) { calls++; io.WriteString(w, "[]") })
			r := httptest.NewRequest(spec.method, spec.path, nil)
			r.Header.Set("Authorization", spec.token)
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if calls != 0 || w.Code < 400 || g.verdict() == nil {
				t.Fatalf("unexpected request escaped: calls=%d status=%d", calls, w.Code)
			}
		})
	}
}

func TestHealthyDiffAndBoundFallback(t *testing.T) {
	for _, fallback := range []bool{false, true} {
		t.Run(fmt.Sprint(fallback), func(t *testing.T) {
			calls := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				calls++
				if fallback && strings.Contains(r.URL.Path, "/compare/") {
					w.WriteHeader(503)
					io.WriteString(w, `{"message":"unavailable"}`)
					return
				}
				io.WriteString(w, "diff --git a/a.sh b/a.sh\n")
			})
			g.cfg.Before = "fixture-base"
			r := httptest.NewRequest("GET", "/repos/offline/fixture/compare/fixture-base...1111111111111111111111111111111111111111", nil)
			r.Header.Set("Authorization", "token fixture-token")
			r.Header.Set("Accept", "application/vnd.github.v3.diff")
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if fallback {
				if w.Code < 400 || g.verdict() == nil {
					t.Fatal("failed compare did not require fallback")
				}
				r = httptest.NewRequest("GET", "/repos/offline/fixture/commits/1111111111111111111111111111111111111111", nil)
				r.Header.Set("Authorization", "token fixture-token")
				r.Header.Set("Accept", "application/vnd.github.v3.diff")
				w = httptest.NewRecorder()
				g.ServeHTTP(w, r)
			}
			if w.Code != 200 || g.verdict() != nil || calls != map[bool]int{false: 1, true: 2}[fallback] {
				t.Fatalf("healthy diff rejected: calls=%d status=%d verdict=%v", calls, w.Code, g.verdict())
			}
		})
	}
}
func TestOrdinaryReferencedCommentRemainsAvailable(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) {
		writes++
		w.WriteHeader(201)
		io.WriteString(w, `{"id":9}`)
	})
	w := request(t, g, "POST", "/repos/offline/fixture/issues/12/comments", `{"body":"Task\n\nhttps://example.invalid/offline/fixture/blob/1111111111111111111111111111111111111111/a.sh#L1"}`)
	if w.Code != 201 || writes != 1 || g.verdict() != nil {
		t.Fatalf("referenced comment regressed: status=%d writes=%d verdict=%v", w.Code, writes, g.verdict())
	}
}
func TestPullRequestRowsDoNotInvalidateCompleteIssueRead(t *testing.T) {
	g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) {
		io.WriteString(w, `[{"number":4,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/pull/4","pull_request":{"url":"https://api.example.invalid/repos/offline/fixture/pulls/4"}},{"number":11,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/11"}]`)
	})
	w := request(t, g, "GET", "/repos/offline/fixture/issues?per_page=100&page=1&state=open", "")
	if w.Code != 200 || g.verdict() != nil || !g.issues[11] || g.issues[4] {
		t.Fatalf("normal issue/PR list failed: status=%d verdict=%v issues=%v", w.Code, g.verdict(), g.issues)
	}
	var rows []any
	json.Unmarshal(w.Body.Bytes(), &rows)
	if len(rows) != 1 {
		t.Fatalf("pull request leaked into TODO issue matching: %s", w.Body.String())
	}
}

func TestCurrentCommentIDRemainsValid(t *testing.T) {
	g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(201)
		io.WriteString(w, `{"id":5956146819}`)
	})
	w := request(t, g, "POST", "/repos/offline/fixture/issues/12/comments", `{"body":"Task"}`)
	if w.Code != 201 || g.Verdict() != nil {
		t.Fatalf("current native comment ID rejected: %d %v", w.Code, g.Verdict())
	}
}
func TestCompressedNativeResponses(t *testing.T) {
	g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Encoding", "gzip")
		z := gzip.NewWriter(w)
		defer z.Close()
		io.WriteString(z, `{"total_count":0,"incomplete_results":false,"items":[]}`)
	})
	r := httptest.NewRequest("GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", nil)
	r.Header.Set("Authorization", "token fixture-token")
	r.Header.Set("Accept-Encoding", "gzip, deflate")
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Code != 200 || w.Header().Get("Content-Encoding") != "" || g.Verdict() != nil {
		t.Fatalf("native compression failed: %d headers=%v verdict=%v", w.Code, w.Header(), g.Verdict())
	}
}
func TestNonterminalLastLinkCannotAuthorizeClosure(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, countWrites(&writes, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Link", fmt.Sprintf("<http://%s/repos/offline/fixture/issues?per_page=100&page=2&state=open>; rel=\"last\"", r.Host))
		io.WriteString(w, `[{"number":11,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/11"}]`)
	}))
	w := listThenCloseIssue(t, g)
	if w.Code < 400 || writes != 0 || g.Verdict() == nil {
		t.Fatalf("incomplete list authorized closure: %d writes=%d", w.Code, writes)
	}
}
func TestLinkedClosedIssueUpdateUsesBoundRead(t *testing.T) {
	calls := []string{}
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		calls = append(calls, r.Method+" "+r.URL.Path)
		io.WriteString(w, `{"number":12,"title":"Old","state":"closed","html_url":"https://example.invalid/offline/fixture/issues/12"}`)
	})
	w := request(t, g, "PATCH", "/repos/offline/fixture/issues/12", `{"title":"Task","body":"source","labels":[],"assignees":[]}`)
	if w.Code != 200 || g.Verdict() != nil || len(calls) != 2 || calls[0] != "GET /repos/offline/fixture/issues/12" {
		t.Fatalf("linked update failed: status=%d calls=%v verdict=%v", w.Code, calls, g.Verdict())
	}
}

func TestEmptyBeforeRetainsBoundCommitFallback(t *testing.T) {
	calls := 0
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		calls++
		if strings.Contains(r.URL.Path, "/compare/") {
			w.WriteHeader(422)
			return
		}
		io.WriteString(w, "diff --git a/a.sh b/a.sh\n")
	})
	for _, path := range []string{"/repos/offline/fixture/compare/...1111111111111111111111111111111111111111", "/repos/offline/fixture/commits/1111111111111111111111111111111111111111"} {
		r := httptest.NewRequest("GET", path, nil)
		r.Header.Set("Authorization", "token fixture-token")
		r.Header.Set("Accept", "application/vnd.github.v3.diff")
		g.ServeHTTP(httptest.NewRecorder(), r)
	}
	if calls != 2 || g.Verdict() != nil {
		t.Fatalf("empty event before rejected native fallback: calls=%d verdict=%v", calls, g.Verdict())
	}
}

func TestLastPageCommitmentSurvivesIntermediateHeaders(t *testing.T) {
	for _, terminal := range []bool{false, true} {
		t.Run(fmt.Sprint(terminal), func(t *testing.T) {
			reads, writes := 0, 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method != "GET" {
					writes++
					return
				}
				reads++
				page := r.URL.Query().Get("page")
				if page == "1" {
					w.Header().Set("Link", fmt.Sprintf("<http://%s/repos/offline/fixture/issues?state=open&per_page=100&page=2>; rel=\"next\", <http://%s/repos/offline/fixture/issues?state=open&per_page=100&page=3>; rel=\"last\"", r.Host, r.Host))
				} else if page == "2" && terminal {
					w.Header().Set("Link", fmt.Sprintf("<http://%s/repos/offline/fixture/issues?state=open&per_page=100&page=3>; rel=\"next\"", r.Host))
				}
				fmt.Fprintf(w, "[{\"number\":%d,\"title\":\"Task %d\",\"state\":\"open\",\"html_url\":\"https://example.invalid/offline/fixture/issues/%d\"}]", reads, reads, reads)
			})
			w := request(t, g, "GET", "/repos/offline/fixture/issues?state=open&per_page=100&page=1", "")
			if terminal {
				if w.Code != 200 || reads != 3 || g.Verdict() != nil {
					t.Fatalf("healthy declared pagination failed: %d reads=%d verdict=%v", w.Code, reads, g.Verdict())
				}
			} else {
				request(t, g, "PATCH", "/repos/offline/fixture/issues/1", `{"state":"closed"}`)
				if w.Code != 502 || reads != 2 || writes != 0 || g.Verdict() == nil {
					t.Fatalf("forgotten page authorized closure: %d reads=%d writes=%d verdict=%v", w.Code, reads, writes, g.Verdict())
				}
			}
		})
	}
}
func TestKnownIssueCannotBeHiddenBySearchIndexLag(t *testing.T) {
	for _, inventory := range []bool{true, false} {
		t.Run(fmt.Sprint(inventory), func(t *testing.T) {
			writes := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				if r.Method == "POST" {
					writes++
					w.WriteHeader(201)
					io.WriteString(w, `{"number":8}`)
					return
				}
				if r.URL.Path == "/repos/offline/fixture/issues" {
					io.WriteString(w, `[{"number":7,"title":"Task","state":"open","html_url":"https://example.invalid/offline/fixture/issues/7"}]`)
					return
				}
				io.WriteString(w, `{"total_count":0,"incomplete_results":false,"items":[]}`)
			})
			search := "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30"
			body := `{"title":"Task","body":"source","labels":[],"assignees":[]}`
			if inventory {
				request(t, g, "GET", "/repos/offline/fixture/issues?state=open&per_page=100&page=1", "")
			} else {
				request(t, g, "GET", search, "")
				if request(t, g, "POST", "/repos/offline/fixture/issues", body).Code != 201 {
					t.Fatal("first creation failed")
				}
			}
			request(t, g, "GET", search, "")
			request(t, g, "POST", "/repos/offline/fixture/issues", body)
			want := 0
			if !inventory {
				want = 1
			}
			if writes != want || g.Verdict() == nil {
				t.Fatalf("search lag authorized a duplicate: writes=%d verdict=%v", writes, g.Verdict())
			}
		})
	}
}
func TestSearchExpressionsCannotAuthorizeLiteralTitles(t *testing.T) {
	for _, title := range []string{"Task state:closed", "Task repo:other/repo", "Task -existing", "Task OR Other", `Task "Other"`, "Task\\Other"} {
		t.Run(title, func(t *testing.T) {
			calls := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
				calls++
				if r.Method == "GET" {
					io.WriteString(w, `{"total_count":0,"incomplete_results":false,"items":[]}`)
				} else {
					w.WriteHeader(201)
					io.WriteString(w, `{"number":8}`)
				}
			})
			request(t, g, "GET", "/search/issues?q="+url.QueryEscape("repo:offline/fixture is:issue in:title "+title)+"&per_page=30", "")
			body, _ := json.Marshal(map[string]any{"title": title, "body": "source", "labels": []string{}, "assignees": []string{}})
			request(t, g, "POST", "/repos/offline/fixture/issues", string(body))
			if calls != 0 || g.Verdict() == nil {
				t.Fatalf("expression certified absence: calls=%d verdict=%v", calls, g.Verdict())
			}
		})
	}
}

func TestStaleSearchCannotOverwriteVerifiedRename(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == "PATCH":
			writes++
			io.WriteString(w, `{"number":7}`)
		case r.Method == "POST":
			writes++
			w.WriteHeader(201)
			io.WriteString(w, `{"number":8}`)
		case r.URL.Path == "/repos/offline/fixture/issues":
			io.WriteString(w, `[{"number":7,"title":"Old","state":"open","html_url":"https://example.invalid/offline/fixture/issues/7"}]`)
		case strings.HasSuffix(r.URL.Query().Get("q"), "Old"):
			io.WriteString(w, `{"total_count":1,"incomplete_results":false,"items":[{"number":7,"title":"Old","state":"open","html_url":"https://example.invalid/offline/fixture/issues/7"}]}`)
		default:
			io.WriteString(w, `{"total_count":0,"incomplete_results":false,"items":[]}`)
		}
	})
	request(t, g, "GET", "/repos/offline/fixture/issues?state=open&per_page=100&page=1", "")
	if request(t, g, "PATCH", "/repos/offline/fixture/issues/7", `{"title":"New","body":"source","labels":[],"assignees":[]}`).Code != 200 {
		t.Fatal("healthy rename failed")
	}
	stale := request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Old&per_page=30", "")
	request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+New&per_page=30", "")
	request(t, g, "POST", "/repos/offline/fixture/issues", `{"title":"New","body":"source","labels":[],"assignees":[]}`)
	if stale.Code != 502 || writes != 1 || g.titles[7] != "New" || g.Verdict() == nil {
		t.Fatalf("stale search erased verified rename: status=%d writes=%d title=%s verdict=%v", stale.Code, writes, g.titles[7], g.Verdict())
	}
}

func TestIntegerRequiresRepresentableIdentity(t *testing.T) {
	largest, overflow := "9223372036854775807", "9223372036854775808"
	if strconv.IntSize == 32 {
		largest, overflow = "2147483647", "2147483648"
	}
	if n, ok := integer(json.Number(largest)); !ok || strconv.Itoa(n) != largest {
		t.Fatalf("largest identity lost: %d, %v", n, ok)
	}
	for _, input := range []string{overflow, "-" + overflow + "0", "1.5", "1e3"} {
		if _, ok := integer(json.Number(input)); ok {
			t.Fatalf("accepted unrepresentable identity %s", input)
		}
	}
	if strconv.IntSize == 64 {
		if n, ok := integer(json.Number("5956146819")); !ok || strconv.Itoa(n) != "5956146819" {
			t.Fatal("large native comment identity was rejected")
		}
	}
}

// A push that regenerates large generated files (licence notices, lockfiles) yields a diff far
// above the 16 MiB bound on JSON evidence: ksail#8182 produced a 54 MB compare diff. The production
// diff bound must admit that with headroom, and must apply only on the bound diff route.
func TestProductionDiffBoundAdmitsRegeneratedNotices(t *testing.T) {
	if maxDiffResponse < 128<<20 || maxAPIResponse != 16<<20 {
		t.Fatalf("bounds changed: diff=%d json=%d", maxDiffResponse, maxAPIResponse)
	}
}

func TestLargeDiffWithinDiffBoundIsServed(t *testing.T) {
	saved := maxDiffResponse
	t.Cleanup(func() { maxDiffResponse = saved })
	diff := "diff --git a/n.txt b/n.txt\n" + strings.Repeat("+x\n", (17<<20)/3)
	// Larger than the 54 MB diff that motivated the bound, read under the production bound.
	notices := "diff --git a/n.txt b/n.txt\n" + strings.Repeat("+y\n", (60<<20)/3)
	json := "[" + strings.Repeat(" ", 17<<20) + "]"
	compare := "/repos/offline/fixture/compare/fixture-base...1111111111111111111111111111111111111111"
	issues := "/repos/offline/fixture/issues?per_page=100&page=1&state=open"
	for _, tc := range []struct {
		name, path, accept, body string
		bound                    int64
		served                   bool
	}{
		{"diff above JSON bound", compare, "application/vnd.github.v3.diff", diff, 24 << 20, true},
		{"60 MiB diff under the production bound", compare, "application/vnd.github.v3.diff", notices, saved, true},
		{"diff above diff bound", compare, "application/vnd.github.v3.diff", diff, 16 << 20, false},
		{"JSON above JSON bound", issues, "application/vnd.github+json", json, 24 << 20, false},
		{"diff Accept on a JSON route", issues, "application/vnd.github.v3.diff", json, 24 << 20, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			maxDiffResponse = tc.bound
			calls := 0
			g := fixtureGuard(t, func(w http.ResponseWriter, _ *http.Request) { calls++; io.WriteString(w, tc.body) })
			g.cfg.Before = "fixture-base"
			r := httptest.NewRequest("GET", tc.path, nil)
			r.Header.Set("Authorization", "token fixture-token")
			r.Header.Set("Accept", tc.accept)
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if calls == 0 {
				t.Fatal("request never reached the upstream read")
			}
			if tc.served {
				if w.Code != 200 || g.verdict() != nil || w.Body.String() != tc.body {
					t.Fatalf("large diff rejected: status=%d len=%d verdict=%v", w.Code, w.Body.Len(), g.verdict())
				}
				return
			}
			if w.Code == 200 || g.verdict() == nil {
				t.Fatalf("oversized body accepted: status=%d verdict=%v", w.Code, g.verdict())
			}
		})
	}
}
