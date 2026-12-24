//go:build linux || darwin

package launcher

import "github.com/alexivison/questmaster/internal/state"

// RecordActual stores the model and effort harness reported at start, only when
// they changed.
func RecordActual(store *state.Store, sessionID, harness, model, effort string) error {
	current, err := store.Read(sessionID)
	if err != nil {
		return err
	}
	if m, e := current.ActualAgentRuntime(); m == model && e == effort {
		return nil
	}
	return store.Update(sessionID, func(m *state.Manifest) {
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == harness {
				m.Agents[i].ActualModel, m.Agents[i].ActualReasoningEffort = model, effort
			}
		}
	})
}

// RecordMode stores the mode of harness's worker. Only the jump calls it with
// the TUI; the switch back to headless is a relaunch (session.SwitchToHeadless).
// endSwitch, when not nil, changes the manifest in the same write: it ends the
// switching flag the jump set, so the TUI's own exit hook counts.
func RecordMode(store *state.Store, sessionID, harness, mode string, endSwitch func(*state.Manifest)) error {
	return store.Update(sessionID, func(m *state.Manifest) {
		if endSwitch != nil {
			endSwitch(m)
		}
		for i := range m.Agents {
			if m.Agents[i].Role == "agent" && m.Agents[i].Name == harness {
				m.Agents[i].Mode = mode
			}
		}
	})
}
