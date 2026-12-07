//go:build darwin

package state

import (
	"os"
	"syscall"
)

// fileStamp identifies one version of a file: any rewrite changes at least the
// inode (writes rename a new file into place) and the ctime.
type fileStamp struct {
	ino                 uint64
	size                int64
	mtimeSec, mtimeNsec int64
	ctimeSec, ctimeNsec int64
}

func stampOf(info os.FileInfo) (fileStamp, bool) {
	st, ok := info.Sys().(*syscall.Stat_t)
	if !ok {
		return fileStamp{}, false
	}
	return fileStamp{
		ino:       st.Ino,
		size:      st.Size,
		mtimeSec:  int64(st.Mtimespec.Sec),
		mtimeNsec: int64(st.Mtimespec.Nsec),
		ctimeSec:  int64(st.Ctimespec.Sec),
		ctimeNsec: int64(st.Ctimespec.Nsec),
	}, true
}
