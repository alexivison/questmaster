// Package tmuxconfig owns the files used to start Questmaster's dedicated tmux
// server. The user config and status script are created once; enforced settings
// are regenerated before each server start.
package tmuxconfig

import (
	"context"
	"crypto/sha256"
	_ "embed"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/palette"
	"github.com/alexivison/questmaster/internal/tmux"
)

//go:embed assets/questmaster.conf.tmpl
var template []byte

//go:embed assets/theme.conf.tmpl
var themeTemplate string

//go:embed assets/git-status.sh
var statusScript []byte

//go:embed assets/enforced-block.conf
var enforcedBlock string

// FilePaths names the shared user files and label-specific generated files.
type FilePaths struct {
	Config       string `json:"config"`
	Theme        string `json:"theme"`
	Enforced     string `json:"enforced"`
	Reload       string `json:"reload"`
	StatusScript string `json:"status_script"`
}

// Paths returns paths for the effective label without creating anything. Writers
// validate the label before using the generated paths.
func Paths(root string) FilePaths {
	label, err := tmux.EffectiveLabel()
	if err != nil {
		label = "questmaster"
	}
	return PathsForLabel(root, label)
}

// PathsForLabel keeps recorded session routes independent of the current
// creation label. Callers must pass a validated named label.
func PathsForLabel(root, label string) FilePaths {
	abs, err := filepath.Abs(root)
	if err != nil {
		abs = filepath.Clean(root)
	}
	dir := filepath.Join(abs, "tmux")
	return FilePaths{
		Config:       filepath.Join(dir, "questmaster.conf"),
		Theme:        filepath.Join(dir, "theme.conf"),
		Enforced:     filepath.Join(dir, "enforced."+label+".conf"),
		Reload:       filepath.Join(dir, "reload."+label+".conf"),
		StatusScript: filepath.Join(dir, "git-status.sh"),
	}
}

// Template renders the built-in user config for root without writing it.
func Template(root string) string {
	paths := Paths(root)
	replacer := strings.NewReplacer(
		"{{STATUS_SCRIPT}}", quotePath(paths.StatusScript),
		"{{THEME_CONFIG}}", quotePath(paths.Theme),
	)
	return replacer.Replace(string(template))
}

func renderStatusScript() string {
	script := string(statusScript)
	for name, hex := range palette.Colors() {
		script = strings.ReplaceAll(script, "{{"+name+"}}", hex)
	}
	return script
}

func quotePath(path string) string {
	return "'" + strings.ReplaceAll(path, "'", "'\\''") + "'"
}

// EnsureUserFiles creates the user-owned files only when absent. Existing files
// must be regular files owned by this process's uid; their content is untouched.
func EnsureUserFiles(root string) error {
	paths := Paths(root)
	if err := ensureDir(filepath.Dir(paths.Config)); err != nil {
		return err
	}
	if err := createOnce(paths.Config, []byte(Template(root)), 0o600); err != nil {
		return err
	}
	return createOnce(paths.StatusScript, []byte(renderStatusScript()), 0o700)
}

// WriteEnforced atomically replaces Questmaster's enforced settings.
func WriteEnforced(root string) error {
	label, err := tmux.EffectiveLabel()
	if err != nil {
		return err
	}
	paths := PathsForLabel(root, label)
	dir := filepath.Dir(paths.Enforced)
	if err := ensureDir(dir); err != nil {
		return err
	}
	block := enforcedBlock
	// These options are read at draw time, so session-local accents survive
	// reloads and windows created by the user inherit the same theme.
	colors := palette.Colors()
	colors["session_accent"] = palette.Display("")
	for name, hex := range palette.Source().Display {
		colors["color_"+name] = hex
	}
	names := make([]string, 0, len(colors))
	for name := range colors {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		block += fmt.Sprintf("set -g @questmaster_%s '%s'\n", name, colors[name])
	}
	hash := RootMarker(root, label)
	block = strings.Replace(block, "<sha256 of the absolute state root>", hash, 1)
	qm, err := config.ResolveQuestmasterCmd("")
	if err != nil {
		// A standalone/test build may have no questmaster shim on PATH.
		// The running executable can still handle the hook for that build.
		exe, exeErr := os.Executable()
		if exeErr != nil {
			return fmt.Errorf("resolve cleanup command: %w", err)
		}
		if testing.Testing() {
			return errors.New("tmux cleanup hook would run the Go test binary; set a questmaster stub on PATH in this test")
		}
		qm = config.ShellQuote(exe)
	}
	shellCommand := qm + " tmux session-closed --server " + config.ShellQuote(label) + " -- #{q:hook_session_name}"
	hook := `run-shell -b "` + tmuxQuoted(shellCommand) + `"`
	block += "set-hook -g session-closed \"" + tmuxQuoted(hook) + "\"\n"
	block += hookNotificationConfig(filepath.Dir(dir), label)
	// The binding in an existing user config may still name the old shared
	// enforced.conf. Regenerating it here also upgrades that binding in memory.
	block += "set -g @questmaster_reload_file " + quotePath(paths.Reload) + "\n"
	block += "bind-key R source-file -F '#{@questmaster_reload_file}' \\; display-message 'Questmaster tmux config reloaded'\n"
	if err := replaceGenerated(paths.Enforced, block); err != nil {
		return err
	}
	// The original status script is user-owned. Keep it intact and use a
	// generated copy for the shared theme, whose colour arguments may evolve.
	statusPath := filepath.Join(dir, "theme-git-status.sh")
	theme := strings.ReplaceAll(themeTemplate, "{{STATUS_SCRIPT}}", "bash "+quotePath(statusPath))
	if err := replaceGenerated(statusPath, renderStatusScript()); err != nil {
		return err
	}
	if err := replaceGenerated(paths.Theme, theme); err != nil {
		return err
	}
	return replaceGenerated(paths.Reload, reloadScript(paths))
}

// EnsureGenerated creates missing generated files for a label when an older
// installation has only the shared enforced.conf. Existing files are checked
// but left intact so config check can diagnose edits to them.
func EnsureGenerated(root string) error {
	label, err := tmux.EffectiveLabel()
	if err != nil {
		return err
	}
	paths := PathsForLabel(root, label)
	for _, path := range []string{paths.Enforced, paths.Reload, paths.Theme, filepath.Join(filepath.Dir(paths.Config), "theme-git-status.sh")} {
		if err := validateExisting(path); errors.Is(err, os.ErrNotExist) {
			return WriteEnforced(root)
		} else if err != nil {
			return err
		}
	}
	return nil
}

func reloadScript(paths FilePaths) string {
	return "source-file " + quotePath(paths.Config) + "\nsource-file " + quotePath(paths.Enforced) + "\n"
}

func replaceGenerated(path, content string) error {
	dir := filepath.Dir(path)
	if err := validateExisting(path); err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	f, err := os.CreateTemp(dir, ".generated-*")
	if err != nil {
		return fmt.Errorf("create generated config temp file: %w", err)
	}
	defer os.Remove(f.Name())
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return err
	}
	if _, err := f.WriteString(content); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(f.Name(), path); err != nil {
		return fmt.Errorf("replace generated config: %w", err)
	}
	return nil
}

func tmuxQuoted(s string) string {
	return strings.NewReplacer(`\`, `\\`, `"`, `\"`, `$`, `\$`).Replace(s)
}

// RootMarker binds a state root to one dedicated tmux label. The value carries
// the label and the SHA-256 of the cleaned absolute root.
func RootMarker(root, label string) string {
	paths := PathsForLabel(root, label)
	absoluteRoot := filepath.Dir(filepath.Dir(paths.Config))
	return fmt.Sprintf("%s:%x", label, sha256.Sum256([]byte(absoluteRoot)))
}

// OwnsRoot reports whether a server's marker belongs to root and label.
func OwnsRoot(marker, root, label string) bool {
	return marker == RootMarker(root, label)
}

// Prepare creates user files if needed and regenerates enforced settings.
func Prepare(root string) error {
	if _, err := tmux.EffectiveLabel(); err != nil {
		return err
	}
	if err := EnsureUserFiles(root); err != nil {
		return err
	}
	return WriteEnforced(root)
}

func ensureDir(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return err
	}
	info, err := os.Lstat(dir)
	if err != nil {
		return err
	}
	if !info.IsDir() || !ownedByCurrentUser(info) {
		return fmt.Errorf("unsafe tmux config directory: %s", dir)
	}
	return os.Chmod(dir, 0o700)
}

func createOnce(path string, data []byte, mode os.FileMode) error {
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, mode)
	if errors.Is(err, os.ErrExist) {
		return validateExisting(path)
	}
	if err != nil {
		return fmt.Errorf("create %s: %w", path, err)
	}
	if _, err := f.Write(data); err != nil {
		f.Close()
		os.Remove(path)
		return err
	}
	if err := f.Chmod(mode); err != nil {
		f.Close()
		os.Remove(path)
		return err
	}
	if err := f.Close(); err != nil {
		os.Remove(path)
		return err
	}
	return nil
}

func validateExisting(path string) error {
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() || !ownedByCurrentUser(info) {
		return fmt.Errorf("unsafe tmux config file: %s", path)
	}
	return nil
}

func ownedByCurrentUser(info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Getuid())
}

// Check validates a file on a throwaway private tmux socket. It first parses
// the file, then sources it to expose runtime errors. Reported config errors
// are returned as strings; setup failures are returned as errors.
func Check(ctx context.Context, file string, enforced ...string) ([]string, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	absoluteFile, err := filepath.Abs(file)
	if err != nil {
		return nil, err
	}
	var enforcedFile string
	if len(enforced) > 0 {
		enforcedFile, err = filepath.Abs(enforced[0])
		if err != nil {
			return nil, err
		}
	}
	dir, err := os.MkdirTemp("/tmp", "qmcheck-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	server := tmux.SocketServerWithConfig(filepath.Join(dir, "socket"), "/dev/null")
	defer func() {
		stopCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		// Clear the session-closed hooks first. Stopping the server closes its
		// session, and tmux 3.6 runs session-closed hooks then, so the state-root
		// hook would write its marker after Check returned.
		_, _ = server.Run(stopCtx, "set-hook", "-gu", "session-closed")
		_, _ = server.Run(stopCtx, "kill-server")
	}()
	if _, err := server.Run(ctx, "new-session", "-d", "-s", "qm-config-check", "sleep 60"); err != nil {
		return nil, err
	}
	if output, err := runSource(ctx, server, "source-file", "-n", absoluteFile); err != nil {
		return configErrors(output, err), nil
	}
	if enforcedFile != "" {
		if output, err := runSource(ctx, server, "source-file", "-n", enforcedFile); err != nil {
			return configErrors(output, err), nil
		}
		wrapper := filepath.Join(dir, "reload.conf")
		if err := os.WriteFile(wrapper, []byte(reloadScript(FilePaths{Config: absoluteFile, Enforced: enforcedFile})), 0o600); err != nil {
			return nil, err
		}
		absoluteFile = wrapper
	}
	if output, err := runSource(ctx, server, "source-file", absoluteFile); err != nil {
		return configErrors(output, err), nil
	}
	return []string{}, nil
}

func runSource(ctx context.Context, server tmux.Server, args ...string) (string, error) {
	out, err := server.Command(ctx, args...).CombinedOutput()
	if errors.Is(err, exec.ErrWaitDelay) {
		err = nil
	}
	return strings.TrimSpace(string(out)), err
}

func configErrors(output string, err error) []string {
	if output != "" {
		return strings.Split(output, "\n")
	}
	return []string{err.Error()}
}
