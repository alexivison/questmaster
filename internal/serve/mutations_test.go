//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

func TestServerSessionMutationEndpointsReexecQM(t *testing.T) {
	env := seedServeFixture(t)
	runner := &recordingMutationRunner{}
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: runner,
	}

	tests := []struct {
		name      string
		request   map[string]any
		wantArgs  []string
		wantStdin string
	}{
		{
			name: "delete",
			request: map[string]any{
				"id":     "delete",
				"method": "delete",
				"data":   map[string]any{"session_id": "qm-old"},
			},
			wantArgs: []string{"session", "delete", "qm-old"},
		},
		{
			name: "continue",
			request: map[string]any{
				"id":     "continue",
				"method": "continue",
				"data":   map[string]any{"session_id": "qm-stopped"},
			},
			wantArgs: []string{"session", "continue", "qm-stopped"},
		},
		{
			name: "dashboard terminal",
			request: map[string]any{
				"id":     "dashboard-terminal",
				"method": "dashboard.terminal",
				"data":   map[string]any{"cwd": "/tmp/project"},
			},
			wantArgs: []string{"tmux", "dashboard-shell", "--cwd", "/tmp/project"},
		},
		{
			name: "tui",
			request: map[string]any{
				"id":     "tui",
				"method": "tui",
				"data":   map[string]any{"session_id": "qm-headless"},
			},
			wantArgs: []string{"worker", "tui", "qm-headless"},
		},
		{
			name: "start",
			request: map[string]any{
				"id":     "start",
				"method": "start",
				"data": map[string]any{
					"title":  "session title",
					"cwd":    "/tmp/project",
					"agent":  "codex",
					"color":  "violet",
					"class":  "wizard",
					"prompt": "start this",
				},
			},
			wantArgs:  []string{"session", "new", "--cwd", "/tmp/project", "--agent", "codex", "--color", "violet", "--class", "wizard", "--prompt-file", "-", "--", "session title"},
			wantStdin: "start this",
		},
		{
			name: "start shell",
			request: map[string]any{
				"id":     "start-shell",
				"method": "start",
				"data": map[string]any{
					"title": "plain terminal",
					"cwd":   "/tmp/project",
					"shell": "true",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell", "--", "plain terminal"},
		},
		{
			// An unrecognized model is forwarded verbatim: the harness, not
			// questmaster, decides whether a model exists.
			name: "start with model override",
			request: map[string]any{
				"id":     "start-model",
				"method": "start",
				"data": map[string]any{
					"cwd":   "/tmp/project",
					"agent": "claude",
					"model": "claude-opus-9-unreleased",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--agent", "claude", "--model", "claude-opus-9-unreleased"},
		},
		{
			name: "start shell ignores a model",
			request: map[string]any{
				"id":     "start-shell-model",
				"method": "start",
				"data": map[string]any{
					"cwd":   "/tmp/project",
					"shell": "true",
					"model": "claude-opus-5",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell"},
		},
		{
			name: "start with reasoning effort override",
			request: map[string]any{
				"id":     "start-effort",
				"method": "start",
				"data": map[string]any{
					"cwd":              "/tmp/project",
					"agent":            "claude",
					"reasoning_effort": "max",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--agent", "claude", "--reasoning-effort", "max"},
		},
		{
			name: "start shell ignores a reasoning effort",
			request: map[string]any{
				"id":     "start-shell-effort",
				"method": "start",
				"data": map[string]any{
					"cwd":              "/tmp/project",
					"shell":            "true",
					"reasoning_effort": "max",
				},
			},
			wantArgs: []string{"session", "new", "--cwd", "/tmp/project", "--shell"},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			runner.Reset()
			env := sendMutation(t, srv, tc.request)
			if env.Type != "response" || env.OK == nil || !*env.OK {
				t.Fatalf("mutation response = %#v, want ok", env)
			}
			got := runner.Commands()
			if len(got) != 1 {
				t.Fatalf("commands = %#v, want one", got)
			}
			if !reflect.DeepEqual(got[0].Args, tc.wantArgs) || got[0].Stdin != tc.wantStdin {
				t.Fatalf("command = %#v, want args %#v stdin %q", got[0], tc.wantArgs, tc.wantStdin)
			}
		})
	}
}

func TestDashboardTerminalMutationNeedsCwd(t *testing.T) {
	runner := &recordingMutationRunner{}
	srv := &Server{MutationRunner: runner}
	_, err := srv.mutate(context.Background(), Request{Method: "dashboard.terminal", Data: json.RawMessage(`{}`)})
	if err == nil || !strings.Contains(err.Error(), "cwd is required") {
		t.Fatalf("mutate error = %v, want cwd is required", err)
	}
	if commands := runner.Commands(); len(commands) != 0 {
		t.Fatalf("commands = %#v, want none", commands)
	}
}

func TestMutationMethodRegistryDrivesRouting(t *testing.T) {
	if len(mutationRegistry) == 0 {
		t.Fatal("mutation registry is empty")
	}
	for method := range mutationRegistry {
		if !isMutationMethod(method) {
			t.Fatalf("registered mutation method %q is not routed as a mutation", method)
		}
	}
	for _, method := range []string{"mutate", "unknown", "tracker", "relay", "broadcast"} {
		if isMutationMethod(method) {
			t.Fatalf("unregistered method %q routed as mutation", method)
		}
	}
}

func TestExpandHomeExpandsOnlyTheUsersHome(t *testing.T) {
	t.Parallel()
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skipf("no home: %v", err)
	}
	cases := map[string]string{
		"~":          home,
		"~/Code/x":   filepath.Join(home, "Code/x"),
		"~nobody/x":  "~nobody/x",
		"/abs/~/x":   "/abs/~/x",
		"relative/x": "relative/x",
	}
	for in, want := range cases {
		if got := state.ExpandHome(in); got != want {
			t.Fatalf("ExpandHome(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestArtifactDeleteMutationRemovesSessionAndGlobalArtifacts(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	tests := []struct {
		name     string
		mutation map[string]string
		seed     func() error
		wantPath string
	}{
		{
			name:     "session artifact",
			mutation: map[string]string{"path": "/tmp/session-report.html", "session_id": "qm-demo"},
			seed: func() error {
				return state.UpsertArtifactAt(store.Root(), "qm-demo", state.Artifact{Path: "/tmp/session-report.html"})
			},
			wantPath: "/tmp/session-report.html",
		},
		{
			name:     "global artifact",
			mutation: map[string]string{"path": "/tmp/global-report.html"},
			seed: func() error {
				return state.UpsertArtifactAt(store.Root(), "qm-other", state.Artifact{Path: "/tmp/global-report.html"})
			},
			wantPath: "/tmp/global-report.html",
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if err := tc.seed(); err != nil {
				t.Fatalf("seed artifact: %v", err)
			}
			data, err := json.Marshal(tc.mutation)
			if err != nil {
				t.Fatalf("encode mutation: %v", err)
			}
			if _, err := server.mutate(t.Context(), Request{Method: "artifact.delete", Data: data}); err != nil {
				t.Fatalf("delete artifact: %v", err)
			}
			artifacts, err := state.LoadArtifactsGlobal(store.Root())
			if err != nil {
				t.Fatalf("load artifacts: %v", err)
			}
			if anyArtifactHasPath(artifacts, tc.wantPath) {
				t.Fatalf("artifacts = %#v, want %q removed", artifacts, tc.wantPath)
			}
		})
	}
}

func TestArtifactDeleteMutationRemovesEverySessionAndFile(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "shared.md")
	if err := os.WriteFile(path, []byte("shared"), 0o600); err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"qm-a", "qm-b"} {
		if err := state.UpsertArtifactAt(store.Root(), id, state.Artifact{Path: path}); err != nil {
			t.Fatal(err)
		}
	}
	artifacts, err := state.LoadArtifactsGlobal(store.Root())
	if err != nil || len(artifacts) != 1 {
		t.Fatalf("registry = %#v, %v", artifacts, err)
	}
	snapshots := artifactSnapshots(artifacts)
	if len(snapshots) != 1 || snapshots[0].ID != artifacts[0].ID || !reflect.DeepEqual(snapshots[0].SessionIDs, []string{"qm-a", "qm-b"}) {
		t.Fatalf("snapshot = %#v", snapshots)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	data, err := json.Marshal(map[string]string{"id": artifacts[0].ID, "session_id": "qm-a"})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := server.mutate(t.Context(), Request{Method: "artifact.delete", Data: data}); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(path); !os.IsNotExist(err) {
		t.Fatalf("file remains: %v", err)
	}
	artifacts, err = state.LoadArtifactsGlobal(store.Root())
	if err != nil || len(artifacts) != 0 {
		t.Fatalf("registry after delete = %#v, %v", artifacts, err)
	}
}

func anyArtifactHasPath(artifacts []state.Artifact, path string) bool {
	for _, artifact := range artifacts {
		if artifact.Path == path {
			return true
		}
	}
	return false
}

func TestServerRecolorMutationMutatesStateAndPushesTracker(t *testing.T) {
	env := seedServeFixture(t)
	if err := os.MkdirAll(filepath.Join(env.worktree, ".git"), 0o755); err != nil {
		t.Fatalf("create fixture .git: %v", err)
	}
	repoIdentity, err := filepath.EvalSymlinks(filepath.Join(env.worktree, ".git"))
	if err != nil {
		t.Fatalf("resolve repo identity: %v", err)
	}
	runner := &recordingMutationRunner{}
	changes := newManualChangeSource()
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: runner,
		ChangeSource:   changes,
	}

	_, dec := subscribeServe(t, srv, changes)
	assertEventTopic(t, dec, "tracker")

	sessionResp := sendMutation(t, srv, map[string]any{
		"id":     "session-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":      "session",
			"session_id": "qm-demo",
			"color":      "violet",
		},
	})
	if !envelopeContains(sessionResp, `"scope":"session"`) || !envelopeContains(sessionResp, `"color":"violet"`) {
		t.Fatalf("session recolor response = %#v, want session violet", sessionResp)
	}
	if got := runner.Commands(); len(got) != 0 {
		t.Fatalf("recolor should mutate in-process, delegated commands = %#v", got)
	}
	manifest, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatalf("read recolored manifest: %v", err)
	}
	if manifest.DisplayColor() != "violet" || manifest.Display == nil || state.ParseColorStamp(manifest.Display.ColorChangedAt).IsZero() {
		t.Fatalf("manifest display after recolor = %#v, want violet with timestamp", manifest.Display)
	}
	change := topicChange(topicTracker)
	change.BroadTracker = true
	changes.Publish(change)
	readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, `"display_color":"violet"`)
	})

	repoResp := sendMutation(t, srv, map[string]any{
		"id":     "repo-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":         "repo",
			"repo_identity": repoIdentity,
			"color":         "pink",
		},
	})
	if !envelopeContains(repoResp, `"scope":"repo"`) || !envelopeContains(repoResp, `"color":"pink"`) {
		t.Fatalf("repo recolor response = %#v, want repo pink", repoResp)
	}
	repoColor, ok, err := getRepoColor(env.store.Root(), repoIdentity)
	if err != nil {
		t.Fatalf("get repo color: %v", err)
	}
	if !ok || repoColor.Color != "pink" || state.ParseColorStamp(repoColor.UpdatedAt).IsZero() {
		t.Fatalf("repo color = %#v ok=%v, want pink with timestamp", repoColor, ok)
	}

	bad := sendRequest(t, srv, map[string]any{
		"id":     "bad-color",
		"method": "recolor",
		"data": map[string]any{
			"scope":      "session",
			"session_id": "qm-demo",
			"color":      "brown",
		},
	})
	if bad.Type != "response" || bad.OK == nil || *bad.OK || !strings.Contains(bad.Error, "invalid color") {
		t.Fatalf("bad color response = %#v, want invalid color error", bad)
	}
}

func TestServerReclassMutationRequiresMasterAndPersists(t *testing.T) {
	tests := []struct {
		name     string
		id       string
		class    string
		manifest state.Manifest
		wantErr  string
	}{
		{
			name:  "master",
			id:    "qm-class-master",
			class: " Wizard ",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-master",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
			},
		},
		{
			name: "worker",
			id:   "qm-class-worker",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-worker",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
				Extra:     map[string]json.RawMessage{"parent_session": json.RawMessage(`"qm-master"`)},
			},
			class:   "bard",
			wantErr: "workers inherit their master's class",
		},
		{
			name:     "shell",
			id:       "qm-class-shell",
			manifest: state.Manifest{TmuxServer: "dev_previous", SessionID: "qm-class-shell"},
			class:    "bard",
			wantErr:  "shell sessions have no class",
		},
		{
			name: "invalid class",
			id:   "qm-class-invalid",
			manifest: state.Manifest{TmuxServer: "dev_previous",
				SessionID: "qm-class-invalid",
				Agents:    []state.AgentManifest{{Name: "codex", Role: "agent"}},
			},
			class:   "unknown",
			wantErr: "paladin, wizard, druid, barbarian, rogue, cleric, bard, ranger, necromancer, sorcerer, fighter",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			store, err := state.NewStore(t.TempDir())
			if err != nil {
				t.Fatal(err)
			}
			if err := store.Create(tt.manifest); err != nil {
				t.Fatal(err)
			}
			handler, ok := mutationRegistry["reclass"]
			if !ok {
				t.Fatal("reclass mutation is not registered")
			}
			response, err := handler(&Server{Snapshotter: &Snapshotter{store: store}}, context.Background(), Request{}, mutationPayload{
				SessionID: tt.id,
				Class:     tt.class,
			})
			if tt.wantErr != "" {
				if err == nil || !strings.Contains(err.Error(), tt.wantErr) {
					t.Fatalf("reclass error = %v, want %q", err, tt.wantErr)
				}
				return
			}
			if err != nil {
				t.Fatalf("reclass: %v", err)
			}
			result, ok := response.(map[string]any)
			if !ok || result["session_id"] != tt.id || result["class"] != "wizard" || result["reclassified"] != true {
				t.Fatalf("reclass response = %#v, want normalized class response", response)
			}
			manifest, err := store.Read(tt.id)
			if err != nil {
				t.Fatal(err)
			}
			if manifest.DisplayClass() != "wizard" {
				t.Fatalf("stored class = %q, want wizard", manifest.DisplayClass())
			}
		})
	}
}

func TestServerRenameMutationUpdatesAndPushesTracker(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.SetExtra("title_provisional", "1")
	}); err != nil {
		t.Fatalf("mark title provisional: %v", err)
	}
	changes := newManualChangeSource()
	srv := &Server{
		Snapshotter:  testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		ChangeSource: changes,
	}
	client := tmux.NewClient(&recordingTmuxRunner{})
	srv.TmuxRouter = tmuxroute.New(env.store, map[string]*tmux.Client{"dev_previous": client}, func() string { return "dev_previous" }, nil)

	_, dec := subscribeServe(t, srv, changes)
	assertEventTopic(t, dec, "tracker")

	response := sendMutation(t, srv, map[string]any{
		"id":     "rename",
		"method": "rename",
		"data": map[string]any{
			"session_id": "qm-demo",
			"title":      "  Release triage  ",
		},
	})
	if !envelopeContains(response, `"title":"Release triage"`) {
		t.Fatalf("rename response = %#v, want trimmed title", response)
	}
	manifest, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatalf("read renamed manifest: %v", err)
	}
	if manifest.Title != "Release triage" || manifest.ExtraString("title_locked") != "1" || manifest.ExtraString("title_provisional") != "" {
		t.Fatalf("renamed manifest = %#v, want title locked and no provisional marker", manifest)
	}

	change := topicChange(topicTracker)
	change.BroadTracker = true
	changes.Publish(change)
	readEventsUntil(t, dec, func(env Envelope, seen map[string]bool) bool {
		return env.Type == "event" && env.Topic == "tracker" && envelopeContains(env, `"title":"Release triage"`)
	})

	blank := sendRequest(t, srv, map[string]any{
		"id":     "blank-rename",
		"method": "rename",
		"data":   map[string]any{"session_id": "qm-demo", "title": " "},
	})
	if blank.OK == nil || *blank.OK || !strings.Contains(blank.Error, "title is required") {
		t.Fatalf("blank rename response = %#v, want title validation error", blank)
	}
}

func TestRenameMutationUpdatesAgentPaneTitle(t *testing.T) {
	for _, agentName := range []string{"claude", "codex"} {
		t.Run(agentName, func(t *testing.T) {
			env := seedServeFixture(t)
			if err := env.store.Update("qm-demo", func(m *state.Manifest) {
				m.Agents[0].Name = agentName
			}); err != nil {
				t.Fatal(err)
			}
			runner := &recordingTmuxRunner{}
			srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
			srv.TmuxRouter = srv.Snapshotter.router
			if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "New session title"}); err != nil {
				t.Fatalf("rename: %v", err)
			}
			found := false
			for _, args := range runner.Calls() {
				if slices.Equal(args, []string{"set-option", "-p", "-t", "=qm-demo:0.0", "@questmaster_title", "New session title"}) {
					found = true
				}
			}
			if !found {
				t.Fatalf("managed pane title was not set: %v", runner.Calls())
			}
		})
	}
}

func TestRenameMutationTargetsAdoptedAgentPane(t *testing.T) {
	env := seedServeFixture(t)
	if err := env.store.Update("qm-demo", func(m *state.Manifest) {
		m.SetExtra("adopted_pane", "%7")
	}); err != nil {
		t.Fatal(err)
	}
	runner := &adoptedPaneTmuxRunner{}
	srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
	srv.TmuxRouter = srv.Snapshotter.router
	if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Adopted agent"}); err != nil {
		t.Fatalf("rename: %v", err)
	}
	for _, args := range runner.calls {
		if len(args) == 6 && args[0] == "set-option" && args[1] == "-p" && args[3] == "=qm-demo:0.1" && args[4] == "@questmaster_title" && args[5] == "Adopted agent" {
			return
		}
	}
	t.Fatalf("agent pane title was not set on 0.1: %v", runner.calls)
}

// The one untagged pane is the new agent pane whatever its indexes: a server
// with base-index and pane-base-index 1 numbers it 1.1.
func TestRenameMutationDuringContinueBeforeRoleTag(t *testing.T) {
	for _, pane := range []string{"0 0", "1 1"} {
		env := seedServeFixture(t)
		runner := &untaggedPaneTmuxRunner{pane: pane}
		srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(runner), nil)}
		srv.TmuxRouter = srv.Snapshotter.router
		if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Renamed during continue"}); err != nil {
			t.Fatalf("rename while pane %s has no role tag: %v", pane, err)
		}
		want := "=qm-demo:" + strings.ReplaceAll(pane, " ", ".")
		if !slices.ContainsFunc(runner.calls, func(args []string) bool {
			return slices.Equal(args, []string{"set-option", "-p", "-t", want, "@questmaster_title", "Renamed during continue"})
		}) {
			t.Fatalf("new agent pane %s title was not set: %v", want, runner.calls)
		}
	}
}

type untaggedPaneTmuxRunner struct {
	pane  string
	calls [][]string
}

func (r *untaggedPaneTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.calls = append(r.calls, append([]string(nil), args...))
	switch args[0] {
	case "list-panes":
		return r.pane, nil
	case "display-message":
		return "#{pane_title}", nil
	}
	return "", nil
}

type adoptedPaneTmuxRunner struct{ calls [][]string }

func (r *adoptedPaneTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	r.calls = append(r.calls, append([]string(nil), args...))
	switch args[0] {
	case "list-panes":
		return "0 0 shell\n0 1 agent", nil
	case "display-message":
		return "#{pane_title}", nil
	}
	return "", nil
}

func TestRenameMutationKeepsStoppedSessionTitle(t *testing.T) {
	env := seedServeFixture(t)
	client := tmux.NewClient(stoppedTmuxRunner{})
	// A stopped session has no pane to title, but its manifest still takes the rename.
	srv := &Server{Snapshotter: testSnapshotter(env.store, client, nil)}
	srv.TmuxRouter = srv.Snapshotter.router
	_, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-demo", Title: "Next title"})
	if err != nil {
		t.Fatalf("rename: %v", err)
	}
	m, err := env.store.Read("qm-demo")
	if err != nil {
		t.Fatal(err)
	}
	if m.Title != "Next title" {
		t.Fatalf("stored title = %q", m.Title)
	}
}

type stoppedTmuxRunner struct{}

func (stoppedTmuxRunner) Run(_ context.Context, args ...string) (string, error) {
	if len(args) > 0 && args[0] == "has-session" {
		return "", &tmux.ExitError{Code: 1}
	}
	return "", fmt.Errorf("unexpected tmux call: %v", args)
}

func TestServerMutationRunnerTimeoutReturnsError(t *testing.T) {
	env := seedServeFixture(t)
	oldTimeout := mutationOperationTimeout
	mutationOperationTimeout = 75 * time.Millisecond
	t.Cleanup(func() { mutationOperationTimeout = oldTimeout })
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()

	runner := blockingMutationRunner{started: make(chan struct{})}
	srv := &Server{
		Snapshotter:    testSnapshotter(env.store, env.tmuxClient, func() time.Time { return env.now }),
		MutationRunner: runner,
	}

	startedAt := time.Now()
	replies := make(chan Envelope, 1)
	go func() {
		replies <- srv.HandleRequest(ctx, Request{Method: "delete", Data: json.RawMessage(`{"session_id":"qm-slow"}`)})
	}()
	got := receiveServeTestValue(t, replies, "mutation timeout response")
	if elapsed := time.Since(startedAt); elapsed > serveTestWaitTimeout {
		t.Fatalf("mutation timeout response took %s, want within %s", elapsed, serveTestWaitTimeout)
	}
	if got.Type != "response" || got.OK == nil || *got.OK || !strings.Contains(got.Error, "context deadline exceeded") {
		t.Fatalf("timeout response = %#v, want context deadline exceeded error", got)
	}
}

// A jump to the TUI waits for a launcher to stop its harness and for the new TUI's
// inbox, so it may run twice as long as any other mutation.
func TestMutationTimeoutGivesTheTUIJumpTwiceTheTime(t *testing.T) {
	old := mutationOperationTimeout
	t.Cleanup(func() { mutationOperationTimeout = old })
	mutationOperationTimeout = 30 * time.Second
	for method, want := range map[string]time.Duration{
		"tui":      60 * time.Second,
		"continue": 30 * time.Second,
		"delete":   30 * time.Second,
	} {
		if got := mutationTimeout(method); got != want {
			t.Errorf("mutationTimeout(%q) = %s, want %s", method, got, want)
		}
	}
	mutationOperationTimeout = 0 // no bound stays no bound
	if got := mutationTimeout("tui"); got != 0 {
		t.Errorf("mutationTimeout(tui) = %s with no timeout configured, want 0", got)
	}
}
