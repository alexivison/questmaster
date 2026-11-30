//go:build linux || darwin

package serve

import (
	"encoding/json"
	"net"
	"path/filepath"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
)

func TestIntegrationTmuxHookSubscription(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	tmuxtest.StubQuestmaster(t)
	const label = "dev_hooks"
	t.Setenv("QUESTMASTER_TMUX_LABEL", label)
	root := filepath.Join(t.TempDir(), "state # with ' quote")
	if err := tmuxconfig.Prepare(root); err != nil {
		t.Fatal(err)
	}
	paths := tmuxconfig.PathsForLabel(root, label)
	runner := tmuxtest.NewRunnerWithConfig(t, paths.Config, paths.Enforced)
	snapshotter := NewSnapshotter(state.OpenStore(root), nil, nil)
	source, err := NewFileChangeSource(t.Context(), snapshotter, time.Hour)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = source.Close() })

	server := &Server{Snapshotter: snapshotter}
	request := Request{Method: "subscribe", Topics: []string{topicTmuxHooks}}
	if res := server.HandleRequest(t.Context(), request); res.OK == nil || !*res.OK {
		t.Fatalf("subscribe: %+v", res)
	}
	writer, reader := net.Pipe()
	t.Cleanup(func() { _ = writer.Close() })
	t.Cleanup(func() { _ = reader.Close() })
	go func() { _ = server.Subscribe(t.Context(), json.NewEncoder(writer), request, source) }()

	decoder := json.NewDecoder(reader)
	next := func() TmuxHookUpdate {
		t.Helper()
		if err := reader.SetReadDeadline(time.Now().Add(3 * time.Second)); err != nil {
			t.Fatal(err)
		}
		var event struct {
			Type  string
			Topic string
			Data  TmuxHookUpdate
		}
		if err := decoder.Decode(&event); err != nil {
			t.Fatal(err)
		}
		if event.Type != "event" || event.Topic != topicTmuxHooks {
			t.Fatalf("unexpected envelope: %+v", event)
		}
		return event.Data
	}
	if update := next(); !update.Refresh || len(update.Notifications) != 0 {
		t.Fatalf("initial update = %+v", update)
	}
	for _, sessionID := range []string{"qm-first", "qm-second"} {
		if _, err := runner.Run(t.Context(), "new-session", "-d", "-s", sessionID, "sleep 60"); err != nil {
			t.Fatal(err)
		}
		if _, err := runner.Run(t.Context(), "kill-session", "-t", tmux.SessionTarget(sessionID)); err != nil {
			t.Fatal(err)
		}
		if update := next(); update.Refresh || len(update.Notifications) != 1 ||
			update.Notifications[0] != (tmuxconfig.HookNotification{Server: label, Name: "session-closed"}) {
			t.Fatalf("update after closing %s = %+v", sessionID, update)
		}
	}
}
