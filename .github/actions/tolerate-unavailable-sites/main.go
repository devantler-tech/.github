// Command tolerate-unavailable-sites runs Lychee and fails only for links that are wrong.
//
// A site that refuses automated visitors, limits them, or does not answer says nothing about
// the link, so it gives a warning. A page that is gone, a host name that does not exist, an
// invalid certificate and a missing file are errors in the link and still fail the check.
package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	// Together these keep the second look well inside MegaLinter's limit for one linter.
	askTimeout  = 10 * time.Second
	askBudget   = 45 * time.Second
	askParallel = 16
	maxHops     = 10
)

var errRedirects = errors.New("too many redirects")

// Lychee starts the text of a result with one of these when a site gave no complete answer. The last
// one repeats the result of an address that was asked before, so without a code nobody answered then.
var noAnswer = []string{"Network error", "Failed to read response body", "Timeout", "Error (cached)"}

type link struct {
	URL    string `json:"url"`
	Status struct {
		Code int    `json:"code"`
		Text string `json:"text"`
	} `json:"status"`
}

type report struct {
	Total      *int              `json:"total"`
	Errors     *int              `json:"errors"`
	Timeouts   *int              `json:"timeouts"`
	ErrorMap   map[string][]link `json:"error_map"`
	TimeoutMap map[string][]link `json:"timeout_map"`
}

type verdict int

const (
	broken verdict = iota
	unavailable
	working
)

func main() {
	notes, err := uncheckedLinks()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr, http.DefaultTransport, notes))
}

// uncheckedLinks is the file next to this program that lists the links nobody could check.
// MegaLinter hides the output of a check that passes, so a later step reads this file.
func uncheckedLinks() (string, error) {
	self, err := os.Executable()
	return filepath.Join(filepath.Dir(self), "unchecked-links"), err
}

func run(args []string, out, diagnostics io.Writer, transport http.RoundTripper, notes string) int {
	if passThrough(args) {
		return execute(args, out, diagnostics)
	}

	var data bytes.Buffer
	args = lycheeArguments(args)
	status := execute(args, &data, diagnostics)
	// 0 means that every link worked and 2 that some did not. Anything else is no result.
	if status != 0 && status != 2 {
		fmt.Fprintf(diagnostics, "Lychee stopped before it reported its results (exit %d).\n", status)
		return max(status, 1)
	}

	scan, err := parse(data.Bytes(), status == 0)
	if err != nil {
		fmt.Fprintln(diagnostics, err)
		return 1
	}

	var policy statusPolicy
	if *scan.Errors > 0 || *scan.Timeouts > 0 {
		policy, err = readStatusPolicy(args)
		if err != nil {
			fmt.Fprintln(diagnostics, err)
			return 1
		}
	}
	failures, unchecked := judge(scan, out, transport, askBudget, policy)
	if err := note(notes, unchecked); err != nil {
		fmt.Fprintln(diagnostics, err)
		return 1
	}
	fmt.Fprintf(out, "Checked %d links.\n", *scan.Total)
	// MegaLinter reads the number of errors from this line.
	fmt.Fprintf(out, "Errors............%d\n", failures)
	if failures > 0 {
		return 2
	}
	return 0
}

// note adds to the file, because MegaLinter can start this command more than once.
func note(path string, lines []string) error {
	if len(lines) == 0 {
		return nil
	}
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return err
	}
	_, err = io.WriteString(file, strings.Join(lines, ""))
	return errors.Join(err, file.Close())
}

func passThrough(args []string) bool {
	return slices.ContainsFunc(args, func(arg string) bool {
		return slices.Contains([]string{"--help", "-h", "--version", "-V", "--dump"}, arg)
	})
}

// lycheeArguments asks for a report this command can read, and for short waits: a site that
// does not answer no longer fails the check, and judge asks it once more anyway. Lychee
// refuses a repeated option, so the arguments a repository passes itself are left alone. The
// same settings in a lychee.toml are replaced.
func lycheeArguments(args []string) []string {
	kept := []string{"--format", "json"}
	for _, limit := range [][]string{{"--timeout", "15", "-t"}, {"--max-retries", "0"}} {
		if !slices.ContainsFunc(args, func(arg string) bool {
			return arg == limit[0] || strings.HasPrefix(arg, limit[0]+"=") || slices.Contains(limit[2:], arg)
		}) {
			kept = append(kept, limit[:2]...)
		}
	}
	for index := 0; index < len(args); index++ {
		switch {
		case args[index] == "--format" || args[index] == "-f":
			index++
		case strings.HasPrefix(args[index], "--format="):
		default:
			kept = append(kept, args[index])
		}
	}
	return kept
}

// lychee finds the real program. This one has the same name, so that a repository's own link
// check command can put it first on its PATH, and must not start itself.
func lychee() (string, error) {
	self, err := os.Executable()
	if err != nil {
		return "", err
	}
	own, err := os.Stat(self)
	if err != nil {
		return "", err
	}
	for _, directory := range filepath.SplitList(os.Getenv("PATH")) {
		found, err := exec.LookPath(filepath.Join(directory, "lychee"))
		if err != nil {
			continue
		}
		if other, err := os.Stat(found); err == nil && !os.SameFile(own, other) {
			return found, nil
		}
	}
	return "", errors.New("lychee is not installed")
}

func execute(args []string, out, diagnostics io.Writer) int {
	program, err := lychee()
	if err != nil {
		fmt.Fprintln(diagnostics, err)
		return 1
	}
	command := exec.Command(program, args...)
	command.Stdin, command.Stdout, command.Stderr = os.Stdin, out, diagnostics
	err = command.Run()
	var exit *exec.ExitError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &exit) && exit.ExitCode() > 0:
		return exit.ExitCode()
	default:
		fmt.Fprintln(diagnostics, err)
		return 1
	}
}

func parse(data []byte, passed bool) (report, error) {
	var scan report
	if err := json.Unmarshal(data, &scan); err != nil {
		return report{}, fmt.Errorf("invalid Lychee report: %w", err)
	}
	if scan.Total == nil || !complete(scan.Errors, scan.ErrorMap) || !complete(scan.Timeouts, scan.TimeoutMap) ||
		// A repository can let time-outs pass, so only errors contradict a scan that passed.
		(passed && *scan.Errors > 0) || (!passed && *scan.Errors == 0 && *scan.Timeouts == 0) {
		return report{}, errors.New("incomplete or contradictory Lychee report")
	}
	return scan, nil
}

func complete(count *int, rows map[string][]link) bool {
	if count == nil || rows == nil {
		return false
	}
	results := 0
	for _, links := range rows {
		results += len(links)
		if len(links) == 0 || slices.ContainsFunc(links, func(entry link) bool {
			return entry.URL == "" || entry.Status.Text == ""
		}) {
			return false
		}
	}
	return results == *count
}

// judge prints every link that did not work. It returns how many of them are wrong, and a line
// for each one that could not be checked.
func judge(scan report, out io.Writer, transport http.RoundTripper, budget time.Duration, policy statusPolicy) (int, []string) {
	// Links without a connection go first: only they can hide a host name that does not exist.
	var unanswered, timedOut []string
	for _, rows := range []map[string][]link{scan.ErrorMap, scan.TimeoutMap} {
		for _, links := range rows {
			for _, entry := range links {
				switch {
				case !entry.unanswered():
				case entry.timedOut():
					timedOut = append(timedOut, entry.URL)
				default:
					unanswered = append(unanswered, entry.URL)
				}
			}
		}
	}
	second := askAll(append(unanswered, timedOut...), transport, budget, policy)

	failures := 0
	var lines, unchecked []string
	for _, rows := range []map[string][]link{scan.ErrorMap, scan.TimeoutMap} {
		for source, links := range rows {
			for _, entry := range links {
				result, reason := judgeCode(entry.Status.Code), entry.Status.Text
				if result == working || (policy != nil && entry.Status.Code >= http.StatusInternalServerError) {
					// The repository's own settings do not accept this answer.
					result = broken
				}
				if entry.unanswered() {
					if answer, asked := second[entry.URL]; asked {
						result, reason = answer.verdict, reason+" / second try: "+answer.reason
					} else {
						reason += " / no time left for a second try"
						if entry.timedOut() {
							result = unavailable
						}
					}
				}
				label := "Link not checked"
				switch result {
				case working:
					label = "Worked on the second try"
				case broken:
					label = "Broken link"
					failures++
				}
				// Quoted, so that a link or a server cannot add lines to the log.
				line := fmt.Sprintf("%s: %q in %q: %q\n", label, entry.URL, source, reason)
				lines = append(lines, line)
				if result == unavailable {
					unchecked = append(unchecked, line)
				}
			}
		}
	}
	slices.Sort(lines)
	slices.Sort(unchecked)
	fmt.Fprint(out, strings.Join(lines, ""))
	return failures, unchecked
}

func (entry link) timedOut() bool {
	return strings.HasPrefix(entry.Status.Text, "Timeout")
}

// unanswered reports whether Lychee got no answer at all from a web address. Everything else
// without a code is a mistake in the link itself, such as a missing file or heading.
func (entry link) unanswered() bool {
	address, err := url.Parse(entry.URL)
	if err != nil || address.Hostname() == "" || (address.Scheme != "https" && address.Scheme != "http") {
		return false
	}
	return entry.Status.Code == 0 && slices.ContainsFunc(noAnswer, func(start string) bool {
		return strings.HasPrefix(entry.Status.Text, start)
	})
}

func judgeCode(code int) verdict {
	switch {
	case code >= 200 && code < 300:
		return working
	case code == http.StatusForbidden, code == http.StatusRequestTimeout, code == http.StatusUnsupportedMediaType,
		code == http.StatusTooManyRequests, code >= http.StatusInternalServerError:
		return unavailable
	default:
		return broken
	}
}

type answer struct {
	verdict verdict
	reason  string
}

// askAll asks every target once, in order. A target it had no time for has no answer.
func askAll(targets []string, transport http.RoundTripper, budget time.Duration, policy statusPolicy) map[string]answer {
	ctx, cancel := context.WithTimeout(context.Background(), budget)
	defer cancel()
	client := &http.Client{
		Transport: transport,
		Timeout:   askTimeout,
		CheckRedirect: func(_ *http.Request, via []*http.Request) error {
			if len(via) >= maxHops {
				return errRedirects
			}
			return nil
		},
	}

	answers := make(map[string]answer, len(targets))
	var lock sync.Mutex
	var group sync.WaitGroup
	slots := make(chan struct{}, askParallel)
	seen := make(map[string]bool, len(targets))
	for _, target := range targets {
		if seen[target] {
			continue
		}
		seen[target] = true
		slots <- struct{}{}
		if ctx.Err() != nil {
			break
		}
		group.Add(1)
		go func() {
			defer group.Done()
			defer func() { <-slots }()
			result := ask(ctx, client, target, policy)
			lock.Lock()
			defer lock.Unlock()
			answers[target] = result
		}()
	}
	group.Wait()
	return answers
}

func ask(ctx context.Context, client *http.Client, target string, policy statusPolicy) answer {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if err != nil {
		return answer{broken, err.Error()}
	}
	request.Header.Set("User-Agent", "devantler-tech-link-check")
	response, err := client.Do(request)
	if err != nil {
		return answer{judgeError(err), err.Error()}
	}
	defer response.Body.Close()
	result := answer{policy.retryCode(response.StatusCode), response.Status}
	if result.verdict == working && request.URL.Fragment != "" && !provesFragment(response, request.URL.Fragment) {
		return answer{unavailable, result.reason + ", but its fragment could not be verified"}
	}
	return result
}

func judgeError(err error) verdict {
	var certificate *tls.CertificateVerificationError
	var name *net.DNSError
	switch {
	case errors.As(err, &certificate), errors.Is(err, errRedirects):
		return broken
	case errors.As(err, &name) && name.IsNotFound:
		return broken
	default:
		return unavailable
	}
}
