// Package hooks installs and uninstalls the per-agent integrations that drive
// questmaster's state tracker. Each Installer owns its agent-native files and
// removes only Questmaster-managed state on uninstall.
package hooks

import (
	_ "embed"
	"fmt"
	"io"
	"sort"
	"strings"
)

// AssetTag is the tag value written into agent config files alongside
// hook entries we own. The tag identifies entries the installer is
// allowed to remove on uninstall. Bumping this value requires reviewing
// the round-trip behaviour for every agent's config format.
const AssetTag = "v1"

// InstallOptions configures hook install side effects.
type InstallOptions struct {
	DryRun bool
	Log    io.Writer
}

func (o InstallOptions) normalized() InstallOptions {
	if o.Log == nil {
		o.Log = io.Discard
	}
	return o
}

func logf(opts InstallOptions, format string, args ...interface{}) {
	opts = opts.normalized()
	fmt.Fprintf(opts.Log, format+"\n", args...)
}

// ScriptTemplate is the embedded shell-script body. The `__AGENT__`
// placeholder is substituted with the agent name at install time.
//
//go:embed assets/questmaster-state.sh
var ScriptTemplate string

// GuardScriptTemplate is the embedded worker-guard hook script, for the
// harnesses whose hooks run a command (Claude and Codex). It passes the
// harness's tool call to `questmaster guard check` and prints the verdict.
//
//go:embed assets/questmaster-guard.sh
var GuardScriptTemplate string

//go:embed assets/questmaster-prompt.sh
var PromptScriptTemplate string

// Status enumerates the per-agent installation states reported by
// `questmaster hooks status`.
type Status string

const (
	StatusCurrent      Status = "Current"
	StatusOutdated     Status = "Outdated"
	StatusUntrusted    Status = "Untrusted"
	StatusModified     Status = "Modified"
	StatusNotInstalled Status = "NotInstalled"
)

// Report is the per-agent status row.
type Report struct {
	Agent  string
	Status Status
	Detail string
}

// Installer is the per-agent contract. Implementations are registered with Manager.
type Installer interface {
	// Name is the agent identifier used in CLI arguments and hook payloads.
	Name() string
	// InstallWithOptions writes/updates hooks with optional dry-run/logging.
	InstallWithOptions(InstallOptions) error
	// Uninstall removes only files or entries the installer owns. Leaves other
	// user-managed hooks/config alone.
	Uninstall() error
	// Status reports the current install state. Never returns an error;
	// installer-internal problems surface in Report.Detail.
	Status() Report
}

// Manager orchestrates registered installers.
type Manager struct {
	installers map[string]Installer
	order      []string
}

// NewManager returns an empty installer manager.
func NewManager() *Manager {
	return &Manager{installers: map[string]Installer{}}
}

// Register adds or replaces an installer by name.
func (m *Manager) Register(inst Installer) {
	if _, ok := m.installers[inst.Name()]; !ok {
		m.order = append(m.order, inst.Name())
	}
	m.installers[inst.Name()] = inst
	sort.Strings(m.order)
}

// Names returns the registered agent names in stable order.
func (m *Manager) Names() []string {
	out := make([]string, len(m.order))
	copy(out, m.order)
	return out
}

// Resolve returns the installer for the named agent.
func (m *Manager) Resolve(name string) (Installer, error) {
	inst, ok := m.installers[name]
	if !ok {
		return nil, fmt.Errorf("unknown agent %q (known: %s)", name, strings.Join(m.Names(), ", "))
	}
	return inst, nil
}

// InstallWithOptions runs installation with optional dry-run/logging.
func (m *Manager) InstallWithOptions(agents []string, opts InstallOptions) error {
	opts = opts.normalized()
	selected, err := m.resolveSelection(agents)
	if err != nil {
		return err
	}
	for _, inst := range selected {
		name := inst.Name()
		if err := inst.InstallWithOptions(opts); err != nil {
			return fmt.Errorf("%s install: %w", name, err)
		}
	}
	return nil
}

func (m *Manager) resolveSelection(agents []string) ([]Installer, error) {
	names := m.selection(agents)
	selected := make([]Installer, 0, len(names))
	for _, name := range names {
		inst, err := m.Resolve(name)
		if err != nil {
			return nil, err
		}
		selected = append(selected, inst)
	}
	return selected, nil
}

// UninstallWithOptions runs uninstallation with optional dry-run/logging.
func (m *Manager) UninstallWithOptions(agents []string, opts InstallOptions) error {
	opts = opts.normalized()
	selected, err := m.resolveSelection(agents)
	if err != nil {
		return err
	}
	for _, inst := range selected {
		name := inst.Name()
		if opts.DryRun {
			logf(opts, "questmaster: dry-run: would uninstall %s hooks", name)
			continue
		}
		if err := inst.Uninstall(); err != nil {
			return fmt.Errorf("%s uninstall: %w", name, err)
		}
	}
	return nil
}

// Status returns one Report per requested agent (or all if empty).
func (m *Manager) Status(agents []string) ([]Report, error) {
	names := m.selection(agents)
	out := make([]Report, 0, len(names))
	for _, name := range names {
		inst, err := m.Resolve(name)
		if err != nil {
			return nil, err
		}
		out = append(out, inst.Status())
	}
	return out, nil
}

// CheckCurrent returns false if any selected agent isn't Current. Used
// by `hooks install --check`.
func (m *Manager) CheckCurrent(agents []string) (bool, []Report, error) {
	reports, err := m.Status(agents)
	if err != nil {
		return false, nil, err
	}
	for _, r := range reports {
		if r.Status != StatusCurrent {
			return false, reports, nil
		}
	}
	return true, reports, nil
}

func (m *Manager) selection(agents []string) []string {
	if len(agents) == 0 {
		return m.Names()
	}
	return append([]string(nil), agents...)
}

// RenderScript fills the embedded template for a given agent. Exposed
// for installer implementations (and tests).
func RenderScript(agent string) string {
	return strings.ReplaceAll(ScriptTemplate, "__AGENT__", agent)
}

// RenderPromptScript fills the embedded prompt script for a given agent.
func RenderPromptScript(agent string) string {
	return strings.ReplaceAll(PromptScriptTemplate, "__AGENT__", agent)
}

// RenderGuardScript fills the embedded guard script for a given agent.
func RenderGuardScript(agent string) string {
	return strings.ReplaceAll(GuardScriptTemplate, "__AGENT__", agent)
}
