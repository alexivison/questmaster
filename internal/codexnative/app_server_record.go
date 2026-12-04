//go:build linux || darwin

package codexnative

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// appServerRecordName is the runtime-directory file that names the app-server a
// launcher started. A launcher that dies without stopping its app-server (a SIGKILL,
// say) leaves that process holding the socket; the next launcher reads the record to
// find it.
const appServerRecordName = "codex-app-server.json"

// maxAppServerRecordBytes caps the record read: it holds a PID and a hex digest.
const maxAppServerRecordBytes = 512

// appServerGrace is how long an app-server gets after SIGTERM before SIGKILL.
const appServerGrace = 2 * time.Second

// appServerRecord names one app-server: its PID, and the identity of that process, a
// SHA-256 of the start time and command line that ps prints for it.
type appServerRecord struct {
	PID      int    `json:"pid"`
	Identity string `json:"identity"`
}

// recordAppServer writes the record of the app-server process pid. It runs once the
// socket is ready, so the identity comes from Codex's command line and not from the
// launcher's image before exec.
func recordAppServer(ctx context.Context, dir string, pid int) error {
	identity, alive, err := processIdentity(ctx, pid)
	if err != nil {
		return err
	}
	if !alive {
		return fmt.Errorf("app-server %d exited before it was recorded", pid)
	}
	data, err := json.Marshal(appServerRecord{PID: pid, Identity: identity})
	if err != nil {
		return err
	}
	return state.WriteRuntimeFile(dir, appServerRecordName, append(data, '\n'))
}

// reclaimAppServer stops the app-server a previous launcher left running in dir, if
// the record names a live process whose identity still matches. Only that exact PID
// gets a signal, and only after the identity check. A record for a process that has
// exited or been replaced is removed without a signal. A record whose identity ps
// cannot read is kept and signals nothing, so Run refuses a live socket as before.
// Run calls it while it holds the runtime directory's lock.
func reclaimAppServer(ctx context.Context, dir string) error {
	rec, err := readAppServerRecord(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		// A record no PID can be read from cannot be verified, so it goes unsignalled.
		_ = os.Remove(filepath.Join(dir, appServerRecordName))
		return nil
	}
	identity, alive, err := processIdentity(ctx, rec.PID)
	if err != nil {
		return nil
	}
	if alive && identity == rec.Identity {
		if err := stopExactPID(rec.PID); err != nil {
			return fmt.Errorf("stop Codex app-server %d left by an earlier launcher: %w", rec.PID, err)
		}
	}
	removeAppServerRecord(dir, rec.PID)
	return nil
}

// removeAppServerRecord removes the record in dir if it still names pid. A launcher
// that outlived its replacement must not erase the replacement's record.
func removeAppServerRecord(dir string, pid int) {
	if rec, err := readAppServerRecord(dir); err == nil && rec.PID == pid {
		_ = os.Remove(filepath.Join(dir, appServerRecordName))
	}
}

// readAppServerRecord reads the record in dir. The runtime directory is owner-only;
// the record must be a small regular file that names a PID above init.
func readAppServerRecord(dir string) (appServerRecord, error) {
	path := filepath.Join(dir, appServerRecordName)
	info, err := os.Lstat(path)
	if err != nil {
		return appServerRecord{}, err
	}
	if !info.Mode().IsRegular() || info.Size() > maxAppServerRecordBytes {
		return appServerRecord{}, errors.New("malformed Codex app-server record")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return appServerRecord{}, err
	}
	var rec appServerRecord
	if err := json.Unmarshal(data, &rec); err != nil || rec.PID <= 1 || rec.Identity == "" {
		return appServerRecord{}, errors.New("malformed Codex app-server record")
	}
	return rec, nil
}

// processIdentity returns the identity of the process pid: a SHA-256 of the start time
// and command line that ps prints for it. alive is false when no such process exists.
// An error means ps could not say, and callers must treat the process as unverified.
func processIdentity(ctx context.Context, pid int) (identity string, alive bool, err error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "ps", "-o", "lstart=,command=", "-p", strconv.Itoa(pid)).Output()
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() == 1 && len(bytes.TrimSpace(out)) == 0 {
		// ps exits 1 with no output for a PID that is not running.
		return "", false, nil
	}
	if err != nil {
		return "", false, fmt.Errorf("read process %d: %w", pid, err)
	}
	text := strings.TrimSpace(string(out))
	if text == "" {
		return "", false, nil
	}
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:]), true, nil
}

// stopExactPID ends the process pid with SIGTERM, then SIGKILL after appServerGrace.
// It signals that PID alone, never its process group.
func stopExactPID(pid int) error {
	if err := signalPID(pid, syscall.SIGTERM); err != nil {
		return err
	}
	if waitForExit(pid, appServerGrace) {
		return nil
	}
	if err := signalPID(pid, syscall.SIGKILL); err != nil {
		return err
	}
	if waitForExit(pid, appServerGrace) {
		return nil
	}
	return fmt.Errorf("process %d is still running after SIGKILL", pid)
}

func signalPID(pid int, sig syscall.Signal) error {
	if err := syscall.Kill(pid, sig); err != nil && !errors.Is(err, syscall.ESRCH) {
		return err
	}
	return nil
}

// waitForExit reports whether pid is gone within d.
func waitForExit(pid int, d time.Duration) bool {
	deadline := time.Now().Add(d)
	for processExists(pid) {
		if time.Now().After(deadline) {
			return false
		}
		time.Sleep(10 * time.Millisecond)
	}
	return true
}

// processExists reports whether a process with pid exists. A zombie counts until its
// parent reaps it.
func processExists(pid int) bool {
	err := syscall.Kill(pid, 0)
	return err == nil || errors.Is(err, syscall.EPERM)
}
