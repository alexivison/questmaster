//go:build linux || darwin

package launcher

import (
	"fmt"
	"os"
	"os/exec"
	"testing"
)

// deadPID names a process that has already exited. It is made here, before any
// test runs, because no test may fork: a child forked while a parallel test
// holds a Lock keeps a copy of that descriptor, and so the flock, until it
// execs, and RemoveDirIfFree would find a released directory still held.
var deadPID int

func TestMain(m *testing.M) {
	gone := exec.Command("true")
	if err := gone.Run(); err != nil {
		fmt.Fprintln(os.Stderr, "launcher tests: start a process to leave a dead PID:", err)
		os.Exit(1)
	}
	deadPID = gone.Process.Pid
	os.Exit(m.Run())
}
