package main

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// These tests run the real Lychee against local servers. CI runs them inside both MegaLinter
// images, so a new Lychee version that words its report differently fails here first.

func check(t *testing.T, document string, args ...string) (int, string) {
	t.Helper()
	return checkThrough(t, http.DefaultTransport, document, args...)
}

func checkThrough(t *testing.T, transport http.RoundTripper, document string, args ...string) (int, string) {
	t.Helper()
	if _, err := exec.LookPath("lychee"); err != nil {
		if os.Getenv("REQUIRE_LYCHEE") != "" {
			t.Fatal(err)
		}
		t.Skip("lychee is not installed")
	}
	file := filepath.Join(t.TempDir(), "links.md")
	if err := os.WriteFile(file, []byte("# Links\n\n"+document+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	var out bytes.Buffer
	status := run(append(append([]string{"--format", "detailed", "--no-progress"}, args...), file), &out, &out, transport, filepath.Join(filepath.Dir(file), "unchecked-links"))
	return status, out.String()
}

func expect(t *testing.T, document string, failures int, wanted string, args ...string) {
	t.Helper()
	status, output := check(t, document, args...)
	wantStatus := 0
	if failures > 0 {
		wantStatus = 2
	}
	if status != wantStatus || !strings.Contains(output, fmt.Sprintf("Errors............%d\n", failures)) ||
		!strings.Contains(output, wanted) {
		t.Fatalf("exit %d, want %d with %d errors and %q in:\n%s", status, wantStatus, failures, wanted, output)
	}
}

func answering(t *testing.T, code int) string {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(code) }))
	t.Cleanup(server.Close)
	return server.URL + "/page"
}

// connecting starts a server that handles every raw connection with handle.
func connecting(t *testing.T, handle func(net.Conn)) string {
	t.Helper()
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	go func() {
		for {
			connection, err := listener.Accept()
			if err != nil {
				return
			}
			go handle(connection)
		}
	}()
	return listener.Addr().String()
}

func hanging(t *testing.T) string {
	t.Helper()
	done := make(chan struct{})
	t.Cleanup(func() { close(done) })
	return "http://" + connecting(t, func(connection net.Conn) { <-done; _ = connection.Close() }) + "/hangs"
}

func TestAnswers(t *testing.T) {
	t.Parallel()
	for code, blocks := range map[int]bool{
		200: false, 401: true, 403: false, 404: true, 405: true, 408: false, 410: true, 415: false,
		429: false, 500: false, 502: false, 503: false, 504: false, 520: false,
	} {
		t.Run(fmt.Sprint(code), func(t *testing.T) {
			t.Parallel()
			failures, wanted := 0, "Link not checked"
			switch {
			case blocks:
				failures, wanted = 1, "Broken link"
			case code == 200:
				wanted = "Checked 1 links."
			}
			expect(t, "<"+answering(t, code)+">", failures, wanted)
		})
	}
}

func TestLinksThatAreWrongBlock(t *testing.T) {
	t.Parallel()
	secure := httptest.NewUnstartedServer(http.NotFoundHandler())
	secure.StartTLS()
	t.Cleanup(secure.Close)
	loop := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, r.URL.Path, http.StatusFound)
	}))
	t.Cleanup(loop.Close)
	// Lychee looks for headings only in a page that is served as HTML.
	page := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		_, _ = io.WriteString(w, "<h1 id=\"present\">Page</h1>")
	}))
	t.Cleanup(page.Close)
	for name, document := range map[string]string{
		"invalid certificate":   "<" + secure.URL + "/page>",
		"endless redirects":     "<" + loop.URL + "/page>",
		"missing file":          "[file](missing.md)",
		"missing heading":       "[heading](#missing)",
		"missing heading there": "<" + page.URL + "/#present> <" + page.URL + "/#missing>",
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			expect(t, document, 1, "Broken link", "--include-fragments")
		})
	}
}

func TestSitesThatDoNotAnswerWarn(t *testing.T) {
	t.Parallel()
	hangUp := connecting(t, func(connection net.Conn) {
		_, _ = connection.Read(make([]byte, 64))
		_ = connection.Close()
	})
	refuseTLS := connecting(t, func(connection net.Conn) {
		_, _ = connection.Read(make([]byte, 64))
		_, _ = connection.Write([]byte{21, 3, 3, 0, 2, 2, 40}) // the TLS alert "handshake failure"
		_ = connection.Close()
	})
	for name, address := range map[string]string{
		"connection refused":  "http://127.0.0.1:1/page",
		"connection dropped":  "http://" + hangUp + "/page",
		"TLS handshake fails": "https://" + refuseTLS + "/page",
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			expect(t, "<"+address+">", 0, "Link not checked")
		})
	}
}

// A name server that says "no such name" is the only sign of a misspelt host name.
func TestHostNames(t *testing.T) {
	t.Parallel()
	for name, failure := range map[string]net.DNSError{
		"Broken link":      {Err: "no such host", IsNotFound: true},
		"Link not checked": {Err: "server misbehaving", IsTemporary: true},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			transport := &http.Transport{DialContext: func(context.Context, string, string) (net.Conn, error) {
				return nil, &failure
			}}
			status, output := checkThrough(t, transport, "<https://no-such-host.devantler-tech-link-check.com/page>")
			if !strings.Contains(output, name) || (status != 0) != failure.IsNotFound {
				t.Fatalf("exit %d:\n%s", status, output)
			}
		})
	}
}

// KSail lets time-outs pass in its lychee.toml. Lychee then passes and still counts them.
func TestAcceptedTimeouts(t *testing.T) {
	t.Parallel()
	expect(t, "<"+hanging(t)+">", 0, "Link not checked", "--accept-timeouts=true", "--timeout", "1")
}

func TestAnswerTheRepositoryDoesNotAccept(t *testing.T) {
	t.Parallel()
	expect(t, "<"+answering(t, http.StatusOK)+">", 1, "Broken link", "--accept", "204")
}

// A host name that does not exist is found even when hanging sites use up the whole budget.
func TestMissingHostIsAskedBeforeHangingSites(t *testing.T) {
	t.Parallel()
	links := []link{}
	for page := range 200 {
		links = append(links, entry(fmt.Sprintf("https://hangs.example/%d", page), "Timeout"))
	}
	links = append(links, entry("https://missing.example/", "Network error: x"))
	transport := &http.Transport{DialContext: func(ctx context.Context, _, address string) (net.Conn, error) {
		if strings.HasPrefix(address, "missing.") {
			return nil, &net.DNSError{Err: "no such host", IsNotFound: true}
		}
		<-ctx.Done()
		return nil, ctx.Err()
	}}
	var out bytes.Buffer
	failures, _ := judge(report{TimeoutMap: map[string][]link{"a.md": links}}, &out, transport, 100*time.Millisecond)
	if failures != 1 || !strings.Contains(out.String(), "no time left for a second try") {
		t.Fatalf("%d failures:\n%s", failures, out.String())
	}
}

// Without a second try, nothing tells a silent site from a host name that does not exist.
func TestLinkThatWasNeverAsked(t *testing.T) {
	t.Parallel()
	for text, want := range map[string]int{"Network error: x": 1, "Timeout": 0} {
		rows := map[string][]link{"a.md": {entry("https://site.example/", text)}}
		var out bytes.Buffer
		if failures, _ := judge(report{ErrorMap: rows}, &out, http.DefaultTransport, 0); failures != want {
			t.Errorf("%s: %d failures:\n%s", text, failures, out.String())
		}
	}
}

func entry(address, text string) link {
	result := link{URL: address}
	result.Status.Text = text
	return result
}

// Many links to a site that never answers must not use up MegaLinter's limit of five minutes.
func TestHangingSiteDoesNotHoldUpTheScan(t *testing.T) {
	t.Parallel()
	address := hanging(t)
	var document strings.Builder
	for page := range 20 {
		fmt.Fprintf(&document, "<%s/%d>\n", address, page)
	}
	started := time.Now()
	expect(t, document.String()+"<"+answering(t, http.StatusNotFound)+">", 1, "Broken link")
	if took := time.Since(started); took > 3*time.Minute {
		t.Fatalf("the scan took %s", took)
	}
}

func TestSecondTryDecides(t *testing.T) {
	t.Parallel()
	for code, wanted := range map[int]string{200: "Worked on the second try", 404: "Broken link"} {
		t.Run(fmt.Sprint(code), func(t *testing.T) {
			t.Parallel()
			var asked atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
				if asked.Add(1) == 1 {
					panic(http.ErrAbortHandler) // drops the connection without an answer
				}
				w.WriteHeader(code)
			}))
			t.Cleanup(server.Close)
			failures := 0
			if code == http.StatusNotFound {
				failures = 1
			}
			expect(t, "<"+server.URL+"/page>", failures, wanted)
		})
	}
}

// Lychee asks an address once and calls every repeated link to it "cached", without the reason.
func TestRepeatedLinkIsJudgedLikeTheFirst(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct{ live, cached, failures int }{
		"site is back":               {live: http.StatusOK},
		"page is gone":               {live: http.StatusNotFound, failures: 2},
		"site refused the first try": {live: http.StatusOK, cached: http.StatusForbidden},
		"page was gone at first":     {live: http.StatusOK, cached: http.StatusNotFound, failures: 1},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			address := answering(t, test.live)
			repeated := entry(address, "Error (cached)")
			repeated.Status.Code = test.cached
			rows := map[string][]link{"a.md": {entry(address, "Network error: x"), repeated}}
			var out bytes.Buffer
			if failures, _ := judge(report{ErrorMap: rows}, &out, http.DefaultTransport, askBudget); failures != test.failures {
				t.Fatalf("%d failures, want %d:\n%s", failures, test.failures, out.String())
			}
		})
	}
}

// A page that answers on the second try can still lack the heading.
func TestSecondTryDoesNotReadHeadings(t *testing.T) {
	t.Parallel()
	server := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	t.Cleanup(server.Close)
	rows := map[string][]link{"a.md": {entry(server.URL+"/#heading", "Network error: x")}}
	var out bytes.Buffer
	failures, unchecked := judge(report{ErrorMap: rows}, &out, http.DefaultTransport, askBudget)
	if failures != 0 || len(unchecked) != 1 {
		t.Fatalf("%d failures, %d unchecked:\n%s", failures, len(unchecked), out.String())
	}
}

// A later step shows this file, so it holds every link nobody could check and no other.
func TestUncheckedLinksAreKept(t *testing.T) {
	t.Parallel()
	links := []link{entry("https://site.example/gone", "x"), entry("https://site.example/busy", "x")}
	links[0].Status.Code, links[1].Status.Code = http.StatusNotFound, http.StatusServiceUnavailable
	path := filepath.Join(t.TempDir(), "unchecked-links")
	for range 2 { // MegaLinter can start the check more than once
		failures, unchecked := judge(report{ErrorMap: map[string][]link{"a.md": links}}, io.Discard, http.DefaultTransport, askBudget)
		if failures != 1 {
			t.Fatalf("%d failures", failures)
		}
		if err := note(path, unchecked); err != nil {
			t.Fatal(err)
		}
	}
	want := strings.Repeat("Link not checked: \"https://site.example/busy\" in \"a.md\": \"x\"\n", 2)
	if got, err := os.ReadFile(path); err != nil || string(got) != want {
		t.Fatalf("%v:\n%s", err, got)
	}
	if err := note(filepath.Join(path, "missing"), []string{"x"}); err == nil {
		t.Fatal("a list that could not be written was not noticed")
	}
}

func TestReportsThatCannotBeTrusted(t *testing.T) {
	t.Parallel()
	const good = `{"total":1,"errors":1,"timeouts":0,"timeout_map":{},"error_map":{"a.md":[{"url":"http://a/","status":{"text":"x"}}]}}`
	if _, err := parse([]byte(good), false); err != nil {
		t.Fatal(err)
	}
	for name, data := range map[string]string{
		"empty":          "",
		"cut off":        good[:len(good)-2],
		"no total":       strings.Replace(good, `"total":1,`, "", 1),
		"no timeouts":    strings.Replace(good, `"timeouts":0,`, "", 1),
		"fewer listed":   strings.Replace(good, `"errors":1`, `"errors":2`, 1),
		"nothing wrong":  `{"total":1,"errors":0,"timeouts":0,"timeout_map":{},"error_map":{}}`,
		"lost results":   strings.Replace(good, `"errors":1`, `"errors":0`, 1),
		"missing map":    strings.Replace(good, `"timeout_map":{},`, "", 1),
		"no address":     strings.Replace(good, "http://a/", "", 1),
		"no explanation": strings.Replace(good, `"text":"x"`, `"text":""`, 1),
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if _, err := parse([]byte(data), false); err == nil {
				t.Fatal("accepted")
			}
		})
	}
	if _, err := parse([]byte(good), true); err == nil {
		t.Fatal("accepted errors from a scan that passed")
	}
}

func TestFailedScanFails(t *testing.T) {
	t.Parallel()
	if status, output := check(t, "text", "--no-such-option"); status == 0 || strings.Contains(output, "Errors....") {
		t.Fatalf("exit %d:\n%s", status, output)
	}
}
