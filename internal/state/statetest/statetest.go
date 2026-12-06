//go:build linux || darwin

// Package statetest fills a state root with synthetic stopped sessions for
// benchmarks. Manifests go through the real state.Store and each session's
// state.json through the real hook-state writer, so the files have the shape
// the daemon reads on every refresh.
//
// Production code must not import this package. A test in this package fails
// if any non-test file does.
package statetest

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

const (
	// WorkersPerMaster is the group size: one master and this many workers.
	WorkersPerMaster = 5
	// TmuxLabel is the tmux_server every synthetic manifest records.
	TmuxLabel = "questmaster"

	firstSessionStamp = 1_790_000_000
	repoCount         = 8
	promptBytes       = 3300
)

// Seeded describes the sessions SeedStoppedSessions wrote.
type Seeded struct {
	Store *state.Store
	// IDs lists every session, group by group: each master followed by its workers.
	IDs []string
	// Masters and Workers split IDs by role.
	Masters []string
	Workers []string
}

// SeedStoppedSessions writes count sessions into a new store at root, in groups
// of one master and WorkersPerMaster workers (the last group may be short). A
// worker has parent_session and a 3 KB initial_prompt, a master lists its
// workers, and a manifest lands at 4-7 KB. Sessions share a few repos created
// under a short temporary path. A failure ends the test or benchmark.
func SeedStoppedSessions(tb testing.TB, root string, count int) Seeded {
	tb.Helper()
	store, err := state.NewStore(root)
	if err != nil {
		tb.Fatalf("statetest: new store: %v", err)
	}
	repos := seedRepos(tb)
	seeded := Seeded{Store: store, IDs: make([]string, 0, count)}
	base := time.Date(2026, 11, 1, 9, 0, 0, 0, time.UTC)
	var master string
	var workers []string
	flush := func() {
		if master == "" || len(workers) == 0 {
			return
		}
		if err := store.Update(master, func(m *state.Manifest) { m.Workers = workers }); err != nil {
			tb.Fatalf("statetest: list workers of %s: %v", master, err)
		}
	}
	for i := 0; i < count; i++ {
		id := state.NewSessionID(int64(firstSessionStamp + i))
		isMaster := i%(WorkersPerMaster+1) == 0
		if isMaster {
			flush()
			master, workers = id, nil
			seeded.Masters = append(seeded.Masters, id)
		} else {
			workers = append(workers, id)
			seeded.Workers = append(seeded.Workers, id)
		}
		seeded.IDs = append(seeded.IDs, id)
		createdAt := base.Add(time.Duration(i) * time.Minute)
		m := manifestFor(id, i, isMaster, master, repos[i/(WorkersPerMaster+1)%repoCount], root, createdAt)
		if err := store.Create(m); err != nil {
			tb.Fatalf("statetest: create %s: %v", id, err)
		}
		writeStoppedState(tb, root, id, createdAt)
	}
	flush()
	return seeded
}

func seedRepos(tb testing.TB) []string {
	tb.Helper()
	// A short path, like a real checkout's: a long temporary directory would
	// inflate every tracker row.
	dir, err := os.MkdirTemp("/tmp", "qm-bench-")
	if err != nil {
		tb.Fatalf("statetest: create repos dir: %v", err)
	}
	tb.Cleanup(func() { os.RemoveAll(dir) })
	repos := make([]string, repoCount)
	for i := range repos {
		repos[i] = filepath.Join(dir, fmt.Sprintf("example-app-%d", i))
		if err := os.MkdirAll(filepath.Join(repos[i], ".git"), 0o755); err != nil {
			tb.Fatalf("statetest: create repo: %v", err)
		}
	}
	return repos
}

func manifestFor(id string, n int, master bool, parent, cwd, root string, createdAt time.Time) state.Manifest {
	title, role, class := fmt.Sprintf("Fix example task %d", n), "worker", ""
	if master {
		title, role, class = fmt.Sprintf("Example master %d", n), "master", "sorcerer"
	}
	m := state.Manifest{
		SessionID:     id,
		TmuxServer:    TmuxLabel,
		CreatedAt:     createdAt.Format("2006-01-02T15:04:05Z"),
		Title:         title,
		Cwd:           cwd,
		WindowName:    id,
		AgentPath:     "/usr/local/bin:/usr/bin:/bin",
		AgentLaunchID: fmt.Sprintf("launch-%d", n),
		RuntimeDir:    state.NewRuntimeDir(root, id),
		Agents: []state.AgentManifest{{
			Name:        "claude",
			Role:        "agent",
			CLI:         "/usr/local/bin/claude",
			ResumeID:    fmt.Sprintf("0b1c2d3e-4f50-4a6b-8c7d-%012d", n),
			Window:      1,
			Mode:        state.ModeHeadless,
			ActualModel: "example-model",
		}},
	}
	if master {
		m.SessionType = "master"
		m.Agents[0].Mode = state.ModeTUI
		m.Display = &state.DisplayMetadata{Color: "blue", Class: class, ColorChangedAt: createdAt.Format(time.RFC3339Nano)}
	} else {
		m.SetExtra("parent_session", parent)
	}
	m.SetExtra("initial_prompt", prompt(role, n))
	m.SetExtra("claude_session_id", m.Agents[0].ResumeID)
	m.SetExtra("last_started_at", createdAt.Format("2006-01-02T15:04:05Z"))
	m.SetExtra("title_locked", "1")
	return m
}

// prompt returns a prompt of about promptBytes that differs per session.
func prompt(role string, n int) string {
	var b strings.Builder
	fmt.Fprintf(&b, "You are %s %d of an example project. ", role, n)
	for b.Len() < promptBytes {
		b.WriteString("Read the failing test, find the cause, make the smallest change that fixes it, and report the result with the commands you ran. ")
	}
	return b.String()[:promptBytes]
}

// writeStoppedState writes the session's state.json (and state.jsonl) through
// the real hook-state writer, as a finished turn left them.
func writeStoppedState(tb testing.TB, root, id string, at time.Time) {
	tb.Helper()
	event := &state.StateEvent{Ts: at, Agent: "claude", Role: "agent", Action: "stop", State: "done", Kind: "Stop"}
	err := state.UpdateAndLogAt(root, id, event, func(ss *state.SessionState) bool {
		ss.SeenAt = at
		ss.Panes["agent"] = state.PaneState{
			Role:      "agent",
			Agent:     "claude",
			State:     "done",
			Activity:  "Done",
			Seq:       42,
			LastEvent: at,
			LastKind:  "Stop",
			Recent:    []string{"Bash: go test ./...", "Edit: main.go", "Done"},
		}
		return true
	})
	if err != nil {
		tb.Fatalf("statetest: write state of %s: %v", id, err)
	}
}
