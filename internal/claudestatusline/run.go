//go:build linux || darwin

package claudestatusline

import (
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"os/exec"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// maxInputBytes bounds the status input held to read the quota from it; a
	// longer one still reaches the user's line whole.
	maxInputBytes = 1 << 20
	// runningEnv marks the user's command and everything it starts, so a line
	// that leads back here stops instead of running itself.
	runningEnv = "QUESTMASTER_STATUSLINE"
	// recordWait is the longest the exit waits for the reading to be stored.
	recordWait = 500 * time.Millisecond
)

type statusInput struct {
	Workspace struct {
		ProjectDir string `json:"project_dir"`
	} `json:"workspace"`
	// RateLimits is read on its own, so that a shape change in it cannot cost
	// the project directory.
	RateLimits json.RawMessage `json:"rate_limits"`
}

type statusWindow struct {
	UsedPercentage *float64 `json:"used_percentage"`
	ResetsAt       *float64 `json:"resets_at"`
}

func (w *statusWindow) sample() *state.UsageSample {
	if w == nil || w.UsedPercentage == nil || w.ResetsAt == nil {
		return nil
	}
	return &state.UsageSample{UsedPercent: *w.UsedPercentage, ResetsAt: int64(*w.ResetsAt)}
}

// usageReading reads rate_limits, which is null until Claude's first reply and
// can lack either window.
func usageReading(rateLimits json.RawMessage) state.UsageReading {
	var limits struct {
		FiveHour *statusWindow `json:"five_hour"`
		SevenDay *statusWindow `json:"seven_day"`
	}
	if json.Unmarshal(rateLimits, &limits) != nil {
		return state.UsageReading{}
	}
	return state.UsageReading{FiveHour: limits.FiveHour.sample(), Weekly: limits.SevenDay.sample()}
}

// Run is one status line run: it records the quota in Claude's input under
// stateRoot, then runs the user's own status line with the same input, output
// and error streams, and returns its exit status. Recording is silent: nothing
// about it can change what the user's line shows.
func Run(stdin io.Reader, stdout, stderr io.Writer, stateRoot string) int {
	if os.Getenv(runningEnv) != "" {
		return 0
	}
	head, _ := io.ReadAll(io.LimitReader(stdin, maxInputBytes+1))
	var input statusInput
	var passed io.Reader = bytes.NewReader(head)
	if len(head) > maxInputBytes {
		passed = io.MultiReader(passed, stdin)
	} else {
		_ = json.Unmarshal(head, &input)
	}

	recorded := make(chan struct{})
	go func() {
		defer close(recorded)
		_ = state.RecordUsage(stateRoot, state.UsageAccountClaude, usageReading(input.RateLimits), time.Now())
	}()
	defer func() {
		select {
		case <-recorded:
		case <-time.After(recordWait):
		}
	}()

	projectDir := os.Getenv("CLAUDE_PROJECT_DIR")
	if projectDir == "" {
		projectDir = input.Workspace.ProjectDir
	}
	command := userCommand(projectDir)
	if command == "" {
		return 0
	}
	// Claude runs a status line with /bin/sh, in the process group it kills to
	// cancel a run, so the child needs no signal handling of its own.
	cmd := exec.Command("/bin/sh", "-c", command)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = passed, stdout, stderr
	cmd.Env = append(os.Environ(), runningEnv+"=1")
	err := cmd.Run()
	var exit *exec.ExitError
	switch {
	case errors.As(err, &exit):
		if status, ok := exit.Sys().(syscall.WaitStatus); ok && status.Signaled() {
			return 128 + int(status.Signal())
		}
		return exit.ExitCode()
	case err != nil:
		return 1
	}
	return 0
}
