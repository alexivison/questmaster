package cmd

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func TestRootNoArgs_ShowsHelp(t *testing.T) {
	t.Parallel()

	root := NewRootCmd()
	var out bytes.Buffer
	root.SetArgs([]string{})
	root.SetOut(&out)
	root.SetErr(&bytes.Buffer{})

	if err := root.Execute(); err != nil {
		t.Fatalf("root execute: %v", err)
	}

	if !strings.Contains(out.String(), "Usage:") {
		t.Fatalf("expected no-args help output, got:\n%s", out.String())
	}
}

func TestRemovedTUICommandsAreUnknown(t *testing.T) {
	t.Parallel()

	for _, args := range [][]string{
		{"picker"},
		{"resize", "qm-r"},
	} {
		root := NewRootCmd()
		root.SetArgs(args)
		root.SetOut(&bytes.Buffer{})
		root.SetErr(&bytes.Buffer{})
		if err := root.Execute(); err == nil {
			t.Fatalf("expected %v to be unknown", args)
		}
	}
}

func TestExecuteHookUsesFastPath(t *testing.T) {
	t.Parallel()

	var fullCalled bool
	var errOut bytes.Buffer

	err := executeWithArgs(
		[]string{"hook", "--session", "../bad", "claude", "starting"},
		bytes.NewReader(nil),
		&bytes.Buffer{},
		&errOut,
		func() *cobra.Command {
			fullCalled = true
			return &cobra.Command{Use: "questmaster"}
		},
	)
	if err != nil {
		t.Fatalf("execute hook fast path: %v", err)
	}
	if fullCalled {
		t.Fatal("hook invocation constructed the full root command")
	}
	if !strings.Contains(errOut.String(), "invalid QUESTMASTER_SESSION") {
		t.Fatalf("stderr: got %q", errOut.String())
	}
}

func TestHookFastPathInvalidSessionMatchesHookCommand(t *testing.T) {
	t.Parallel()

	args := []string{"--session", "../bad", "claude", "starting"}

	var fastErr bytes.Buffer
	handled, err := executeHookFastPath(args, bytes.NewReader(nil), &fastErr)
	if err != nil {
		t.Fatalf("fast path: %v", err)
	}
	if !handled {
		t.Fatal("fast path did not handle valid hook shape")
	}

	root := NewRootCmd()
	var cobraErr bytes.Buffer
	root.SetArgs(append([]string{"hook"}, args...))
	root.SetIn(bytes.NewReader(nil))
	root.SetOut(&bytes.Buffer{})
	root.SetErr(&cobraErr)
	if err := root.Execute(); err != nil {
		t.Fatalf("hook command: %v", err)
	}

	if fastErr.String() != cobraErr.String() {
		t.Fatalf("stderr differs\nfast: %q\ncobra: %q", fastErr.String(), cobraErr.String())
	}
}

func TestHookHelpFallsBackToRootCommand(t *testing.T) {
	t.Parallel()

	var rootCalled bool
	root := NewRootCmd()

	var want bytes.Buffer
	root.SetArgs([]string{"hook", "--help"})
	root.SetOut(&want)
	root.SetErr(&bytes.Buffer{})
	if err := root.Execute(); err != nil {
		t.Fatalf("full hook help: %v", err)
	}

	var got bytes.Buffer
	err := executeWithArgs(
		[]string{"hook", "--help"},
		bytes.NewReader(nil),
		&got,
		&bytes.Buffer{},
		func() *cobra.Command {
			rootCalled = true
			return NewRootCmd()
		},
	)
	if err != nil {
		t.Fatalf("execute hook help: %v", err)
	}
	if !rootCalled {
		t.Fatal("hook help should fall back to the root command")
	}
	if want.String() != got.String() {
		t.Fatalf("hook help differs\nwant:\n%s\ngot:\n%s", want.String(), got.String())
	}
}

func TestHelpSubcommand_Runs(t *testing.T) {
	t.Parallel()

	root := NewRootCmd()
	var out bytes.Buffer
	root.SetArgs([]string{"help"})
	root.SetOut(&out)
	root.SetErr(&bytes.Buffer{})

	if err := root.Execute(); err != nil {
		t.Fatalf("help execute: %v", err)
	}

	if out.Len() == 0 {
		t.Fatal("expected help output")
	}
	if bytes.Contains(out.Bytes(), []byte("\n  config")) {
		t.Fatalf("help should not show config command, got:\n%s", out.String())
	}
}

func TestConfigSubcommandRemoved(t *testing.T) {
	t.Parallel()

	root := NewRootCmd()
	root.SetArgs([]string{"config", "init"})
	root.SetOut(&bytes.Buffer{})
	root.SetErr(&bytes.Buffer{})

	if err := root.Execute(); err == nil {
		t.Fatal("expected config subcommand to be unknown")
	}
}

func TestVersionSubcommand_PrintsVersion(t *testing.T) {
	t.Parallel()

	root := NewRootCmd()
	var out bytes.Buffer
	root.SetArgs([]string{"version"})
	root.SetOut(&out)
	root.SetErr(&bytes.Buffer{})

	if err := root.Execute(); err != nil {
		t.Fatalf("version execute: %v", err)
	}

	if !bytes.Contains(out.Bytes(), []byte("questmaster")) {
		t.Fatalf("expected version output to contain 'questmaster', got: %s", out.String())
	}
}

// The app build stamps one version into the bundle's Info.plist and into qm; the installer
// checks they match, so the link-time stamp must reach `version --json`.
func TestVersionReportsLinkTimeStamp(t *testing.T) {
	t.Parallel()

	const stamp = "v9.9.9-stamp-test"
	bin := filepath.Join(t.TempDir(), "qm")
	build := exec.Command("go", "build", "-buildvcs=false", "-ldflags=-X github.com/alexivison/questmaster/cmd.stampedVersion="+stamp, "-o", bin, "..")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build: %v\n%s", err, out)
	}
	version := exec.Command(bin, "version", "--json")
	version.Env = append(os.Environ(), "QUESTMASTER_STATE_ROOT="+t.TempDir())
	out, err := version.Output()
	if err != nil {
		t.Fatalf("version --json: %v", err)
	}
	var got struct {
		Version string `json:"version"`
	}
	if err := json.Unmarshal(out, &got); err != nil {
		t.Fatalf("decode %q: %v", out, err)
	}
	if got.Version != stamp {
		t.Fatalf("version = %q, want %q", got.Version, stamp)
	}
}

func TestSpawnReasoningEffortFlag(t *testing.T) {
	t.Parallel()

	flag := newWorkerSpawnCmd(nil, nil, "").Flags().Lookup("reasoning-effort")
	if flag == nil {
		t.Fatal("worker spawn --reasoning-effort flag is not registered")
	}
	if !strings.Contains(flag.Usage, "agent harness") {
		t.Fatalf("worker spawn --reasoning-effort help should describe harness-specific levels: %q", flag.Usage)
	}
}

func TestSessionNewModelAndReasoningEffortFlags(t *testing.T) {
	t.Parallel()

	flags := newSessionNewCmd(nil, nil, "", nil).Flags()

	for _, name := range []string{"model", "color", "class", "shell", "cwd", "prompt", "prompt-file", "agent", "resume-agent"} {
		if flags.Lookup(name) == nil {
			t.Fatalf("session new --%s flag is not registered", name)
		}
	}

	flag := flags.Lookup("reasoning-effort")
	if flag == nil {
		t.Fatal("session new --reasoning-effort flag is not registered")
	}
	if !strings.Contains(flag.Usage, "agent harness") {
		t.Fatalf("session new --reasoning-effort help should describe harness-specific levels: %q", flag.Usage)
	}
	for _, name := range []string{"attach", "layout", "from-app", "master-id"} {
		if flags.Lookup(name) != nil {
			t.Fatalf("session new still has the removed --%s flag", name)
		}
	}
}

// A CLI send may queue behind other senders to the same pane, so the CLI's
// client gets the longer send timeout. The daemon keeps tmux's default: an alert
// that fails to send is retried on the next tick.
func TestSendTimeoutIsLongerForTheCLIThanForTheDaemon(t *testing.T) {
	t.Setenv("QUESTMASTER_TMUX_LABEL", "dev_current")
	root := t.TempDir()
	if err := state.RecordTmuxServerLabel(root, "dev_previous"); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name   string
		client *tmux.Client
		want   time.Duration
	}{
		{"CLI", newCLITmuxClient(root), cliSendTimeout},
		{"daemon", newDaemonTmuxClient(root), tmux.DefaultSendTimeout},
	} {
		t.Run(tc.name, func(t *testing.T) {
			router, err := tmuxroute.NewProduction(state.OpenStore(root), tc.client)
			if err != nil {
				t.Fatal(err)
			}
			for _, manifest := range []state.Manifest{{TmuxServer: "dev_current"}, {TmuxServer: "dev_previous"}} {
				handle, err := router.Route(manifest)
				if err != nil {
					t.Fatal(err)
				}
				if got := handle.Client().SendTimeout; got != tc.want {
					t.Errorf("%s route %q SendTimeout = %s, want %s", tc.name, handle.Label(), got, tc.want)
				}
			}
		})
	}
	if cliSendTimeout <= tmux.DefaultSendTimeout {
		t.Errorf("cliSendTimeout %s is not longer than the default %s", cliSendTimeout, tmux.DefaultSendTimeout)
	}
}

// The old command names are gone, with no alias or pointer: cobra's own
// unknown-command error is all an agent that still has one in a prompt sees.
func TestOldCommandNamesAreUnknown(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{
		{"spawn", "x"}, {"start"}, {"list"}, {"sessions"}, {"status", "qm-x"}, {"read", "qm-x"}, {"chat"},
		{"workers"}, {"continue", "qm-x"}, {"delete", "qm-x"}, {"handoff"}, {"prune"}, {"tui", "qm-x"},
		{"headless", "qm-x"}, {"state", "log", "qm-x"}, {"repo", "color", "x", "red"}, {"models", "claude"},
		{"attach", "qm-x"}, {"completion", "zsh"},
		{"agent", "query", "names"}, {"session", "prune", "bogus", "--dry-run"}, {"session", "spawn", "x"}, {"worker", "start"}, {"artifact", "rm", "1"},
	} {
		root := NewRootCmd(WithDeps(setupStore(t), tmux.NewClient(allPassRunner())))
		root.SetOut(&bytes.Buffer{})
		root.SetErr(&bytes.Buffer{})
		root.SetArgs(args)
		err := root.Execute()
		if err == nil || !strings.Contains(err.Error(), "unknown command") {
			t.Errorf("%v error = %v, want an unknown command error", args, err)
		}
	}
}

// Every visible command is one of the fifteen nouns and verbs the help lists;
// plumbing that installed scripts and launchers call stays hidden.
func TestRootTreeShape(t *testing.T) {
	t.Parallel()
	root := NewRootCmd(WithDeps(setupStore(t), tmux.NewClient(allPassRunner())))
	var visible []string
	hidden := map[string]bool{}
	for _, c := range root.Commands() {
		if c.Hidden {
			hidden[c.Name()] = true
			continue
		}
		visible = append(visible, c.Name())
	}
	want := []string{"agent", "artifact", "daemon", "guard", "hooks", "instructions", "pr", "project", "quest", "send", "session", "skills", "tmux", "version", "worker"}
	sort.Strings(visible)
	if !reflect.DeepEqual(visible, want) {
		t.Fatalf("top-level commands = %v, want %v", visible, want)
	}
	if !hidden["hook"] {
		t.Fatalf("hook should be hidden, hidden = %v", hidden)
	}
	for _, path := range [][]string{{"guard", "check"}, {"agent", "claude"}, {"agent", "codex"}, {"agent", "pi"}, {"tmux", "session-closed"}, {"daemon", "run"}, {"daemon", "check-upgrade"}} {
		c, _, err := root.Find(path)
		if err != nil || !c.Hidden || c.Name() != path[len(path)-1] {
			t.Fatalf("%v should be a hidden command, got %v, %v", path, c, err)
		}
	}
	for _, path := range [][]string{{"daemon", "start"}, {"daemon", "stop"}, {"daemon", "status"}} {
		c, _, err := root.Find(path)
		if err != nil || c.Hidden || c.Name() != path[len(path)-1] {
			t.Fatalf("%v should be visible, got %v, %v", path, c, err)
		}
	}
}

// Every command group, and every command that has children, rejects a stray
// word. A command with its own RunE and children (session prune) needs Args.
func TestCommandsWithChildrenRejectStrayArguments(t *testing.T) {
	t.Parallel()
	root := NewRootCmd(WithDeps(setupStore(t), tmux.NewClient(allPassRunner())))
	var walk func(c *cobra.Command)
	walk = func(c *cobra.Command) {
		if len(c.Commands()) > 0 && c.Parent() != nil && c.Args == nil {
			t.Errorf("%s has subcommands and no Args, so a stray word is accepted", c.CommandPath())
		}
		for _, sub := range c.Commands() {
			walk(sub)
		}
	}
	walk(root)
}

// The argv that internal/serve/mutations.go and the Pi extension build must
// resolve to a command and parse its flags and arguments, so renaming a command
// or flag here fails a test instead of only the hand-written argv strings there.
func TestCallerArgvParses(t *testing.T) {
	t.Parallel()
	for _, args := range [][]string{
		{"worker", "spawn", "--cwd", "/tmp/w", "--agent", "codex", "--model", "m", "--reasoning-effort", "high", "--prompt-file", "-", "--master", "qm-master", "--", "worker title"},
		{"worker", "spawn", "--master", "qm-master"},
		{"session", "new", "--cwd", "/tmp/p", "--agent", "codex", "--model", "m", "--reasoning-effort", "high", "--color", "violet", "--class", "wizard", "--prompt-file", "-", "--", "session title"},
		{"session", "new", "--cwd", "/tmp/p", "--shell", "--", "plain terminal"},
		{"session", "continue", "qm-stopped"},
		{"session", "delete", "qm-old"},
		{"worker", "tui", "qm-w"},
		{"worker", "headless", "qm-w"},
		{"worker", "ls", "--master", "qm-master"},
		{"quest", "ls", "--project", "/workspace"},
		{"guard", "check", "--agent", "pi", "--session", "qm-w"},
		{"hook", "pi", "working"},
	} {
		root := NewRootCmd(WithDeps(setupStore(t), tmux.NewClient(allPassRunner())))
		c, rest, err := root.Find(args)
		if err != nil {
			t.Errorf("%v: find: %v", args, err)
			continue
		}
		if err := c.ParseFlags(rest); err != nil {
			t.Errorf("%v: flags: %v", args, err)
			continue
		}
		if err := c.ValidateArgs(c.Flags().Args()); err != nil {
			t.Errorf("%v: args: %v", args, err)
		}
		if c.RunE == nil && c.Run == nil {
			t.Errorf("%v resolved to %s, which is not runnable", args, c.CommandPath())
		}
	}
}
