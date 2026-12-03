//go:build linux || darwin

package fakecodex

import (
	"go/parser"
	"go/token"
	"io/fs"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

const fakeImportPath = "github.com/alexivison/questmaster/internal/codexnative/fakecodex"

// TestFakeIsNotImportedByProductionCode fails if a non-test Go file outside this
// directory imports the fake app-server. Test files may import it; the fake's own
// binary lives under this directory.
func TestFakeIsNotImportedByProductionCode(t *testing.T) {
	t.Parallel()
	root := moduleRoot(t)
	own, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	fset := token.NewFileSet()
	scanned := 0
	err = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if path != root && strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		if filepath.Ext(path) != ".go" || strings.HasSuffix(path, "_test.go") || strings.HasPrefix(path, own+string(filepath.Separator)) {
			return nil
		}
		scanned++
		file, err := parser.ParseFile(fset, path, nil, parser.ImportsOnly)
		if err != nil {
			return err
		}
		for _, imp := range file.Imports {
			if got, err := strconv.Unquote(imp.Path.Value); err != nil {
				t.Fatalf("import path %s: %v", imp.Path.Value, err)
			} else if got == fakeImportPath {
				rel, _ := filepath.Rel(root, path)
				t.Errorf("%s imports the fake Codex app-server; only _test.go files may", rel)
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

// moduleRoot walks up from the package directory to the directory holding go.mod.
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
