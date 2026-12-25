package guard

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"
)

type transportFunc func(*http.Request) (*http.Response, error)

func (f transportFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestChildZeroExitCannotHideAPIFailure(t *testing.T) {
	writes := 0
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" {
			writes++
		}
		w.WriteHeader(503)
		io.WriteString(w, `{"message":"unavailable"}`)
	})
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	// The scanner sees a login in the curl header; the token is made up.
	err := RunChild(ctx, g, []string{"/bin/sh", "-c", `curl -s -H 'Authorization: token fixture-token' "$INPUT_GITHUB_URL/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30" >/dev/null; curl -s -X POST -H 'Authorization: token fixture-token' -d '{"title":"Task","body":"source","labels":[],"assignees":[]}' "$INPUT_GITHUB_URL/repos/offline/fixture/issues" >/dev/null; exit 0`}, []string{"PATH=/usr/bin:/bin"}, io.Discard) // betterleaks:allow
	if err == nil || writes != 0 {
		t.Fatalf("zero child exit hid API failure or replayed a write: err=%v writes=%d", err, writes)
	}
}
func TestChildProxyCannotBeBypassedByInheritedEnvironment(t *testing.T) {
	env := childEnvironment([]string{"https_proxy=https://untrusted.invalid", "HTTP_PROXY=https://untrusted.invalid", "ALL_PROXY=https://untrusted.invalid", "NO_PROXY=*", "INPUT_GITHUB_URL=https://untrusted.invalid", "REQUESTS_CA_BUNDLE=/untrusted", "INPUT_TOKEN=fixture-token"}, "http://127.0.0.1:1234", "/trusted-ca")
	for _, entry := range env {
		if strings.Contains(entry, "untrusted") || entry == "NO_PROXY=*" {
			t.Fatalf("inherited bypass retained: %s", entry)
		}
	}
	if !containsEntry(env, "HTTPS_PROXY=http://127.0.0.1:1234") || !containsEntry(env, "NO_PROXY=127.0.0.1") || !containsEntry(env, "INPUT_TOKEN=fixture-token") {
		t.Fatalf("guard routing lost: %v", env)
	}
}
func containsEntry(env []string, want string) bool {
	for _, s := range env {
		if s == want {
			return true
		}
	}
	return false
}
func TestLanguageReadsRetryOnlyBeforeAnyMutation(t *testing.T) {
	for _, started := range []bool{false, true} {
		t.Run(map[bool]string{false: "before", true: "after"}[started], func(t *testing.T) {
			attempts := 0
			g := newGuard(Config{}, &http.Client{Transport: transportFunc(func(r *http.Request) (*http.Response, error) {
				attempts++
				if r.Header.Get("Authorization") != "" {
					t.Fatal("credential leaked to language download")
				}
				if attempts == 1 {
					return nil, errors.New("transient transport")
				}
				return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": []string{"text/plain"}}, Body: io.NopCloser(strings.NewReader("Shell:\n"))}, nil
			})})
			g.mutationStarted = started
			g.wait = func(context.Context, time.Duration) error { return nil }
			r := httptest.NewRequest("GET", "https://raw.githubusercontent.com/github/linguist/master/lib/linguist/languages.yml", nil)
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if started {
				if attempts != 1 || g.verdict() == nil {
					t.Fatalf("read retried after mutation: attempts=%d verdict=%v", attempts, g.verdict())
				}
			} else if attempts != 2 || w.Code != 200 || g.verdict() != nil {
				t.Fatalf("read-only recovery failed: attempts=%d status=%d verdict=%v", attempts, w.Code, g.verdict())
			}
		})
	}
}
func TestLanguageReadsOutlastABriefOutage(t *testing.T) {
	const denied = 404
	for name, want := range map[string]struct {
		status, lost, attempts int
		verdict                string
	}{
		"rate_limited":  {status: 429, lost: 4, attempts: 5},
		"server_error":  {status: 503, lost: 4, attempts: 5},
		"lost":          {lost: 4, attempts: 5},
		"still_limited": {status: 429, lost: 5, attempts: 5, verdict: "language read incomplete after 5 attempt(s): HTTP 429"},
		"still_lost":    {lost: 5, attempts: 5, verdict: "language read incomplete after 5 attempt(s): no response"},
		"permanent":     {status: denied, lost: 5, attempts: 1, verdict: "language read incomplete after 1 attempt(s): HTTP 404"},
	} {
		t.Run(name, func(t *testing.T) {
			attempts := 0
			var waited time.Duration
			g := newGuard(Config{}, &http.Client{Transport: transportFunc(func(_ *http.Request) (*http.Response, error) {
				attempts++
				status := 200
				if attempts <= want.lost {
					if want.status == 0 {
						return nil, errors.New("private transport detail")
					}
					status = want.status
				}
				return &http.Response{StatusCode: status, Header: http.Header{}, Body: io.NopCloser(strings.NewReader("Shell:\n"))}, nil
			})})
			g.wait = func(_ context.Context, delay time.Duration) error { waited += delay; return nil }
			w := httptest.NewRecorder()
			g.ServeHTTP(w, httptest.NewRequest("GET", "https://raw.githubusercontent.com/github/linguist/master/lib/linguist/languages.yml", nil))
			verdict := ""
			if err := g.verdict(); err != nil {
				verdict = err.Error()
			}
			if attempts != want.attempts || verdict != want.verdict || (w.Code == 200) != (want.verdict == "") {
				t.Fatalf("attempts=%d status=%d verdict=%q", attempts, w.Code, verdict)
			}
			if want.attempts == 5 && waited < 30*time.Second {
				t.Fatalf("gave up after waiting only %s", waited)
			}
		})
	}
}

func TestLanguageReadNamesAnUnusableBody(t *testing.T) {
	calls := 0
	g := newGuard(Config{}, &http.Client{Transport: transportFunc(func(_ *http.Request) (*http.Response, error) {
		calls++
		return &http.Response{StatusCode: 200, Header: http.Header{}, Body: io.NopCloser(strings.NewReader(""))}, nil
	})})
	w := httptest.NewRecorder()
	g.ServeHTTP(w, httptest.NewRequest("GET", "https://raw.githubusercontent.com/github/linguist/master/lib/linguist/languages.yml", nil))
	if err := g.verdict(); calls != 1 || err == nil || err.Error() != "language read incomplete after 1 attempt(s): HTTP 200, body empty or too large" {
		t.Fatalf("calls=%d verdict=%v", calls, err)
	}
}

func TestWaitForElapsesOrStopsWhenCancelled(t *testing.T) {
	started := time.Now()
	if err := waitFor(context.Background(), 30*time.Millisecond); err != nil || time.Since(started) < 30*time.Millisecond {
		t.Fatalf("wait ended early: err=%v after %s", err, time.Since(started))
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	started = time.Now()
	if err := waitFor(ctx, time.Minute); err == nil || time.Since(started) > 10*time.Second {
		t.Fatalf("cancelled wait continued: err=%v after %s", err, time.Since(started))
	}
}

func TestRawPathsAndCredentialsAreBound(t *testing.T) {
	for _, path := range []string{"/github/linguist/master/other.yml", "/alstr/todo-to-issue-action/master/syntax.json?other=1"} {
		t.Run(path, func(t *testing.T) {
			calls := 0
			g := newGuard(Config{}, &http.Client{Transport: transportFunc(func(_ *http.Request) (*http.Response, error) { calls++; return nil, errors.New("unexpected") })})
			r := httptest.NewRequest("GET", "https://raw.githubusercontent.com"+path, nil)
			w := httptest.NewRecorder()
			g.ServeHTTP(w, r)
			if calls != 0 || g.verdict() == nil {
				t.Fatalf("unexpected language route escaped: calls=%d verdict=%v", calls, g.verdict())
			}
		})
	}
}

// heldCreationGuard returns a guard whose search already found no duplicate. Its upstream
// holds the first write until release closes, then lets finish answer it.
func heldCreationGuard(t *testing.T, writes *int, started, release chan struct{}, finish func(http.ResponseWriter)) *guard {
	t.Helper()
	g := fixtureGuard(t, func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "GET" {
			io.WriteString(w, `{"total_count":0,"incomplete_results":false,"items":[]}`)
			return
		}
		*writes++
		close(started)
		<-release
		finish(w)
	})
	request(t, g, "GET", "/search/issues?q=repo%3Aoffline%2Ffixture+is%3Aissue+in%3Atitle+Task&per_page=30", "")
	return g
}

func TestConcurrentCreationConsumesSearchBeforeSend(t *testing.T) {
	writes, started, release := 0, make(chan struct{}), make(chan struct{})
	g := heldCreationGuard(t, &writes, started, release, func(w http.ResponseWriter) {
		w.WriteHeader(201)
		io.WriteString(w, `{"number":8}`)
	})
	done := make(chan int, 2)
	body := `{"title":"Task","body":"source","labels":[],"assignees":[]}`
	go func() { done <- request(t, g, "POST", "/repos/offline/fixture/issues", body).Code }()
	<-started
	go func() { done <- request(t, g, "POST", "/repos/offline/fixture/issues", body).Code }()
	close(release)
	a, b := <-done, <-done
	if writes != 1 || !((a == 201 && b == 502) || (a == 502 && b == 201)) {
		t.Fatalf("creation authorization reused: writes=%d status=%d/%d", writes, a, b)
	}
}
func TestAcceptedMutationWithLostResponseDeniesQueuedWrite(t *testing.T) {
	writes, started, release := 0, make(chan struct{}), make(chan struct{})
	g := heldCreationGuard(t, &writes, started, release, func(w http.ResponseWriter) {
		conn, _, _ := w.(http.Hijacker).Hijack()
		conn.Close()
	})
	done := make(chan int, 2)
	go func() {
		done <- request(t, g, "POST", "/repos/offline/fixture/issues", `{"title":"Task","body":"source","labels":[],"assignees":[]}`).Code
	}()
	<-started
	go func() {
		done <- request(t, g, "POST", "/repos/offline/fixture/issues/12/comments", `{"body":"later"}`).Code
	}()
	close(release)
	a, b := <-done, <-done
	if writes != 1 || a != 502 || b != 502 || !g.MutationStarted() || g.Verdict() == nil {
		t.Fatalf("uncertain mutation replayed: writes=%d status=%d/%d verdict=%v", writes, a, b, g.Verdict())
	}
}

func TestProductionTLSProxyLanguageReadsAndRejections(t *testing.T) {
	for _, path := range []string{"/github/linguist/master/lib/linguist/languages.yml", "/unexpected"} {
		t.Run(path, func(t *testing.T) {
			calls := 0
			g := newGuard(Config{}, &http.Client{Transport: transportFunc(func(_ *http.Request) (*http.Response, error) {
				calls++
				return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(strings.NewReader("Shell: fixture"))}, nil
			})})
			pair, ca, err := scopedCertificate()
			if err != nil {
				t.Fatal(err)
			}
			g.certificate = pair
			s := httptest.NewServer(g)
			defer s.Close()
			proxy, _ := url.Parse(s.URL)
			roots := x509.NewCertPool()
			roots.AppendCertsFromPEM(ca)
			transport := &http.Transport{Proxy: http.ProxyURL(proxy), TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12}}
			defer transport.CloseIdleConnections()
			response, err := (&http.Client{Transport: transport, Timeout: 2 * time.Second}).Get("https://raw.githubusercontent.com" + path)
			if err != nil {
				t.Fatal(err)
			}
			defer response.Body.Close()
			body, err := io.ReadAll(response.Body)
			if path == "/unexpected" {
				if response.StatusCode != 502 || calls != 0 || g.Verdict() == nil || err != nil {
					t.Fatalf("rejection incomplete: status=%d calls=%d err=%v verdict=%v", response.StatusCode, calls, err, g.Verdict())
				}
			} else {
				if response.StatusCode != 200 || calls != 1 || string(body) != "Shell: fixture" || err != nil || g.Verdict() != nil {
					t.Fatalf("language TLS path failed: %d calls=%d body=%s err=%v verdict=%v", response.StatusCode, calls, body, err, g.Verdict())
				}
			}
		})
	}
}
func TestProductionTLSProxyRejectsUnexpectedDestination(t *testing.T) {
	g := newGuard(Config{}, nil)
	pair, _, err := scopedCertificate()
	if err != nil {
		t.Fatal(err)
	}
	g.certificate = pair
	r := httptest.NewRequest("CONNECT", "http://untrusted.invalid:443", nil)
	r.Host = "untrusted.invalid:443"
	w := httptest.NewRecorder()
	g.ServeHTTP(w, r)
	if w.Code != 502 || g.Verdict() == nil {
		t.Fatal("unexpected TLS destination accepted")
	}
}
