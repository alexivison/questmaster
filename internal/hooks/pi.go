package hooks

import (
	_ "embed"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"

	"github.com/alexivison/questmaster/internal/state"
)

//go:embed assets/questmaster-pi-messaging.ts
var piMessagingExtension string

// PiInstaller writes the Questmaster-owned Pi extension under the state root.
type PiInstaller struct {
	// Home is the resolved Pi config directory ($PI_HOME or ~/.pi). Install,
	// Uninstall and Status require it to resolve. Override only in tests.
	Home string
	// ExtensionDir is the Questmaster-owned directory the extension is written
	// to, state.PiExtensionDir of the state root. Pi loads the file with -e.
	ExtensionDir string
}

// NewPiInstaller resolves $PI_HOME / $HOME and the state root.
func NewPiInstaller(home string) *PiInstaller {
	if home == "" {
		home = os.Getenv("PI_HOME")
	}
	if home == "" {
		if h := os.Getenv("HOME"); h != "" {
			home = filepath.Join(h, ".pi")
		}
	}
	return &PiInstaller{Home: home, ExtensionDir: state.PiExtensionDir(state.StateRoot())}
}

// Name implements Installer.
func (p *PiInstaller) Name() string { return "pi" }

// Install implements Installer.
func (p *PiInstaller) Install() error {
	return p.InstallWithOptions(InstallOptions{})
}

// InstallWithOptions writes the owned extension. The owned file is left
// untouched when it already holds the bundled asset.
func (p *PiInstaller) InstallWithOptions(opts InstallOptions) error {
	opts = opts.normalized()
	if p.Home == "" {
		return errors.New("pi home not resolved (set $PI_HOME or $HOME)")
	}
	if p.ExtensionDir == "" {
		return errors.New("pi extension dir not resolved (state root is unset)")
	}
	if p.ownedExtensionCurrent() {
		return nil
	}
	if opts.DryRun {
		logf(opts, "questmaster: dry-run: would write Pi extension %s", p.extensionFile())
		return nil
	}
	if err := os.MkdirAll(p.ExtensionDir, 0o700); err != nil {
		return err
	}
	return atomicWriteMode(p.extensionFile(), []byte(piMessagingExtension), 0o600)
}

// Uninstall implements Installer. It removes the owned extension.
func (p *PiInstaller) Uninstall() error {
	if p.Home == "" {
		return errors.New("pi home not resolved")
	}
	if p.ExtensionDir == "" {
		return nil
	}
	if err := os.Remove(p.extensionFile()); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("remove Pi extension: %w", err)
	}
	return nil
}

// Status implements Installer.
func (p *PiInstaller) Status() Report {
	if p.Home == "" {
		return Report{Agent: "pi", Status: StatusNotInstalled, Detail: "home dir not resolved"}
	}
	if p.ExtensionDir == "" {
		return Report{Agent: "pi", Status: StatusNotInstalled, Detail: "state root not resolved"}
	}
	path := p.extensionFile()
	data, err := os.ReadFile(path)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return Report{Agent: "pi", Status: StatusNotInstalled, Detail: "written at the next Pi launch"}
	case err != nil:
		return Report{Agent: "pi", Status: StatusOutdated, Detail: fmt.Sprintf("Pi extension at %s is unreadable: %v", path, err)}
	case string(data) != piMessagingExtension:
		return Report{Agent: "pi", Status: StatusOutdated, Detail: fmt.Sprintf("Pi extension at %s is out of date; the next Pi launch or hooks install rewrites it", path)}
	}
	return Report{Agent: "pi", Status: StatusCurrent}
}

// extensionFile is the Questmaster-owned extension file. Callers check that
// ExtensionDir is set first.
func (p *PiInstaller) extensionFile() string {
	return filepath.Join(p.ExtensionDir, state.PiExtensionFileName)
}

// ownedExtensionCurrent reports whether the owned extension already holds the
// bundled asset.
func (p *PiInstaller) ownedExtensionCurrent() bool {
	if p.ExtensionDir == "" {
		return false
	}
	data, err := os.ReadFile(p.extensionFile())
	return err == nil && string(data) == piMessagingExtension
}
