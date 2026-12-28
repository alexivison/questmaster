package pendingprompt

import (
	"fmt"
	"os"
	"strconv"
	"strings"
)

// ProcessSpawn reads when the running process pid started, in clock ticks since
// boot (a hundred a second).
func ProcessSpawn(pid int) (Spawn, error) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return Spawn{}, fmt.Errorf("start of process %d: %w", pid, err)
	}
	// The command name, in parentheses, can hold anything; the fields after it
	// cannot. starttime is the 22nd of all, the 20th after the name.
	_, rest, _ := strings.Cut(string(data[strings.LastIndexByte(string(data), ')')+1:]), " ")
	fields := strings.Fields(rest)
	if len(fields) < 20 {
		return Spawn{}, fmt.Errorf("start of process %d: unexpected stat", pid)
	}
	started, err := strconv.ParseInt(fields[19], 10, 64)
	if err != nil {
		return Spawn{}, fmt.Errorf("start of process %d: %w", pid, err)
	}
	return Spawn{Started: started, PID: pid}, nil
}
