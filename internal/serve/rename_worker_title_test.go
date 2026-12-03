//go:build linux || darwin

package serve

import (
	"strings"
	"sync"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
)

// seedRenameWorkers adds workers under the fixture's master, qm-demo: qm-build
// ("Build") and qm-docs ("Docs"). qm-listed is registered with qm-demo but has
// no manifest, like a worker deleted after the master's list was written.
// qm-elsewhere ("Elsewhere") belongs to qm-other-master. qm-shell is a plain
// shell session titled "Shell".
func seedRenameWorkers(t *testing.T, env serveFixture) *Server {
	t.Helper()
	create := func(id, title, parent string) {
		t.Helper()
		m := state.Manifest{
			SessionID:  id,
			TmuxServer: "dev_previous",
			Title:      title,
			Cwd:        env.worktree,
			Agents:     []state.AgentManifest{{Name: "codex", Role: "agent"}},
		}
		if parent != "" {
			m.SetExtra("parent_session", parent)
		}
		if err := env.store.Create(m); err != nil {
			t.Fatalf("create %s: %v", id, err)
		}
	}
	create("qm-build", "Build", "qm-demo")
	create("qm-docs", "Docs", "qm-demo")
	create("qm-other-master", "Other master", "")
	create("qm-elsewhere", "Elsewhere", "qm-other-master")
	if err := env.store.Create(state.Manifest{SessionID: "qm-shell", TmuxServer: "dev_previous", Title: "Shell", Cwd: env.worktree}); err != nil {
		t.Fatalf("create qm-shell: %v", err)
	}
	for master, workers := range map[string][]string{
		"qm-demo":         {"qm-build", "qm-docs", "qm-listed"},
		"qm-other-master": {"qm-elsewhere"},
	} {
		for _, w := range workers {
			if err := env.store.AddWorker(master, w); err != nil {
				t.Fatalf("register %s: %v", w, err)
			}
		}
	}
	srv := &Server{Snapshotter: testSnapshotter(env.store, tmux.NewClient(&recordingTmuxRunner{}), nil)}
	srv.TmuxRouter = srv.Snapshotter.router
	return srv
}

func TestRenameMutationRefusesDuplicateWorkerTitle(t *testing.T) {
	tests := []struct {
		name      string
		session   string
		title     string
		wantTitle string // stored title on success
		wantClash string // worker ID the error must name, "" for success
	}{
		{name: "clash with a sibling", session: "qm-docs", title: "Build", wantClash: "qm-build"},
		{name: "case-only clash", session: "qm-docs", title: "bUILD", wantClash: "qm-build"},
		{name: "whitespace clash", session: "qm-docs", title: "  Build\t", wantClash: "qm-build"},
		{name: "free title", session: "qm-docs", title: "Release", wantTitle: "Release"},
		{name: "same title under another master", session: "qm-docs", title: "Elsewhere", wantTitle: "Elsewhere"},
		{name: "recasing its own title", session: "qm-build", title: "BUILD", wantTitle: "BUILD"},
		{name: "master may take a worker's title", session: "qm-demo", title: "Build", wantTitle: "Build"},
		{name: "shell may take a worker's title", session: "qm-shell", title: "Docs", wantTitle: "Docs"},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			srv := seedRenameWorkers(t, env)
			before, err := env.store.Read(tc.session)
			if err != nil {
				t.Fatal(err)
			}

			_, err = srv.mutateRename(t.Context(), mutationPayload{SessionID: tc.session, Title: tc.title})
			after, readErr := env.store.Read(tc.session)
			if readErr != nil {
				t.Fatal(readErr)
			}
			if tc.wantClash == "" {
				if err != nil {
					t.Fatalf("rename to %q = %v, want success", tc.title, err)
				}
				if after.Title != tc.wantTitle {
					t.Fatalf("title = %q, want %q", after.Title, tc.wantTitle)
				}
				return
			}
			if err == nil || !strings.Contains(err.Error(), tc.wantClash) || !strings.Contains(err.Error(), "already used") {
				t.Fatalf("rename to %q = %v, want an error naming %s", tc.title, err, tc.wantClash)
			}
			if after.Title != before.Title || after.ExtraString("title_locked") != before.ExtraString("title_locked") {
				t.Fatalf("refused rename changed the manifest: title %q → %q", before.Title, after.Title)
			}
		})
	}
}

func TestRenameMutationAllowsDeletedWorkersTitle(t *testing.T) {
	env := seedServeFixture(t)
	srv := seedRenameWorkers(t, env)
	// Delete removes the worker's manifest and its place in the master's list.
	if err := env.store.RemoveWorker("qm-demo", "qm-build"); err != nil {
		t.Fatal(err)
	}
	if err := env.store.Delete("qm-build"); err != nil {
		t.Fatal(err)
	}
	if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-docs", Title: "Build"}); err != nil {
		t.Fatalf("rename to a deleted worker's title = %v, want success", err)
	}
	// A listed worker with no manifest does not count either.
	if _, err := srv.mutateRename(t.Context(), mutationPayload{SessionID: "qm-docs", Title: "Listed"}); err != nil {
		t.Fatalf("rename with an unreadable-listed sibling = %v, want success", err)
	}
}

func TestConcurrentRenamesToOneTitleAdmitExactlyOne(t *testing.T) {
	env := seedServeFixture(t)
	srv := seedRenameWorkers(t, env)
	for i := range 4 {
		id := "qm-extra-" + string(rune('a'+i))
		m := state.Manifest{SessionID: id, TmuxServer: "dev_previous", Title: id, Cwd: env.worktree, Agents: []state.AgentManifest{{Name: "codex", Role: "agent"}}}
		m.SetExtra("parent_session", "qm-demo")
		if err := env.store.Create(m); err != nil {
			t.Fatal(err)
		}
		if err := env.store.AddWorker("qm-demo", id); err != nil {
			t.Fatal(err)
		}
	}
	sessions := []string{"qm-docs", "qm-extra-a", "qm-extra-b", "qm-extra-c", "qm-extra-d"}
	titles := []string{"Race", "race", " RACE ", "rAcE", "Race "}

	errs := make([]error, len(sessions))
	var wg sync.WaitGroup
	for i := range sessions {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_, errs[i] = srv.mutateRename(t.Context(), mutationPayload{SessionID: sessions[i], Title: titles[i]})
		}()
	}
	wg.Wait()

	winner := ""
	for i, err := range errs {
		if err == nil {
			if winner != "" {
				t.Fatalf("%s and %s were both renamed to %q", winner, sessions[i], titles[i])
			}
			winner = sessions[i]
		}
	}
	if winner == "" {
		t.Fatal("no rename succeeded")
	}
	for i, err := range errs {
		if err != nil && !strings.Contains(err.Error(), winner) {
			t.Fatalf("rename of %s = %v, want an error naming the winner %s", sessions[i], err, winner)
		}
	}
}
