//go:build linux || darwin

package agent

import (
	"context"
	"fmt"

	"github.com/alexivison/questmaster/internal/codexnative"
	"github.com/alexivison/questmaster/internal/hooks"
)

var codexRuntime = Runtime{
	Hook:                HookCodex,
	Headless:            true,
	HoldsQuestions:      true,
	NeedsPrivateRuntime: true,
	newHookInstaller:    func(func() string) hooks.Installer { return hooks.NewCodexInstaller("") },
	send:                sendCodex,
	conversationRuntime: codexConversationRuntime,
	marker:              codexnative.MarkerName,
	validateMarker: func(dir string) error {
		_, err := codexnative.SocketPath(dir)
		return err
	},
}

func sendCodex(ctx context.Context, msg InboxMessage) error {
	m := msg.Manifest
	dir, err := m.RuntimeDirOrLegacy()
	if err != nil {
		return err
	}
	enabled, err := codexnative.Enabled(dir)
	if err != nil {
		return err
	}
	if !enabled {
		return ErrInboxUnavailable
	}
	threadID := m.ExtraString("codex_thread_id")
	for _, a := range m.Agents {
		if a.Name == "codex" && a.ResumeID != "" {
			threadID = a.ResumeID
			break
		}
	}
	if err := codexnative.SendWithCheck(ctx, dir, threadID, msg.Text, msg.BeforeSend); err != nil {
		return fmt.Errorf("Codex native delivery: %w", err)
	}
	return nil
}
