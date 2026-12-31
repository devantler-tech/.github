package main

import (
	"fmt"
	"os"
	"strings"
	"testing"
)

func TestStatusPolicyConfig(t *testing.T) {
	t.Chdir(t.TempDir())
	for path, config := range map[string]string{
		"lychee.toml": `"accept" = [ # The same status ranges as KSail.
  "100..=103", "200..=299", '403', "415", "429", "502..=504",
]
`,
		"first.toml":   `accept = ["500"]`,
		"second.toml":  `accept = ["503"]`,
		"other.toml":   `host_concurrency = 2`,
		"empty.toml":   `accept = []`,
		"--accept=500": "# An input after the argument terminator\n",
	} {
		if err := os.WriteFile(path, []byte(config), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	for _, test := range []struct {
		name string
		code int
		want verdict
		args []string
	}{
		{"default TOML accepts 502", 502, working, nil},
		{"default TOML rejects 500", 500, broken, nil},
		{"explicit config replaces the default file", 500, unavailable, []string{"-c", "other.toml"}},
		{"later config inherits accept", 500, working, []string{"-cfirst.toml", "--config=other.toml"}},
		{"later config replaces accept", 500, broken, []string{"--config", "first.toml", "-c=second.toml"}},
		{"empty accept replaces earlier policy", 500, broken, []string{"-cfirst.toml", "-cempty.toml"}},
		{"empty accept rejects success codes", 200, broken, []string{"-cempty.toml"}},
		{"CLI replaces all configs", 500, working, []string{"-a", "500", "--config", "second.toml"}},
		{"explicit built-in accept overrides TOML", 500, broken, []string{"-cfirst.toml", "--accept=100..=103,200..=299"}},
		{"an option after the terminator is an input", 500, broken, []string{"--", "--accept=500"}},
	} {
		t.Run(test.name, func(t *testing.T) { expectStatusPolicy(t, test.code, test.want, test.args...) })
	}
}

func TestStatusPolicyCLI(t *testing.T) {
	t.Parallel()
	for _, test := range []struct {
		name string
		code int
		want verdict
		args []string
	}{
		{"default server error warns", 500, unavailable, nil},
		{"accepted client error works", 404, working, []string{"--accept", "200..=299, 404"}},
		{"forbidden remains an availability warning", 403, unavailable, []string{"-a=200"}},
		{"rejected success code fails", 204, broken, []string{"-a200..204"}},
		{"open upper end includes its start", 500, working, []string{"-qa500.."}},
		{"open lower end excludes its bound", 500, broken, []string{"--accept=..500"}},
		{"open lower end includes its bound", 500, working, []string{"--accept=..=500"}},
	} {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			expectStatusPolicy(t, test.code, test.want, test.args...)
		})
	}
}

// Test both Lychee's first answer and the wrapper's answer after a dropped connection.
func expectStatusPolicy(t *testing.T, code int, want verdict, args ...string) {
	t.Helper()
	document := "<" + answering(t, code) + ">\n<" + answeringOnRetry(t, code) + ">"
	status, output := check(t, document, args...)
	if !strings.Contains(output, fmt.Sprintf("second try: %d ", code)) {
		t.Fatalf("expected a retry that reached HTTP %d, exit %d:\n%s", code, status, output)
	}
	counts := [3]int{strings.Count(output, "Broken link: "), strings.Count(output, "Link not checked: "), strings.Count(output, "Worked on the second try: ")}
	wantCounts, wantStatus := [3]int{}, 0
	switch want {
	case broken:
		wantCounts[broken], wantStatus = 2, 2
	case unavailable:
		wantCounts[unavailable] = 2
	case working:
		wantCounts[working] = 1
	}
	if status != wantStatus || counts != wantCounts {
		t.Fatalf("exit %d, want %d with broken, unavailable, and recovered counts %v:\n%s", status, wantStatus, wantCounts, output)
	}
}
