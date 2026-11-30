package tmuxconfig

import (
	"path/filepath"
	"strings"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/tmux"
)

// Register built-in tmux hooks here when a Questmaster consumer needs them.
// Each managed server signals independently even when it shares a state root.
var forwardedHooks = []string{"session-closed"}

const hookMarkerPrefix = "tmux-hook."

// HookNotification identifies a hook whose server state may have changed.
type HookNotification struct {
	Server string `json:"server"`
	Name   string `json:"name"`
}

func hookNotificationConfig(root, server string) string {
	var block strings.Builder
	for _, name := range forwardedHooks {
		path := filepath.Join(root, hookMarkerPrefix+server+"."+name)
		// Rewrite a single byte so successive signals are observable by the
		// file watcher. No event data or history is stored in the marker.
		path = strings.ReplaceAll(path, "#", "##")
		shellCommand := "umask 077; printf . > " + config.ShellQuote(path)
		hook := `run-shell -b "` + tmuxQuoted(shellCommand) + `"`
		block.WriteString("set-hook -g " + name + "[7100] \"" + tmuxQuoted(hook) + "\"\n")
	}
	return block.String()
}

// ParseHookNotification recognizes the marker names written by the generated hooks.
func ParseHookNotification(base string) (HookNotification, bool) {
	name, ok := strings.CutPrefix(base, hookMarkerPrefix)
	if !ok {
		return HookNotification{}, false
	}
	server, hook, ok := strings.Cut(name, ".")
	if !ok || tmux.ValidateNamedLabel(server) != nil {
		return HookNotification{}, false
	}
	for _, name := range forwardedHooks {
		if name == hook {
			return HookNotification{Server: server, Name: hook}, true
		}
	}
	return HookNotification{}, false
}
