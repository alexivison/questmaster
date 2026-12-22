package hooks

import (
	"context"
	"os/exec"
	"regexp"
	"slices"
	"strconv"
	"time"
)

// claudeVersion is major, minor, patch.
type claudeVersion [3]int

// claudeVersionTimeout bounds "claude --version", which only hooks install and hooks
// status run, never a hook.
const claudeVersionTimeout = 3 * time.Second

var claudeVersionRE = regexp.MustCompile(`^(\d+)\.(\d+)\.(\d+)`)

type claudeEventSupport int

const (
	claudeEventSupported claudeEventSupport = iota
	claudeEventUnsupported
	claudeEventUnknown
)

// support reports whether a Claude of version, as it prints it, knows e's event.
func (e claudeEntry) support(version string) claudeEventSupport {
	if e.Since == (claudeVersion{}) {
		return claudeEventSupported
	}
	match := claudeVersionRE.FindStringSubmatch(version)
	if match == nil {
		return claudeEventUnknown
	}
	var have claudeVersion
	for i := range have {
		n, err := strconv.Atoi(match[i+1])
		if err != nil {
			return claudeEventUnknown
		}
		have[i] = n
	}
	if slices.Compare(have[:], e.Since[:]) < 0 {
		return claudeEventUnsupported
	}
	return claudeEventSupported
}

func (c *ClaudeInstaller) version() string {
	if c.Version == nil {
		return ""
	}
	return c.Version()
}

// ClaudeVersion runs "binary --version" and returns what it prints, or "" when it
// cannot be run in time.
func ClaudeVersion(binary string) string {
	if binary == "" {
		return ""
	}
	ctx, cancel := context.WithTimeout(context.Background(), claudeVersionTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, binary, "--version")
	cmd.WaitDelay = time.Second
	out, err := cmd.Output()
	if err != nil {
		return ""
	}
	return string(out)
}
