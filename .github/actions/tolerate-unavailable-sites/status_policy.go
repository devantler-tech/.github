// Package main applies repository-selected status codes to Lychee retries.
package main

import (
	"errors"
	"fmt"
	"io/fs"
	"net/http"
	"slices"
	"strconv"
	"strings"

	"github.com/BurntSushi/toml"
)

type statusRange struct{ first, last int }

// A nil policy means the repository left Lychee's accept option unset.
type statusPolicy []statusRange

// Lychee has already validated the arguments and selected config files. Its CLI accept
// option overrides TOML, and the last config that sets accept replaces the earlier values.
func readStatusPolicy(args []string) (statusPolicy, error) {
	var configs []string
	for index := 0; index < len(args) && args[index] != "--"; index++ {
		name, value, attached := strings.Cut(args[index], "=")
		if strings.HasPrefix(name, "-") && !strings.HasPrefix(name, "--") {
			// Clap allows switches like -v before a short option that takes a value.
			short := strings.TrimLeft(args[index][1:], "Eqinv")
			if short != "" {
				name, value, attached = "-"+short[:1], strings.TrimPrefix(short[1:], "="), len(short) > 1
			}
		}
		if !slices.Contains([]string{"--accept", "-a", "--config", "-c"}, name) {
			continue
		}
		if !attached {
			index++
			if index == len(args) {
				return nil, fmt.Errorf("missing value for Lychee option %s", name)
			}
			value = args[index]
		}
		if name == "--accept" || name == "-a" {
			return parseStatusPolicy(strings.Split(value, ","))
		}
		configs = append(configs, value)
	}

	implicit := len(configs) == 0
	if implicit {
		configs = []string{"lychee.toml"}
	}
	for _, path := range slices.Backward(configs) {
		var config map[string]toml.Primitive
		metadata, err := toml.DecodeFile(path, &config)
		if implicit && errors.Is(err, fs.ErrNotExist) {
			return nil, nil
		}
		if err != nil {
			return nil, fmt.Errorf("read Lychee configuration %q: %w", path, err)
		}
		if accept, exists := config["accept"]; exists {
			var values []string
			if err := metadata.PrimitiveDecode(accept, &values); err != nil {
				return nil, fmt.Errorf("read Lychee accept policy in %q: %w", path, err)
			}
			return parseStatusPolicy(values)
		}
	}
	return nil, nil
}

func parseStatusPolicy(values []string) (statusPolicy, error) {
	policy := make(statusPolicy, 0, len(values))
	for _, value := range values {
		codes, err := parseStatusRange(strings.TrimSpace(value))
		if err != nil {
			return nil, fmt.Errorf("invalid Lychee accept range %q: %w", value, err)
		}
		policy = append(policy, codes)
	}
	return policy, nil
}

func parseStatusRange(value string) (statusRange, error) {
	start, end, isRange := strings.Cut(value, "..")
	if !isRange {
		code, err := strconv.Atoi(start)
		return statusRange{code, code}, err
	}
	codes := statusRange{100, 999}
	if start != "" {
		first, err := strconv.Atoi(start)
		if err != nil {
			return statusRange{}, err
		}
		codes.first = first
	}
	if end != "" {
		digits, inclusive := strings.CutPrefix(end, "=")
		last, err := strconv.Atoi(digits)
		if err != nil {
			return statusRange{}, err
		}
		if !inclusive {
			last--
		}
		codes.last = last
	}
	return codes, nil
}

func (policy statusPolicy) retryCode(code int) verdict {
	result := judgeCode(code)
	if policy == nil {
		return result
	}
	if slices.ContainsFunc(policy, func(codes statusRange) bool { return code >= codes.first && code <= codes.last }) {
		return working
	}
	if result == working || code >= http.StatusInternalServerError {
		return broken
	}
	return result
}
