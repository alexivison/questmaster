//go:build darwin

package daemon

import (
	"os"

	"golang.org/x/sys/unix"
)

// processStarted is this process's start in Unix seconds, from the kernel, which keeps it across an exec.
func processStarted() (int64, error) {
	info, err := unix.SysctlKinfoProc("kern.proc.pid", os.Getpid())
	if err != nil {
		return 0, err
	}
	return info.Proc.P_starttime.Sec, nil
}
