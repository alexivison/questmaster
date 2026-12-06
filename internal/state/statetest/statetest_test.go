//go:build linux || darwin

package statetest

import (
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

const helperImportPath = "github.com/alexivison/questmaster/internal/state/statetest"

func TestSeedStoppedSessionsShape(t *testing.T) {
	t.Parallel()
	root := filepath.Join(t.TempDir(), "state")
	seeded := SeedStoppedSessions(t, root, 14)

	if len(seeded.IDs) != 14 || len(seeded.Masters) != 3 || len(seeded.Workers) != 11 {
		t.Fatalf("seeded %d sessions, %d masters, %d workers", len(seeded.IDs), len(seeded.Masters), len(seeded.Workers))
	}
	manifests, err := seeded.Store.DiscoverSessions()
	if err != nil {
		t.Fatal(err)
	}
	if len(manifests) != 14 {
		t.Fatalf("discovered %d manifests, want 14", len(manifests))
	}
	byID := map[string]state.Manifest{}
	for _, m := range manifests {
		byID[m.SessionID] = m
	}
	for i, master := range seeded.Masters {
		m := byID[master]
		want := WorkersPerMaster
		if i == len(seeded.Masters)-1 {
			want = 1 // 14 sessions leave a last group of one master and one worker
		}
		if m.AgentSessionType() != "master" || len(m.Workers) != want {
			t.Errorf("master %s: role %q, %d workers, want %d", master, m.AgentSessionType(), len(m.Workers), want)
		}
		for _, w := range m.Workers {
			if got := byID[w].ExtraString("parent_session"); got != master {
				t.Errorf("worker %s: parent_session %q, want %s", w, got, master)
			}
		}
	}
	for _, id := range seeded.IDs {
		info, err := os.Stat(filepath.Join(root, id+".json"))
		if err != nil {
			t.Fatal(err)
		}
		if size := info.Size(); size < 4<<10 || size > 7<<10 {
			t.Errorf("manifest %s is %d bytes, want 4-7 KB", id, size)
		}
		if len(byID[id].ExtraString("initial_prompt")) < 3000 {
			t.Errorf("manifest %s: initial_prompt under 3 KB", id)
		}
		ss, err := state.LoadSessionStateAt(root, id)
		if err != nil || ss == nil || ss.Panes["agent"].State != "done" {
			t.Errorf("state.json of %s: %+v, %v", id, ss, err)
		}
	}
}

// TestHelperIsNotImportedByProductionCode fails if any non-test Go file in the
// module imports the helper. Test files may import it; production files may not.
func TestHelperIsNotImportedByProductionCode(t *testing.T) {
	t.Parallel()
	root := moduleRoot(t)
	fset := token.NewFileSet()
	scanned := 0

	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if path != root && strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Ext(path) != ".go" || strings.HasSuffix(path, "_test.go") {
			return nil
		}
		scanned++
		file, err := parser.ParseFile(fset, path, nil, parser.ImportsOnly)
		if err != nil {
			return err
		}
		for _, imp := range file.Imports {
			if unquote(t, imp.Path.Value) == helperImportPath {
				rel, _ := filepath.Rel(root, path)
				t.Errorf("%s imports the state test helper; only _test.go files may", rel)
			}
		}
		return nil
	})
	if err != nil {
		t.Fatalf("scan module: %v", err)
	}
	if scanned == 0 {
		t.Fatal("scanned no production files; the module root is wrong")
	}
}

func moduleRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "go.mod")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			t.Fatal("go.mod not found above the test package")
		}
		dir = parent
	}
}

func unquote(t *testing.T, quoted string) string {
	t.Helper()
	s, err := strconv.Unquote(quoted)
	if err != nil {
		t.Fatalf("import path %s: %v", quoted, err)
	}
	return s
}
