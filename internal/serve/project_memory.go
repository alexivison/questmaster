package serve

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strings"

	"github.com/alexivison/questmaster/internal/config"
	"github.com/alexivison/questmaster/internal/state"
)

// projectMemoryWindowName names the tmux window that edits a project's note.
const projectMemoryWindowName = "memory"

// ProjectMemoryEditResult names the window that opened a project's note in an editor.
type ProjectMemoryEditResult struct {
	ProjectID string `json:"project_id"`
	SessionID string `json:"session_id"`
	WindowID  string `json:"window_id"`
}

// projectMemoryEditPayload is the data of project.memory.edit.
type projectMemoryEditPayload struct {
	ProjectID string `json:"project_id"`
	SessionID string `json:"session_id"`
}

// mutateProjectMemoryEdit opens a project's note in an editor. It starts a window
// named memory in the attached session, on that session's tmux server, running
// `qm memory edit` for the project's folder through the user's shell. The session
// can be a master, a worker or a plain shell, in this project, another project or
// none: the note edited is the project's. The window closes when the editor exits,
// so the user edits the note in the terminal the session is attached to.
func (s *Server) mutateProjectMemoryEdit(ctx context.Context, raw json.RawMessage) (any, error) {
	payload, err := decodeProjectMemoryEditPayload(raw)
	if err != nil {
		return nil, err
	}
	projectID, err := requiredValue("project_id", payload.ProjectID)
	if err != nil {
		return nil, err
	}
	sessionID, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	// The project must be one the tracker lists. Its folder is the one qm memory
	// edit names, so the edit reads the project's note whatever folder the session
	// is in.
	project, err := s.project(projectID)
	if err != nil {
		return nil, err
	}
	store := s.mutationStore()
	manifest, err := store.Read(sessionID)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, fmt.Errorf("session %q not found", sessionID)
	}
	if err != nil {
		return nil, err
	}
	router, err := s.mutationRouter(store)
	if err != nil {
		return nil, err
	}
	handle, err := router.Route(manifest)
	if err != nil {
		return nil, err
	}
	// The window starts in the project's folder too, so its start directory does
	// not depend on the session's folder.
	windowID, err := handle.Client().NewWindow(ctx, sessionID, projectMemoryWindowName, project.Path,
		projectMemoryEditCommand(projectMemoryShell(), store.Root(), projectMemoryBinary(), project.Path))
	if err != nil {
		return nil, err
	}
	return ProjectMemoryEditResult{ProjectID: projectID, SessionID: sessionID, WindowID: windowID}, nil
}

func decodeProjectMemoryEditPayload(raw json.RawMessage) (projectMemoryEditPayload, error) {
	var payload projectMemoryEditPayload
	if len(raw) == 0 {
		return payload, nil
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return projectMemoryEditPayload{}, fmt.Errorf("decode project memory edit: %w", err)
	}
	return payload, nil
}

// projectMemoryEditCommand is the shell command the memory window runs. A tmux
// window inherits only the tmux server's environment, which does not carry the
// EDITOR or VISUAL that a shell startup file exports. The edit therefore runs
// through the session's shell as an interactive shell, which reads that file.
// The qm binary edits the project's note against the state root this server
// reads. A failed edit waits for Enter, so its message stays on screen when the
// window would otherwise close.
func projectMemoryEditCommand(shell, stateRoot, bin, projectPath string) string {
	edit := "export " + state.StateRootEnv + "=" + config.ShellQuote(stateRoot) + "; " +
		config.ShellQuote(bin) + " memory edit --project " + config.ShellQuote(projectPath) +
		` || { s=$?; printf '\nmemory edit failed (exit %s); press Enter to close.' "$s"; read -r _; }`
	return "unset TMUX TMUX_PANE TMUX_TMPDIR; " + config.ShellQuote(shell) + " -i -c " + config.ShellQuote(edit)
}

// projectMemoryShell is the shell a memory window runs its command through: the
// user's SHELL, or /bin/sh when SHELL is unset or blank.
func projectMemoryShell() string {
	if shell := strings.TrimSpace(os.Getenv("SHELL")); shell != "" {
		return shell
	}
	return "/bin/sh"
}

// projectMemoryBinary is the qm binary a memory window runs: the one that launches
// the session (QUESTMASTER_BIN), else this process's own executable.
func projectMemoryBinary() string {
	if bin := os.Getenv("QUESTMASTER_BIN"); bin != "" {
		return bin
	}
	if exe, err := os.Executable(); err == nil {
		return exe
	}
	return "questmaster"
}
