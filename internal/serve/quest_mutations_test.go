//go:build linux || darwin

package serve

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

func TestQuestEditMutationUpdatesAndClearsProject(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	if _, err := state.SaveQuestWithAttachmentsAt(store.Root(), state.Quest{
		ID:          "qst-edit",
		Content:     "Original",
		ProjectID:   "repo-a",
		ProjectPath: "/tmp/repo-a",
		ProjectName: "Repo A",
	}, nil, nil); err != nil {
		t.Fatalf("seed quest: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	editData, _ := json.Marshal(map[string]string{
		"quest_id":        "qst-edit",
		"content":         "Updated",
		"project_changed": "true",
		"project_id":      "repo-b",
		"project_path":    "/tmp/repo-b",
		"project_name":    "Repo B",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("edit quest project: %v", err)
	}
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load edited quest: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != "repo-b" || quests[0].ProjectPath != "/tmp/repo-b" || quests[0].ProjectName != "Repo B" {
		t.Fatalf("edited quest = %#v, want repo-b metadata", quests)
	}

	clearData, _ := json.Marshal(map[string]string{
		"quest_id":        "qst-edit",
		"content":         "Updated",
		"project_changed": "true",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: clearData}); err != nil {
		t.Fatalf("clear quest project: %v", err)
	}
	quests, err = state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load cleared quest: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != "" || quests[0].ProjectPath != "" || quests[0].ProjectName != "" {
		t.Fatalf("cleared quest = %#v, want no project metadata", quests)
	}
}

func TestQuestMutationsSetClearLeaveTagsUnchangedAndRejectInvalid(t *testing.T) {
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}
	addData, _ := json.Marshal(map[string]any{
		"content": "Tagged through socket",
		"types":   []string{"Research", "BUG"},
		"size":    "m",
	})
	added, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: addData})
	if err != nil {
		t.Fatalf("add tagged quest: %v", err)
	}
	addedQuest, ok := added.(state.Quest)
	if !ok || strings.Join(addedQuest.Types, ",") != "bug,research" || addedQuest.Size != "M" {
		t.Fatalf("add response = %#v, want canonical quest tags", added)
	}

	editData, _ := json.Marshal(map[string]any{
		"quest_id": addedQuest.ID,
		"types":    []string{"Feature"},
		"size":     "S",
	})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("set quest tags: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, []string{"feature"}, "S")

	unchangedData, _ := json.Marshal(map[string]string{"quest_id": addedQuest.ID, "content": "Edited without tag fields"})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: unchangedData}); err != nil {
		t.Fatalf("edit without tag fields: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, []string{"feature"}, "S")

	clearData, _ := json.Marshal(map[string]any{"quest_id": addedQuest.ID, "types": []string{}, "size": ""})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: clearData}); err != nil {
		t.Fatalf("clear quest tags: %v", err)
	}
	assertQuestTags(t, store, addedQuest.ID, nil, "")

	for _, tc := range []struct {
		name string
		data map[string]any
		want string
	}{
		{name: "invalid type on add", data: map[string]any{"content": "Invalid", "types": []string{"urgent"}}, want: "invalid quest type"},
		{name: "invalid size on add", data: map[string]any{"content": "Invalid", "size": "XL"}, want: "invalid quest size"},
		{name: "invalid type on edit", data: map[string]any{"quest_id": addedQuest.ID, "types": []string{"urgent"}}, want: "invalid quest type"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			data, _ := json.Marshal(tc.data)
			method := "quest.add"
			if tc.data["quest_id"] != nil {
				method = "quest.edit"
			}
			if _, err := server.mutate(t.Context(), Request{Method: method, Data: data}); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("mutation error = %v, want %q", err, tc.want)
			}
		})
	}
}

func assertQuestTags(t *testing.T, store *state.Store, id string, wantTypes []string, wantSize string) {
	t.Helper()
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load quest tags: %v", err)
	}
	for _, quest := range quests {
		if quest.ID == id {
			if !slices.Equal(quest.Types, wantTypes) || quest.Size != wantSize {
				t.Fatalf("quest tags = %v / %q, want %v / %q", quest.Types, quest.Size, wantTypes, wantSize)
			}
			return
		}
	}
	t.Fatalf("quest %q missing", id)
}

func TestQuestSnapshotsCarryOptionalTags(t *testing.T) {
	snapshots := questSnapshots([]state.Quest{
		{ID: "qst-tagged", Content: "Tagged", Types: []string{"bug", "research"}, Size: "M"},
		{ID: "qst-untagged", Content: "Untagged"},
	})
	if len(snapshots) != 2 || strings.Join(snapshots[0].Types, ",") != "bug,research" || snapshots[0].Size != "M" {
		t.Fatalf("tagged quest snapshots = %#v", snapshots)
	}
	if len(snapshots[1].Types) != 0 || snapshots[1].Size != "" {
		t.Fatalf("untagged quest snapshot = %#v, want no tags", snapshots[1])
	}
}

func TestQuestMutationsResolveAProjectSentAsAPathOnly(t *testing.T) {
	t.Parallel()
	store, err := state.NewStore(t.TempDir())
	if err != nil {
		t.Fatalf("new store: %v", err)
	}
	root := filepath.Join(t.TempDir(), "realm")
	sub := filepath.Join(root, "app")
	if err := os.MkdirAll(filepath.Join(root, ".git"), 0o755); err != nil {
		t.Fatalf("git dir: %v", err)
	}
	if err := os.MkdirAll(sub, 0o755); err != nil {
		t.Fatalf("sub dir: %v", err)
	}
	wantID, wantPath, wantName, err := state.ResolveQuestProject(t.TempDir(), sub, true)
	if err != nil || wantID == "" || wantName != "realm" || wantPath != sub {
		t.Fatalf("resolve %s = %q %q %q, %v", sub, wantID, wantPath, wantName, err)
	}
	server := &Server{Snapshotter: &Snapshotter{store: store}}

	addData, _ := json.Marshal(map[string]string{"content": "Typed path", "project_path": sub})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: addData}); err != nil {
		t.Fatalf("add quest: %v", err)
	}
	quests, err := state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load quests: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectID != wantID || quests[0].ProjectPath != wantPath || quests[0].ProjectName != wantName {
		t.Fatalf("added quest = %#v, want the CLI's project %q %q %q", quests, wantID, wantPath, wantName)
	}

	other := filepath.Join(t.TempDir(), "other")
	if err := os.MkdirAll(filepath.Join(other, ".git"), 0o755); err != nil {
		t.Fatalf("other git dir: %v", err)
	}
	editData, _ := json.Marshal(map[string]string{"quest_id": quests[0].ID, "content": "Typed path", "project_changed": "true", "project_path": other})
	if _, err := server.mutate(t.Context(), Request{Method: "quest.edit", Data: editData}); err != nil {
		t.Fatalf("edit quest: %v", err)
	}
	quests, err = state.LoadQuestsAt(store.Root())
	if err != nil {
		t.Fatalf("load edited quests: %v", err)
	}
	if len(quests) != 1 || quests[0].ProjectName != "other" || quests[0].ProjectPath != other || quests[0].ProjectID == wantID {
		t.Fatalf("edited quest = %#v, want the other repo", quests)
	}

	rejected := map[string]struct {
		path string
		want string
	}{
		"outside a repo":          {path: t.TempDir(), want: "not in a git repo"},
		"missing dir in a repo":   {path: filepath.Join(root, "missing"), want: "not a directory"},
		"file in a repo":          {path: writeQuestTestFile(t, root), want: "not a directory"},
		"relative to serve's cwd": {path: "realm/app", want: "must be absolute"},
		"another user's home":     {path: "~nobody/realm", want: "must be absolute"},
	}
	for name, tc := range rejected {
		data, _ := json.Marshal(map[string]string{"content": "Nowhere", "project_path": tc.path})
		if _, err := server.mutate(t.Context(), Request{Method: "quest.add", Data: data}); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatalf("%s: add %q: err = %v, want %q", name, tc.path, err, tc.want)
		}
	}
}

func writeQuestTestFile(t *testing.T, dir string) string {
	t.Helper()
	path := filepath.Join(dir, "notes.txt")
	if err := os.WriteFile(path, []byte("x"), 0o644); err != nil {
		t.Fatalf("write file: %v", err)
	}
	return path
}
