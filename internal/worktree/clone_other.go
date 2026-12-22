//go:build !darwin

package worktree

import "os"

func cloneFile(*os.File, *os.Root, string, string) (bool, error) { return false, nil }
