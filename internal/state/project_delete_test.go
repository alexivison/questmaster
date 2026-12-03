//go:build linux || darwin

package state

import (
	"path/filepath"
	"reflect"
	"testing"
)

func TestProjectRegistryHideForgetsNameAndOrderButKeepsPath(t *testing.T) {
	t.Parallel()

	reg := ProjectRegistry{
		Order:    []string{"/a", "/example/.git", "/b"},
		Projects: map[string]ProjectRecord{"/example/.git": {Path: "/example", Name: "Example"}},
	}

	reg.Hide("/example/.git")

	if got, want := reg.Projects["/example/.git"], (ProjectRecord{Path: "/example", Hidden: true}); got != want {
		t.Fatalf("hidden record = %#v, want %#v", got, want)
	}
	if want := []string{"/a", "/b"}; !reflect.DeepEqual(reg.Order, want) {
		t.Fatalf("order = %v, want %v", reg.Order, want)
	}
	if !reg.IsHidden("/example/.git") {
		t.Fatal("IsHidden = false after Hide")
	}
}

func TestProjectRegistryHideOfADiscoveredProjectStoresOnlyTheFlag(t *testing.T) {
	t.Parallel()

	var reg ProjectRegistry
	reg.Hide("/example/.git")

	if got, want := reg.Projects["/example/.git"], (ProjectRecord{Hidden: true}); got != want {
		t.Fatalf("hidden discovered record = %#v, want %#v", got, want)
	}
}

func TestProjectRegistryAddingTheFolderAgainShowsIt(t *testing.T) {
	t.Parallel()

	reg := ProjectRegistry{Projects: map[string]ProjectRecord{"/example": {Path: "/example", Name: "Example"}}}
	reg.Hide("/example")

	reg.SetPath("/example", "/example")

	if reg.IsHidden("/example") {
		t.Fatal("SetPath left the folder hidden")
	}
	if got, want := reg.Projects["/example"], (ProjectRecord{Path: "/example"}); got != want {
		t.Fatalf("re-added record = %#v, want %#v (the name stays forgotten)", got, want)
	}
}

func TestProjectResolveSkipsHiddenProjects(t *testing.T) {
	t.Parallel()

	fx := newProjectFixture(t)
	subfolder := filepath.Join(fx.appRepo, "docs")
	mustMkdir(t, subfolder)
	mustMkdir(t, filepath.Join(fx.scratch, "nested"))
	nested := filepath.Join(fx.scratch, "nested")

	tests := []struct {
		name     string
		reg      ProjectRegistry
		path     string
		wantOK   bool
		wantID   string
		hiddenAt bool
	}{
		{
			name:     "hidden checkout is ungrouped, and its folder is hidden",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.appRepoID: {Hidden: true}}},
			path:     fx.appRepo,
			hiddenAt: true,
		},
		{
			name:     "a linked worktree folds onto its main checkout, so hiding that checkout hides it",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.toolRepoID: {Hidden: true}}},
			path:     fx.worktree,
			hiddenAt: true,
		},
		{
			name:     "a linked worktree of a visible checkout is grouped under it",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.appRepoID: {Hidden: true}}},
			path:     fx.worktree,
			wantOK:   true,
			wantID:   fx.toolRepoID,
			hiddenAt: false,
		},
		{
			name:     "a visible added folder inside a hidden checkout still groups",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.appRepoID: {Hidden: true}, subfolder: {Path: subfolder}}},
			path:     filepath.Join(subfolder, "notes"),
			wantOK:   true,
			wantID:   subfolder,
			hiddenAt: false,
		},
		{
			name:     "a hidden added folder is ungrouped",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.scratch: {Path: fx.scratch, Hidden: true}}},
			path:     nested,
			hiddenAt: true,
		},
		{
			name:     "a hidden folder under a visible added folder falls back to the visible one",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.scratch: {Path: fx.scratch}, nested: {Path: nested, Hidden: true}}},
			path:     nested,
			wantOK:   true,
			wantID:   fx.scratch,
			hiddenAt: false,
		},
		{
			name:     "a path in no project is neither grouped nor hidden",
			reg:      ProjectRegistry{Projects: map[string]ProjectRecord{fx.appRepoID: {Hidden: true}}},
			path:     filepath.Dir(fx.home),
			hiddenAt: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			resolver := NewProjectResolver()
			project, ok := resolver.Resolve(tt.reg, tt.path)
			if ok != tt.wantOK || (ok && project.ID != tt.wantID) {
				t.Fatalf("Resolve(%q) = %q, %v; want %q, %v", tt.path, project.ID, ok, tt.wantID, tt.wantOK)
			}
			if got := resolver.HiddenAt(tt.reg, tt.path); got != tt.hiddenAt {
				t.Fatalf("HiddenAt(%q) = %v, want %v", tt.path, got, tt.hiddenAt)
			}
		})
	}
}

func TestProjectRegistryAddedProjectsOmitsHiddenFolders(t *testing.T) {
	t.Parallel()

	reg := ProjectRegistry{Projects: map[string]ProjectRecord{
		"/shown":  {Path: "/shown"},
		"/hidden": {Path: "/hidden", Hidden: true},
	}}

	projects := reg.AddedProjects()

	if len(projects) != 1 || projects[0].ID != "/shown" {
		t.Fatalf("AddedProjects = %#v, want only /shown", projects)
	}
}
