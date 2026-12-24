package statetest

import (
	"os"
	"testing"
)

// ShortDir returns a new directory under /tmp, removed when the test ends. A
// Unix socket path has a short limit, which t.TempDir can exceed.
func ShortDir(tb testing.TB, pattern string) string {
	tb.Helper()
	dir, err := os.MkdirTemp("/tmp", pattern)
	if err != nil {
		tb.Fatalf("statetest: create short directory: %v", err)
	}
	tb.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}
