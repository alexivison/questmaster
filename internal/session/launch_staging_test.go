//go:build linux || darwin

package session

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmux/tmuxtest"
)

// tmux 3.8 rejects a command of about 16.3 KB or more ("command too long").
const tmuxCommandLimit = 16000

// fakeAgentSource stands in for an agent binary. It records the argv, working
// directory and environment it was started with under $QM_FAKE_OUT.
const fakeAgentSource = `#!/bin/sh
for arg do printf '%s\0' "$arg"; done > "$QM_FAKE_OUT.argv"
pwd -P > "$QM_FAKE_OUT.pwd"
/usr/bin/env > "$QM_FAKE_OUT.env"
`

func writeFakeAgent(t *testing.T) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "fake-agent")
	if err := os.WriteFile(path, []byte(fakeAgentSource), 0o755); err != nil {
		t.Fatal(err)
	}
	return path
}

func useAgentRegistry(t *testing.T, svc *Service, name, cli string) {
	t.Helper()
	registry, err := agent.NewRegistry(&agent.Config{
		Agents: map[string]agent.AgentConfig{name: {CLI: cli}},
		Roles:  agent.RolesConfig{Agent: &agent.RoleConfig{Agent: name, Window: -1}},
	})
	if err != nil {
		t.Fatal(err)
	}
	svc.Registry = registry
}

// maxNote returns a note of exactly the 8 KiB limit made of unit repeated. It
// starts and ends with a visible character, which a stored note is trimmed to.
func maxNote(unit string) string {
	n := state.InstructionsLimit
	return strings.Repeat(unit, n/len(unit)+1)[:n-1] + "."
}

type stagingNote struct {
	name string
	text string
	// overflowsWorker is whether even a worker's launch passes the tmux limit
	// unstaged. Every master's does with any max-size note.
	overflowsWorker bool
}

// The notes a launch has to survive: the largest one, and two that shell
// quoting expands, apostrophes fourfold.
func stagingNotes() []stagingNote {
	return []stagingNote{
		{"max-size prose", maxNote("Prefer table-driven tests and small functions.\n"), false},
		{"apostrophes", maxNote("'"), true},
		{"mixed quotes", maxNote("it's \"quoted\" 'a' $HOME $(id) `x` \\ \n"), true},
	}
}

// respawnsAfter returns the respawn-pane calls made after call index from.
func respawnsAfter(runner *mockRunner, from int) []callRecord {
	var out []callRecord
	for _, c := range runner.calls[from:] {
		if len(c.args) > 0 && c.args[0] == "respawn-pane" {
			out = append(out, c)
		}
	}
	return out
}

// agentRun is what the fake agent recorded about how it was started.
type agentRun struct {
	argv []string
	pwd  string
	env  string
}

// runLaunch runs a launch command as tmux's default shell would.
func runLaunch(t *testing.T, command string) agentRun {
	t.Helper()
	out := filepath.Join(t.TempDir(), "out")
	cmd := exec.Command("/bin/sh", "-c", command)
	cmd.Env = append(os.Environ(), "QM_FAKE_OUT="+out)
	if output, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("run launch command: %v\n%s", err, output)
	}
	read := func(suffix string) string {
		data, err := os.ReadFile(out + suffix)
		if err != nil {
			t.Fatalf("the agent recorded no %s: %v", suffix, err)
		}
		return string(data)
	}
	var env []string
	for _, line := range strings.Split(read(".env"), "\n") {
		// The shell sets these itself, and they follow how many shells ran.
		if strings.HasPrefix(line, "_=") || strings.HasPrefix(line, "SHLVL=") || strings.HasPrefix(line, "QM_FAKE_OUT=") {
			continue
		}
		env = append(env, line)
	}
	sort.Strings(env) // a shell lists its exports in an order that follows how many ran
	return agentRun{
		argv: strings.Split(strings.TrimSuffix(read(".argv"), "\x00"), "\x00"),
		pwd:  read(".pwd"),
		env:  strings.Join(env, "\n"),
	}
}

// assertStagedLaunch checks one agent launch, as tmux received it and as the
// agent receives it. note is the project's shared instructions the launch carries.
func assertStagedLaunch(t *testing.T, agentName string, launch callRecord, runtimeDir, cwd, note string, overflows bool) {
	t.Helper()
	sent := launch.sent[len(launch.sent)-1]
	script := filepath.Join(runtimeDir, launchScriptName)
	if want := "cd -- " + config.ShellQuote(cwd) + " || exit 1; exec /bin/sh " + config.ShellQuote(script); sent != want {
		t.Fatalf("tmux received %q, want %q", sent, want)
	}
	if len(sent) >= tmuxCommandLimit {
		t.Fatalf("tmux received a %d byte command, over the %d byte budget", len(sent), tmuxCommandLimit)
	}
	unstaged := launch.args[len(launch.args)-1]
	if overflows && len(unstaged) <= tmuxCommandLimit {
		t.Fatalf("the unstaged launch is %d bytes, under the %d byte limit: the note no longer exercises staging", len(unstaged), tmuxCommandLimit)
	}

	info, err := os.Lstat(script)
	if err != nil {
		t.Fatal(err)
	}
	if !info.Mode().IsRegular() || info.Mode().Perm() != 0o600 {
		t.Fatalf("launch script mode = %v, want a regular 0600 file", info.Mode())
	}
	if dir, err := os.Stat(runtimeDir); err != nil || dir.Mode().Perm()&0o077 != 0 {
		t.Fatalf("runtime dir = %v, %v, want one only its owner can use", dir, err)
	}
	body, err := os.ReadFile(script)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.HasPrefix(string(body), "#!/bin/sh\ncommand -p unlink \"$0\" 2>/dev/null\n") {
		t.Fatalf("launch script starts %q, want a shebang and the unlink", string(body)[:min(len(body), 80)])
	}

	// The agent gets the same argv, working directory and environment as it
	// would from the unstaged command, and the full note in its prompt.
	direct := runLaunch(t, unstaged)
	viaScript := runLaunch(t, sent)
	if !equalStrings(direct.argv, viaScript.argv) {
		t.Fatalf("staged argv differs from the unstaged launch:\n staged:   %q\n unstaged: %q", viaScript.argv, direct.argv)
	}
	if direct.pwd != viaScript.pwd || !strings.Contains(viaScript.pwd, filepath.Base(cwd)) {
		t.Fatalf("working directory staged = %q, unstaged = %q, want %q", viaScript.pwd, direct.pwd, cwd)
	}
	if direct.env != viaScript.env {
		t.Fatalf("staged environment differs from the unstaged launch:\n%s", envDiff(direct.env, viaScript.env))
	}
	framed := "<project-shared-instructions>\n" + note + "\n</project-shared-instructions>"
	if agentName == "codex" {
		// Codex takes the prompt as a TOML string, Go-quoted.
		quoted := strconv.Quote(framed)
		framed = quoted[1 : len(quoted)-1]
	}
	found := false
	for _, arg := range viaScript.argv {
		if strings.Contains(arg, framed) {
			found = true
		}
	}
	if !found {
		t.Fatalf("no argument of the staged launch carries the full note (%d bytes)", len(note))
	}
	if _, err := os.Lstat(script); !os.IsNotExist(err) {
		t.Fatalf("launch script survived its run: %v", err)
	}
}

func equalStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// A launch carries the project's shared instructions in its system prompt. With the
// largest note, or a note that shell quoting expands, the command passes the
// size tmux accepts, so every launch goes to tmux as a short command that runs
// a private script. Masters and workers on each harness.
func TestStartStagesLaunchCommandsPastTheTmuxLimit(t *testing.T) {
	fake := writeFakeAgent(t)
	// Codex runs through the launcher binary; a bare run would be this test binary.
	t.Setenv("QUESTMASTER_BIN", fake)
	for _, agentName := range []string{"claude", "codex", "pi"} {
		t.Run(agentName, func(t *testing.T) {
			svc, runner := setupService(t)
			// Each ID stays short: a Pi socket path has a 103 byte limit.
			clock := int64(1700000000)
			svc.Now = func() int64 { clock++; return clock }
			useAgentRegistry(t, svc, agentName, fake)
			for _, note := range stagingNotes() {
				t.Run(note.name, func(t *testing.T) {
					masterCwd, workerCwd := t.TempDir(), t.TempDir()
					addSharedInstructionsProject(t, svc.Store.Root(), masterCwd, note.text)
					addSharedInstructionsProject(t, svc.Store.Root(), workerCwd, note.text)

					before := len(runner.calls)
					master, err := svc.Start(t.Context(), StartOpts{Cwd: masterCwd, Class: "paladin"})
					if err != nil {
						t.Fatalf("Start master: %v", err)
					}
					launches := respawnsAfter(runner, before)
					if len(launches) != 1 {
						t.Fatalf("master Start made %d respawns, want 1", len(launches))
					}
					assertStagedLaunch(t, agentName, launches[0], master.RuntimeDir, masterCwd, note.text, true)

					before = len(runner.calls)
					worker, err := svc.Start(t.Context(), StartOpts{Cwd: workerCwd, MasterID: master.SessionID, Title: "staged worker"})
					if err != nil {
						t.Fatalf("Start worker: %v", err)
					}
					launches = respawnsAfter(runner, before)
					if len(launches) != 1 {
						t.Fatalf("worker Start made %d respawns, want 1", len(launches))
					}
					assertStagedLaunch(t, agentName, launches[0], worker.RuntimeDir, workerCwd, note.text, note.overflowsWorker)
				})
			}
		})
	}
}

// Continue of a stopped session and the restart of an exited agent relaunch
// through the same script, and a legacy session with no private runtime gets
// one for it.
func TestContinueAndRestartStageLaunchCommands(t *testing.T) {
	t.Parallel()
	note := stagingNotes()[1].text
	for _, tt := range []struct {
		name   string
		stop   func(runner *mockRunner, id string)
		legacy bool
	}{
		{name: "stopped session", stop: func(r *mockRunner, id string) { delete(r.sessions, id) }},
		{name: "exited agent", stop: func(r *mockRunner, id string) { r.deadPanes[r.sessionPane(id)] = "17" }},
		{name: "exited agent of a legacy session", stop: func(r *mockRunner, id string) { r.deadPanes[r.sessionPane(id)] = "17" }, legacy: true},
	} {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			svc, runner := setupService(t)
			svc.Now = uniqueSessionClock()
			useAgentRegistry(t, svc, "claude", writeFakeAgent(t))
			cwd := t.TempDir()
			addSharedInstructionsProject(t, svc.Store.Root(), cwd, note)
			started, err := svc.Start(t.Context(), StartOpts{Cwd: cwd, Class: "paladin", ResumeIDs: map[string]string{"claude": "resume-1"}})
			if err != nil {
				t.Fatal(err)
			}
			if tt.legacy {
				if err := svc.Store.Update(started.SessionID, func(m *state.Manifest) { m.RuntimeDir = "" }); err != nil {
					t.Fatal(err)
				}
				if err := os.RemoveAll(started.RuntimeDir); err != nil {
					t.Fatal(err)
				}
			}
			tt.stop(runner, started.SessionID)

			before := len(runner.calls)
			if _, err := svc.Continue(t.Context(), started.SessionID); err != nil {
				t.Fatalf("Continue: %v", err)
			}
			launches := respawnsAfter(runner, before)
			if len(launches) != 1 {
				t.Fatalf("Continue made %d respawns, want 1", len(launches))
			}
			m, err := svc.Store.Read(started.SessionID)
			if err != nil {
				t.Fatal(err)
			}
			if m.RuntimeDir != started.RuntimeDir {
				t.Fatalf("manifest runtime dir = %q, want the private %q", m.RuntimeDir, started.RuntimeDir)
			}
			assertStagedLaunch(t, "claude", launches[0], m.RuntimeDir, cwd, note, true)
			if !strings.Contains(launches[0].args[len(launches[0].args)-1], "--resume 'resume-1'") {
				t.Fatalf("relaunch does not resume the saved conversation: %q", launches[0].args)
			}
		})
	}
}

func TestStageLaunchCommandRefusesAnUnusableRuntimeDir(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	if cmd, err := stageLaunchCommand(filepath.Join(dir, "missing"), "exec true"); err == nil {
		t.Fatalf("staged into a missing runtime dir: %q", cmd)
	}
	link := filepath.Join(dir, "link")
	if err := os.Symlink(dir, link); err != nil {
		t.Fatal(err)
	}
	if cmd, err := stageLaunchCommand(link, "exec true"); err == nil {
		t.Fatalf("staged through a symlinked runtime dir: %q", cmd)
	}
	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 1 {
		t.Fatalf("a refused staging left files behind: %v, %v", entries, err)
	}
}

// envDiff lists the lines only one of two environments has.
func envDiff(a, b string) string {
	has := func(set, line string) bool {
		for _, l := range strings.Split(set, "\n") {
			if l == line {
				return true
			}
		}
		return false
	}
	var out []string
	for _, l := range strings.Split(a, "\n") {
		if !has(b, l) {
			out = append(out, "unstaged only: "+l)
		}
	}
	for _, l := range strings.Split(b, "\n") {
		if !has(a, l) {
			out = append(out, "staged only:   "+l)
		}
	}
	return strings.Join(out, "\n")
}

// On a real tmux server a master and a worker each launch with a max-size note
// heavy in quotes, which passes the command size tmux accepts when it goes in
// one argument. The agent receives the whole prompt, and the script is gone.
func TestIntegrationStartPassesAMaxSizeQuoteHeavyNoteToTheAgent(t *testing.T) {
	tmuxtest.RequireIntegration(t)
	runner := baseIndexOneRunner(t)
	received := t.TempDir()
	// The fake agent writes its argv under the session's ID, through a rename
	// so a reader sees it whole.
	script := fmt.Sprintf(`out=%q/"$QUESTMASTER_SESSION"
for arg do printf '%%s\0' "$arg"; done > "$out.partial" && mv "$out.partial" "$out"
exec sleep 600
`, received)
	// A worker starts headless, so its pane runs the launcher, which takes the
	// session flags after "--". A stand-in launcher records its argv the same way.
	stub := filepath.Join(t.TempDir(), "qm")
	if err := os.WriteFile(stub, []byte("#!/bin/sh\n"+script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("QUESTMASTER_BIN", stub)
	svc := fakeAgentService(t, runner, script)
	clock := time.Now().UnixNano()
	svc.Now = func() int64 { clock++; return clock } // a worker's ID must differ from its master's
	ctx := t.Context()
	masterCwd, workerCwd := t.TempDir(), t.TempDir()
	masterNote, workerNote := stagingNotes()[2].text, stagingNotes()[1].text
	addSharedInstructionsProject(t, svc.Store.Root(), masterCwd, masterNote)
	addSharedInstructionsProject(t, svc.Store.Root(), workerCwd, workerNote)

	master, err := svc.Start(ctx, StartOpts{Cwd: masterCwd, Class: "paladin"})
	if err != nil {
		t.Fatalf("Start master with a max-size note: %v", err)
	}
	worker, err := svc.Spawn(ctx, master.SessionID, SpawnOpts{Title: "note worker", Cwd: workerCwd, Registry: svc.Registry})
	if err != nil {
		t.Fatalf("Spawn worker with a max-size note: %v", err)
	}

	for _, launch := range []struct {
		result StartResult
		note   string
	}{{master, masterNote}, {worker, workerNote}} {
		out := filepath.Join(received, launch.result.SessionID)
		waitForFile(t, out)
		data, err := os.ReadFile(out)
		if err != nil {
			t.Fatal(err)
		}
		framed := "<project-shared-instructions>\n" + launch.note + "\n</project-shared-instructions>"
		found := false
		for _, arg := range strings.Split(strings.TrimSuffix(string(data), "\x00"), "\x00") {
			found = found || strings.Contains(arg, framed)
		}
		if !found {
			t.Fatalf("%s: no argument of the agent carries the full %d byte note", launch.result.SessionID, len(launch.note))
		}
		if _, err := os.Lstat(filepath.Join(launch.result.RuntimeDir, launchScriptName)); !os.IsNotExist(err) {
			t.Fatalf("%s: launch script survived its run: %v", launch.result.SessionID, err)
		}
		waitForPane(t, runner, launch.result.SessionID, func(p livePane) bool { return p.role == tmux.RoleAgent && p.dead == "0" })
	}
}
