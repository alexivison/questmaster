//go:build linux || darwin

package agent

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/launcher"
	"github.com/alexivison/questmaster/internal/state"
)

var piRuntime = Runtime{
	Hook:                HookPi,
	Headless:            true,
	NeedsPrivateRuntime: true,
	AccentFile:          "pi-accent",
	newHookInstaller:    func() hooks.Installer { return hooks.NewPiInstaller("") },
	checkInstall:        checkPiInstall,
	install:             installPiExtension,
	validateRuntimeDir:  validatePiRuntimeDir,
	recoverResumeID:     recoverPiResumeID,
	send:                sendPi,
}

func piInstaller(root string) *hooks.PiInstaller {
	installer := hooks.NewPiInstaller("")
	installer.ExtensionDir = state.PiExtensionDir(root)
	return installer
}

func checkPiInstall(root string) error {
	if err := piInstaller(root).CheckLegacyExtensionSymlink(); err != nil {
		return fmt.Errorf("install Pi extension: %w", err)
	}
	return nil
}

func installPiExtension(root string) error {
	if err := piInstaller(root).Install(); err != nil {
		return fmt.Errorf("install Pi extension: %w", err)
	}
	return nil
}

// validatePiRuntimeDir checks both sockets the runtime directory holds: the
// extension's, and the launcher's, whose name is one byte longer.
func validatePiRuntimeDir(dir string) error {
	if _, err := state.PiSocketPath(dir); err != nil {
		return err
	}
	_, err := launcher.SocketPath(dir)
	return err
}

var (
	piSessionFile    = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-\d{3}Z_([A-Za-z0-9_-]+)\.jsonl$`)
	piSessionUUIDish = regexp.MustCompile(`^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$`)
)

// recoverPiResumeID captures Pi's resume UUID from hook state and stores it
// in both the typed agent entry and the legacy extra field.
func recoverPiResumeID(store *state.Store, sessionID string, m state.Manifest) (bool, error) {
	resumeID, ok := readPiResumeID(store.Root(), sessionID)
	if !ok {
		return false, nil
	}
	if piResumePersisted(m, resumeID) {
		return false, nil
	}

	var changed bool
	err := store.Update(sessionID, func(m *state.Manifest) {
		if m.AgentName() != "pi" || piResumePersisted(*m, resumeID) {
			return
		}
		for i := range m.Agents {
			if m.Agents[i].Name == "pi" {
				m.Agents[i].ResumeID = resumeID
			}
		}
		m.SetExtra("pi_session_id", resumeID)
		changed = true
	})
	return changed && err == nil, err
}

func readPiResumeID(root, sessionID string) (string, bool) {
	ss, err := state.LoadSessionStateAt(root, sessionID)
	if err != nil || ss == nil || ss.Version != state.SchemaVersion {
		return "", false
	}
	pane, ok := ss.Panes["agent"]
	if !ok || (pane.Agent != "" && pane.Agent != "pi") {
		return "", false
	}
	if id := cleanPiResumeID(pane.PiSessionID); id != "" {
		return id, true
	}
	if id := piResumeIDFromSessionFile(pane.SessionFile); id != "" {
		return id, true
	}
	return "", false
}

func piResumeIDFromSessionFile(sessionFile string) string {
	sessionFile = strings.TrimSpace(sessionFile)
	if sessionFile == "" {
		return ""
	}
	match := piSessionFile.FindStringSubmatch(filepath.Base(sessionFile))
	if len(match) != 2 {
		return ""
	}
	return cleanPiResumeID(match[1])
}

func cleanPiResumeID(id string) string {
	id = strings.TrimSpace(id)
	if id == "" || !piSessionUUIDish.MatchString(id) {
		return ""
	}
	return state.SanitizeResumeID(id)
}

func piResumePersisted(m state.Manifest, resumeID string) bool {
	if m.ExtraString("pi_session_id") != resumeID {
		return false
	}
	for _, spec := range m.Agents {
		if spec.Name == "pi" && spec.ResumeID != resumeID {
			return false
		}
	}
	return true
}
