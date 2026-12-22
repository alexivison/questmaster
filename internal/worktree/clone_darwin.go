package worktree

import (
	"errors"
	"os"

	"golang.org/x/sys/unix"
)

// cloneFile makes base in dir of root an APFS clone of src. It reports false when
// the filesystem cannot, as across two volumes.
func cloneFile(src *os.File, root *os.Root, dir, base string) (bool, error) {
	parent, err := root.Open(dir)
	if err != nil {
		return false, err
	}
	defer parent.Close()
	err = unix.Fclonefileat(int(src.Fd()), int(parent.Fd()), base, 0)
	if errors.Is(err, unix.ENOTSUP) || errors.Is(err, unix.EXDEV) {
		return false, nil
	}
	if err != nil {
		return false, &os.PathError{Op: "clone", Path: src.Name(), Err: err}
	}
	return true, nil
}
