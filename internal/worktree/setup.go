package worktree

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"
)

const (
	includeFile = ".worktreeinclude"
	setupFile   = ".questmaster/worktree-setup"
	// MainCheckoutEnv tells the setup script where the main checkout is.
	MainCheckoutEnv = "QUESTMASTER_MAIN_CHECKOUT"
)

// repoFiles are the files that prepare a worktree. They are read from the
// remote's default branch, never from the branch being checked out, which may be
// somebody else's.
type repoFiles struct {
	include string
	setup   []byte // nil when there is none to run
	notes   []fileNote
}

type fileNote struct{ path, text string }

func readRepoFiles(ctx context.Context, main, commit string) (repoFiles, error) {
	var files repoFiles
	out, err := git(ctx, main, "ls-tree", "-z", "--full-tree", commit, "--", includeFile, setupFile)
	if err != nil {
		return files, err
	}
	for _, entry := range splitNUL(out) {
		meta, path, _ := strings.Cut(entry, "\t")
		fields := strings.Fields(meta) // mode, type, object
		if len(fields) != 3 {
			return files, fmt.Errorf("unexpected git ls-tree entry %q", entry)
		}
		mode, object := fields[0], fields[2]
		switch {
		case mode != "100644" && mode != "100755":
			files.notes = append(files.notes, fileNote{path, "is not a regular file and was ignored"})
			continue
		case path == setupFile && mode != "100755":
			files.notes = append(files.notes, fileNote{path, "is not executable and was not run"})
			continue
		}
		content, err := git(ctx, main, "cat-file", "blob", object)
		if err != nil {
			return files, err
		}
		if path == setupFile {
			files.setup = []byte(content)
		} else {
			files.include = content
		}
	}
	return files, nil
}

// runSetup runs the setup script in the new worktree. The script is a private
// copy outside the worktree, whose own copy belongs to the branch.
func runSetup(ctx context.Context, main, path string, script []byte, timeout time.Duration, log io.Writer) error {
	dir, err := os.MkdirTemp("", "questmaster-worktree-setup-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	file := filepath.Join(dir, filepath.Base(setupFile))
	if err := writeExecutable(file, script); err != nil {
		return err
	}

	ctx, cancel := context.WithTimeoutCause(ctx, timeout, fmt.Errorf("still running after %s", timeout))
	defer cancel()
	cmd := childCommand(ctx, path, file)
	cmd.Env = childEnv(MainCheckoutEnv + "=" + main)
	cmd.Stdout, cmd.Stderr = log, log
	if err := cmd.Run(); err != nil {
		if cmd.Process != nil {
			// Whatever ignored SIGTERM must not write into a worktree being removed.
			_ = syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		}
		if ctx.Err() != nil {
			err = context.Cause(ctx)
		}
		if errors.Is(err, syscall.ENOEXEC) {
			err = fmt.Errorf("%w; its first line must name an interpreter, such as #!/bin/sh", err)
		}
		return fmt.Errorf("worktree setup script %s: %w", setupFile, err)
	}
	return nil
}

// writeExecutable writes a file this process then runs. Holding ForkLock keeps a
// concurrent fork from inheriting the open descriptor, which would make Linux
// refuse to run the file (ETXTBSY).
func writeExecutable(path string, content []byte) error {
	syscall.ForkLock.RLock()
	defer syscall.ForkLock.RUnlock()
	return os.WriteFile(path, content, 0o700)
}
