//go:build linux || darwin

package agent

import (
	"fmt"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/alexivison/questmaster/internal/hooks"
	"github.com/alexivison/questmaster/internal/state"
)

var piRuntime = Runtime{
	Hook:                HookPi,
	CheckInstall:        checkPiInstall,
	Install:             installPiExtension,
	ValidateRuntimeDir:  validatePiRuntimeDir,
	RecoverResumeID:     recoverPiResumeID,
	NeedsPrivateRuntime: true,
	AccentFile:          "pi-accent",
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

func validatePiRuntimeDir(dir string) error {
	_, err := state.PiSocketPath(dir)
	return err
}

var (
	piSessionFile    = regexp.MustCompile(`^\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-\d{2}-\d{3}Z_([A-Za-z0-9_-]+)\.jsonl$`)
	piSessionUUIDish = regexp.MustCompile(`^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$`)
)

// recoverPiResumeID captures Pi's resume UUID from hook state and stores it
// in both the typed agent entry and the legacy extra field.
func recoverPiResumeID(store *state.Store, m state.Manifest) (bool, error) {
	resumeID, ok := readPiResumeID(store.Root(), m.SessionID)
	if !ok {
		return false, nil
	}
	if piResumePersisted(m, resumeID) {
		return false, nil
	}

	if err := store.Update(m.SessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Name == "pi" {
				m.Agents[i].ResumeID = resumeID
			}
		}
		m.SetExtra("pi_session_id", resumeID)
	}); err != nil {
		return false, err
	}
	return true, nil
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
