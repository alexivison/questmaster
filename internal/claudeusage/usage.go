//go:build linux || darwin

// Package claudeusage asks Claude Code for the account's plan usage, outside
// any session. It starts claude in print mode, sends one get_usage control
// request on stdin and reads the reply: no model is called, and no hooks,
// settings, MCP servers or transcript are involved. The request is
// undocumented, so every field of the reply is optional.
package claudeusage

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os/exec"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// timeout bounds one read. Claude 2.1.358 answers in about 1 s and exits
	// about 1 s later.
	timeout = 15 * time.Second
	// maxReplyBytes is how much of Claude's output is kept. The reply is one
	// line of about 35 KB.
	maxReplyBytes = 1 << 20
	requestID     = "questmaster-usage"
	request       = `{"type":"control_request","request_id":"` + requestID + `","request":{"subtype":"get_usage"}}` + "\n"
)

var args = []string{
	"-p",
	"--input-format", "stream-json",
	"--output-format", "stream-json",
	"--verbose",
	"--no-session-persistence",
	"--setting-sources", "",
	"--strict-mcp-config",
}

// signInVars are the CLAUDE* variables the child keeps: where Claude's config
// is, and what it needs to sign in and reach the account. Every other one
// describes a session this process may have been started from.
var signInVars = []string{
	"CLAUDE_CONFIG_DIR",
	"CLAUDE_CODE_OAUTH_TOKEN",
	"CLAUDE_CODE_CERT_STORE",
	"CLAUDE_CODE_CLIENT_CERT",
	"CLAUDE_CODE_CLIENT_KEY",
	"CLAUDE_CODE_CLIENT_KEY_PASSPHRASE",
}

// Options says which claude to run and where.
type Options struct {
	// Binary is the claude executable and Path the PATH it runs with.
	Binary string
	Path   string
	// Dir is the child's working directory, one that belongs to no project.
	Dir string
	// Env is the environment the child's is made from.
	Env []string
	// Timeout overrides the bound on the read; tests shorten it.
	Timeout time.Duration
}

// Fetch runs claude once and returns the plan usage it reports. Its errors are
// short reasons to show the user. The child is reaped before Fetch returns.
func Fetch(ctx context.Context, opts Options) (state.UsageReading, error) {
	limit := opts.Timeout
	if limit <= 0 {
		limit = timeout
	}
	ctx, cancel := context.WithTimeout(ctx, limit)
	defer cancel()

	cmd := exec.CommandContext(ctx, opts.Binary, args...)
	cmd.Dir = opts.Dir
	cmd.Env = childEnv(opts.Env, opts.Path)
	// The request and then end of input: Claude answers it and exits.
	cmd.Stdin = strings.NewReader(request)
	out := &head{limit: maxReplyBytes}
	cmd.Stdout = out
	// Its own process group, so a timeout takes what it started with it.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Cancel = func() error { return syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL) }
	cmd.WaitDelay = time.Second
	err := cmd.Run()
	if errors.Is(err, exec.ErrWaitDelay) {
		// A descendant still holds stdout, so the group is still ours.
		_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
	}

	// A reply counts even from a Claude that then had to be killed.
	reading, answered, replyErr := parseReply(out.data.Bytes())
	switch {
	case answered:
		return reading, replyErr
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		return reading, fmt.Errorf("claude did not answer in %s", limit)
	case cmd.Process == nil:
		return reading, fmt.Errorf("claude could not be started: %w", err)
	default:
		return reading, errors.New("claude exited without answering; it may need an update")
	}
}

// parseReply finds the reply to our request in Claude's output. answered is
// false when there is none.
func parseReply(output []byte) (reading state.UsageReading, answered bool, err error) {
	for line := range bytes.Lines(output) {
		var event struct {
			Type     string `json:"type"`
			Response struct {
				Subtype   string          `json:"subtype"`
				RequestID string          `json:"request_id"`
				Error     string          `json:"error"`
				Response  json.RawMessage `json:"response"`
			} `json:"response"`
		}
		if json.Unmarshal(line, &event) != nil || event.Type != "control_response" || event.Response.RequestID != requestID {
			continue
		}
		if event.Response.Subtype != "success" {
			if strings.HasPrefix(event.Response.Error, "Unsupported control request") {
				return reading, true, errors.New("this claude cannot report usage; it may need an update")
			}
			return reading, true, errors.New("claude could not read the usage")
		}
		reading, err = parseUsage(event.Response.Response)
		return reading, true, err
	}
	return reading, false, nil
}

type window struct {
	// Utilization is 0-100 here; rate_limit_event's is 0-1.
	Utilization *float64 `json:"utilization"`
	ResetsAt    *string  `json:"resets_at"`
}

func (w *window) sample() *state.UsageSample {
	if w == nil || w.Utilization == nil || w.ResetsAt == nil {
		return nil
	}
	resets, err := time.Parse(time.RFC3339, *w.ResetsAt)
	if err != nil {
		return nil
	}
	return &state.UsageSample{UsedPercent: *w.Utilization, ResetsAt: resets.Unix()}
}

func parseUsage(data []byte) (state.UsageReading, error) {
	var usage struct {
		Available  *bool `json:"rate_limits_available"`
		RateLimits *struct {
			FiveHour *window `json:"five_hour"`
			SevenDay *window `json:"seven_day"`
		} `json:"rate_limits"`
	}
	if err := json.Unmarshal(data, &usage); err != nil {
		return state.UsageReading{}, errors.New("claude's usage reply could not be read")
	}
	if usage.Available != nil && !*usage.Available {
		return state.UsageReading{}, errors.New("claude has no plan usage to report; is it signed in to a plan?")
	}
	var reading state.UsageReading
	if usage.RateLimits != nil {
		reading.FiveHour, reading.Weekly = usage.RateLimits.FiveHour.sample(), usage.RateLimits.SevenDay.sample()
	}
	if reading.FiveHour == nil && reading.Weekly == nil {
		return reading, errors.New("claude reported no usage figures")
	}
	return reading, nil
}

// childEnv is env without what would make the child look like a Questmaster or
// Claude session, or reach a tmux server, and with path as its PATH.
func childEnv(env []string, path string) []string {
	out := make([]string, 0, len(env)+1)
	for _, kv := range env {
		key, _, _ := strings.Cut(kv, "=")
		if key == "PATH" || strings.HasPrefix(key, "QUESTMASTER_") || strings.HasPrefix(key, "TMUX") ||
			(strings.HasPrefix(key, "CLAUDE") && !slices.Contains(signInVars, key)) {
			continue
		}
		out = append(out, kv)
	}
	return append(out, "PATH="+path)
}

// head keeps the first limit bytes written to it and drops the rest, so a
// chatty child is neither held in memory nor blocked. The buffer is a field,
// not embedded: its ReadFrom would let a copy pass the limit by.
type head struct {
	data  bytes.Buffer
	limit int
}

func (h *head) Write(data []byte) (int, error) {
	if room := h.limit - h.data.Len(); room > 0 {
		h.data.Write(data[:min(len(data), room)])
	}
	return len(data), nil
}
