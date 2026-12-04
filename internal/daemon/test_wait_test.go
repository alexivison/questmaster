//go:build linux || darwin

package daemon

import (
	"testing"
	"time"
)

const daemonTestWaitTimeout = 10 * time.Second

func receiveDaemonTestValue[T any](t *testing.T, ch <-chan T, description string) T {
	t.Helper()
	select {
	case value := <-ch:
		return value
	case <-time.After(daemonTestWaitTimeout):
		t.Fatalf("timed out after %s waiting for %s", daemonTestWaitTimeout, description)
		var zero T
		return zero
	}
}

// waitForDaemonTestCondition polls ready until it reports true. A lock can stay held
// after its daemon closed it, while a child that a parallel test forked still holds
// the descriptor, so a test waits for the condition rather than asserting it at once.
func waitForDaemonTestCondition(t *testing.T, description string, ready func() bool) {
	t.Helper()
	ticker := time.NewTicker(5 * time.Millisecond)
	defer ticker.Stop()
	timer := time.NewTimer(daemonTestWaitTimeout)
	defer timer.Stop()
	for !ready() {
		select {
		case <-ticker.C:
		case <-timer.C:
			t.Fatalf("timed out after %s waiting for %s", daemonTestWaitTimeout, description)
		}
	}
}
