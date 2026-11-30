//go:build linux || darwin

package serve

import "github.com/alexivison/questmaster/internal/tmuxconfig"

const (
	topicTmuxHooks       = "tmux_hooks"
	maxHookNotifications = 64
)

// TmuxHookUpdate is an invalidation. Consumers re-read any affected tmux state.
// Refresh is set on subscription and when a watcher or subscriber falls behind.
type TmuxHookUpdate struct {
	Refresh       bool                          `json:"refresh,omitempty"`
	Notifications []tmuxconfig.HookNotification `json:"notifications,omitempty"`
}

func mergeTmuxHookUpdates(a, b TmuxHookUpdate) TmuxHookUpdate {
	if a.Refresh || b.Refresh {
		return TmuxHookUpdate{Refresh: true}
	}
	if len(a.Notifications) == 0 {
		return b
	}
	if len(b.Notifications) == 0 {
		return a
	}
	notifications := make([]tmuxconfig.HookNotification, 0, min(maxHookNotifications, len(a.Notifications)+len(b.Notifications)))
	seen := make(map[tmuxconfig.HookNotification]struct{}, cap(notifications))
	for _, batch := range [][]tmuxconfig.HookNotification{a.Notifications, b.Notifications} {
		for _, signal := range batch {
			if _, ok := seen[signal]; ok {
				continue
			}
			if len(notifications) == maxHookNotifications {
				return TmuxHookUpdate{Refresh: true}
			}
			seen[signal] = struct{}{}
			notifications = append(notifications, signal)
		}
	}
	return TmuxHookUpdate{Notifications: notifications}
}
