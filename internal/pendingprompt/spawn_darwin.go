package pendingprompt

import (
	"fmt"

	"golang.org/x/sys/unix"
)

// ProcessSpawn reads when the running process pid started, to the microsecond.
func ProcessSpawn(pid int) (Spawn, error) {
	info, err := unix.SysctlKinfoProc("kern.proc.pid", pid)
	if err != nil {
		return Spawn{}, fmt.Errorf("start of process %d: %w", pid, err)
	}
	started := info.Proc.P_starttime
	return Spawn{Started: int64(started.Sec)*1e6 + int64(started.Usec), PID: pid}, nil
}
