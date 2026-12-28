package hooks

import (
	"bytes"
	"context"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

func TestMain(m *testing.M) {
	root, err := os.MkdirTemp("", "qm-hooks-state-*")
	if err != nil {
		panic(err)
	}
	if err := os.Setenv("QUESTMASTER_STATE_ROOT", root); err != nil {
		panic(err)
	}
	// Pin the Pi locations so no test sees a developer's real Pi config.
	piRoot, err := os.MkdirTemp("", "qm-hooks-pi-*")
	if err != nil {
		panic(err)
	}
	if err := os.Setenv("PI_HOME", filepath.Join(piRoot, "home")); err != nil {
		panic(err)
	}
	if err := os.Setenv("PI_CODING_AGENT_DIR", filepath.Join(piRoot, "agent")); err != nil {
		panic(err)
	}
	code := m.Run()
	_ = os.RemoveAll(root)
	_ = os.RemoveAll(piRoot)
	os.Exit(code)
}

func piNodeCommand(t *testing.T, ctx context.Context, node string, args ...string) *exec.Cmd {
	t.Helper()
	loader, err := filepath.Abs(filepath.Join("testdata", "pi_tui_loader.mjs"))
	if err != nil {
		t.Fatal(err)
	}
	commandArgs := append([]string{"--experimental-strip-types", "--experimental-loader", loader}, args...)
	return exec.CommandContext(ctx, node, commandArgs...)
}

func TestPiMessagingSocketOwnership(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	binDir := t.TempDir()
	build := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-o", filepath.Join(binDir, "questmaster"), "../..")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build test hook binary: %v\n%s", err, output)
	}
	t.Setenv("PATH", binDir+string(os.PathListSeparator)+os.Getenv("PATH"))
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_socket_ownership.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi socket ownership check: %v\n%s", err, out)
	}
}

func TestPiActivityForwardingUsesDiscreteHooks(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_activity.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi activity extension check: %v\n%s", err, out)
	}
}

func TestPiActivityQueueBatchesSlowHookCalls(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_hook_queue.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi hook queue check: %v\n%s", err, out)
	}
}

func TestPiActivityHookUsesQuestmasterBinAndWaitsForBoundedHook(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	binary := filepath.Join(t.TempDir(), "qm")
	if err := os.WriteFile(binary, []byte("#!/bin/sh\nexit 0\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_hook_bin.mjs"), extension, binary).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi hook binary check: %v\n%s", err, out)
	}
}

// TestPiGuardBlocksThroughTheBinary drives the extension's tool_call handler
// against the real binary, a worker and a master (testdata/pi_guard.mjs).
func TestPiGuardBlocksThroughTheBinary(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	binary := filepath.Join(dir, "questmaster")
	build := exec.CommandContext(t.Context(), "go", "build", "-buildvcs=false", "-o", binary, "../..")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build guard binary: %v\n%s", err, output)
	}
	root := filepath.Join(dir, "state")
	store, err := state.NewStore(root)
	if err != nil {
		t.Fatal(err)
	}
	agents := []state.AgentManifest{{Name: "pi", Role: "agent", Mode: state.ModeHeadless}}
	master := state.Manifest{SessionID: "qm-piguard-m", Cwd: dir, Agents: agents, Workers: []string{"qm-piguard-w"}}
	worker := state.Manifest{SessionID: "qm-piguard-w", Cwd: dir, Agents: agents}
	worker.SetExtra("parent_session", master.SessionID)
	for _, m := range []state.Manifest{master, worker} {
		if err := store.Create(m); err != nil {
			t.Fatal(err)
		}
	}
	script := func(name, body string) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
			t.Fatal(err)
		}
		return path
	}
	marker := filepath.Join(dir, "binary-ran")
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_guard.mjs"), extension, binary, root,
		worker.SessionID, master.SessionID,
		script("fail", "cat >/dev/null\nexit 3"),
		script("garbage", "cat >/dev/null\necho 'not json'"),
		script("marker", "cat >/dev/null\necho \"$@\" >> '"+marker+"'"),
		marker,
	).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi guard check: %v\n%s", err, out)
	}
	// Each call the extension blocked is in the worker's Worker Log with its rule and
	// grant. The allowed calls and the guards that could not run add nothing.
	page, err := workerfeed.ReadHistory(root, master.SessionID, worker.SessionID, "", workerfeed.MaxLimit)
	if err != nil {
		t.Fatal(err)
	}
	var blocked []string
	for _, e := range page.Entries {
		if e.Kind == workerfeed.KindGuard && e.Grant != "" {
			blocked = append(blocked, e.Text+" ("+e.Reason+")")
		}
	}
	if want := "pkill node (process-kill); .env (secret-read); .env* (secret-read)"; strings.Join(blocked, "; ") != want {
		t.Fatalf("Worker Log blocks = %q, want %q", strings.Join(blocked, "; "), want)
	}
}

// TestPiNativeMessaging runs the routed-message checks against a fake Pi:
// acknowledgments, compaction holds, cards, idle and dialog state.
func TestPiNativeMessaging(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_native.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi native messaging check: %v\n%s", err, out)
	}
}

// TestPiQueuedCardsAreListedForAJump runs the checks on pi-queued.json, the list of
// accepted cards Pi has not started that a headless launcher's jump carries to the
// TUI, against a fake Pi.
func TestPiQueuedCardsAreListedForAJump(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_queued_cards.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi queued cards check: %v\n%s", err, out)
	}
}

// newTestPiInstaller returns an installer with a temporary Pi home and an owned
// extension dir that does not exist yet.
func newTestPiInstaller(t *testing.T) *PiInstaller {
	t.Helper()
	return &PiInstaller{Home: t.TempDir(), ExtensionDir: filepath.Join(t.TempDir(), "pi")}
}

func writeTestFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatalf("mkdir %s: %v", filepath.Dir(path), err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
}

func TestPiInstallWritesOwnedExtension(t *testing.T) {
	t.Parallel()
	p := newTestPiInstaller(t)
	if err := p.Install(); err != nil {
		t.Fatalf("install: %v", err)
	}
	data, err := os.ReadFile(p.extensionFile())
	if err != nil || string(data) != piMessagingExtension {
		t.Fatalf("owned extension = %q, err = %v", data, err)
	}
	fileInfo, err := os.Stat(p.extensionFile())
	if err != nil {
		t.Fatalf("stat owned extension: %v", err)
	}
	if got := fileInfo.Mode().Perm(); got != 0o600 {
		t.Errorf("owned extension mode = %o, want 600", got)
	}
	dirInfo, err := os.Stat(p.ExtensionDir)
	if err != nil {
		t.Fatalf("stat owned extension dir: %v", err)
	}
	if got := dirInfo.Mode().Perm(); got != 0o700 {
		t.Errorf("owned extension dir mode = %o, want 700", got)
	}
	if got := p.Status(); got.Status != StatusCurrent {
		t.Fatalf("post-install status: %+v", got)
	}
	if err := filepath.WalkDir(p.Home, func(path string, d fs.DirEntry, err error) error {
		if err == nil && d.Name() == ".questmaster-installed" {
			t.Errorf("install wrote a marker at %s", path)
		}
		return err
	}); err != nil {
		t.Fatalf("walk Pi home: %v", err)
	}
}

func TestPiInstallLeavesCurrentExtensionUntouched(t *testing.T) {
	t.Parallel()
	p := newTestPiInstaller(t)
	if err := p.Install(); err != nil {
		t.Fatalf("first install: %v", err)
	}
	past := time.Date(2020, 1, 2, 3, 4, 5, 0, time.UTC)
	if err := os.Chtimes(p.extensionFile(), past, past); err != nil {
		t.Fatalf("age owned extension: %v", err)
	}
	if err := p.Install(); err != nil {
		t.Fatalf("second install: %v", err)
	}
	info, err := os.Stat(p.extensionFile())
	if err != nil {
		t.Fatalf("stat owned extension: %v", err)
	}
	if !info.ModTime().Equal(past) {
		t.Errorf("re-install rewrote the owned extension: mtime = %v", info.ModTime())
	}
}

func TestPiInstallRewritesModifiedExtension(t *testing.T) {
	t.Parallel()
	p := newTestPiInstaller(t)
	if err := p.Install(); err != nil {
		t.Fatalf("initial install: %v", err)
	}
	writeTestFile(t, p.extensionFile(), "old extension")
	if got := p.Status(); got.Status != StatusOutdated {
		t.Fatalf("status after extension change: %+v", got)
	}
	if err := p.Install(); err != nil {
		t.Fatalf("upgrade install: %v", err)
	}
	data, err := os.ReadFile(p.extensionFile())
	if err != nil || string(data) != piMessagingExtension {
		t.Fatalf("installed extension = %q, err = %v", data, err)
	}
	if got := p.Status(); got.Status != StatusCurrent {
		t.Fatalf("status after upgrade: %+v", got)
	}
}

func TestPiStatusTracksOwnedExtension(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name       string
		seed       func(t *testing.T, p *PiInstaller)
		wantStatus Status
		wantDetail string
	}{
		{
			name:       "missing",
			seed:       func(t *testing.T, p *PiInstaller) {},
			wantStatus: StatusNotInstalled,
			wantDetail: "written at the next Pi launch",
		},
		{
			name:       "modified",
			seed:       func(t *testing.T, p *PiInstaller) { writeTestFile(t, p.extensionFile(), "old extension") },
			wantStatus: StatusOutdated,
			wantDetail: "is out of date",
		},
		{
			name: "current",
			seed: func(t *testing.T, p *PiInstaller) {
				if err := p.Install(); err != nil {
					t.Fatalf("install: %v", err)
				}
			},
			wantStatus: StatusCurrent,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			p := newTestPiInstaller(t)
			tt.seed(t, p)
			got := p.Status()
			if got.Status != tt.wantStatus || !strings.Contains(got.Detail, tt.wantDetail) {
				t.Fatalf("status = %+v, want %s with detail containing %q", got, tt.wantStatus, tt.wantDetail)
			}
		})
	}
}

func TestPiInstallerNeedsResolvedDirs(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	noExtensionDir := &PiInstaller{Home: home}
	if err := noExtensionDir.Install(); err == nil {
		t.Errorf("install without an extension dir succeeded")
	}
	if got := noExtensionDir.Status(); got.Status != StatusNotInstalled {
		t.Errorf("status without an extension dir: %+v", got)
	}
	noHome := &PiInstaller{ExtensionDir: filepath.Join(home, "pi")}
	if err := noHome.Install(); err == nil {
		t.Errorf("install without a Pi home succeeded")
	}
	if got := noHome.Status(); got.Status != StatusNotInstalled || got.Detail != "home dir not resolved" {
		t.Errorf("status without a Pi home: %+v", got)
	}
}

func TestPiInstallDryRunTouchesNothing(t *testing.T) {
	t.Parallel()
	p := newTestPiInstaller(t)

	var log bytes.Buffer
	if err := p.InstallWithOptions(InstallOptions{DryRun: true, Log: &log}); err != nil {
		t.Fatalf("dry-run install: %v", err)
	}
	if want := "would write Pi extension " + p.extensionFile(); !strings.Contains(log.String(), want) {
		t.Errorf("dry-run log missing %q: %q", want, log.String())
	}
	if _, err := os.Stat(p.ExtensionDir); !os.IsNotExist(err) {
		t.Errorf("dry-run created %s (err=%v)", p.ExtensionDir, err)
	}
}

// TestPiMessagingExtensionBridgesSubagents keeps the sub-agent wiring the
// extension must forward to `questmaster hook`.
func TestPiMessagingExtensionBridgesSubagents(t *testing.T) {
	t.Parallel()
	for _, hook := range []string{
		`subagentEvents?.on?.("subagents:started", forwardSubagent("subagent_start"));`,
		`subagentEvents?.on?.("subagents:completed", forwardSubagent("subagent_stop"));`,
		`subagentEvents?.on?.("subagents:failed", forwardSubagent("subagent_stop"));`,
	} {
		if !strings.Contains(piMessagingExtension, hook) {
			t.Errorf("Pi extension missing sub-agent bridge %q", hook)
		}
	}
}

func TestPiAskUser(t *testing.T) {
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("Node is unavailable")
	}
	if err := exec.Command(node, "--experimental-strip-types", "-e", "").Run(); err != nil {
		t.Skip("Node TypeScript type stripping is unavailable")
	}
	extension, err := filepath.Abs(filepath.Join("assets", "questmaster-pi-messaging.ts"))
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 15*time.Second)
	defer cancel()
	out, err := piNodeCommand(t, ctx, node, filepath.Join("testdata", "pi_ask_user.mjs"), extension).CombinedOutput()
	if err != nil {
		t.Fatalf("Pi ask_user check: %v\n%s", err, out)
	}
}
