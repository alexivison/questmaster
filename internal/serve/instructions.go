//go:build linux || darwin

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

// instructionsWindowName names the tmux window that edits instructions.
const instructionsWindowName = "instructions"

// InstructionsEditResult names the window that opened instructions in an editor.
// ProjectID is set only for a project's instructions.
type InstructionsEditResult struct {
	Audience  string `json:"audience"`
	ProjectID string `json:"project_id,omitempty"`
	SessionID string `json:"session_id"`
	WindowID  string `json:"window_id"`
}

// InstructionsResetResult is the reply to instructions.reset. Audience and
// ProjectID say what was reset; ProjectID is set only for a project's instructions.
// Reset removes the saved file: a general master or worker file returns to the
// built-in default, and any other slot becomes empty.
type InstructionsResetResult struct {
	Audience  string `json:"audience"`
	ProjectID string `json:"project_id,omitempty"`
}

// instructionsPayload is the data of instructions.edit and instructions.reset.
type instructionsPayload struct {
	Audience  string `json:"audience"`
	ProjectID string `json:"project_id"`
	SessionID string `json:"session_id"`
}

func decodeInstructionsPayload(raw json.RawMessage) (instructionsPayload, error) {
	var payload instructionsPayload
	if len(raw) == 0 {
		return payload, nil
	}
	if err := json.Unmarshal(raw, &payload); err != nil {
		return instructionsPayload{}, fmt.Errorf("decode instructions: %w", err)
	}
	return payload, nil
}

// instructionsScope validates the audience and the optional project of an
// instructions mutation. A project must be one the tracker lists; without one the
// scope is general. It returns the project's folder, or "" for general.
func (s *Server) instructionsScope(payload instructionsPayload) (audience, projectPath string, err error) {
	audience, err = state.ParseInstructionAudience(payload.Audience)
	if err != nil {
		return "", "", err
	}
	if payload.ProjectID == "" {
		return audience, "", nil
	}
	project, err := s.project(payload.ProjectID)
	if err != nil {
		return "", "", err
	}
	return audience, project.Path, nil
}

// mutateInstructionsEdit opens one audience's instructions in an editor. It starts
// a window named instructions in the attached session, on that session's tmux server,
// running `qm instructions edit` through the user's shell. Without project_id the
// general instructions are edited, in the session's own folder; with one, that
// project's, in its folder. The session can be a master, a worker or a plain shell,
// in any project. The window closes when the editor exits.
func (s *Server) mutateInstructionsEdit(ctx context.Context, raw json.RawMessage) (any, error) {
	payload, err := decodeInstructionsPayload(raw)
	if err != nil {
		return nil, err
	}
	sessionID, err := requiredValue("session_id", payload.SessionID)
	if err != nil {
		return nil, err
	}
	audience, projectPath, err := s.instructionsScope(payload)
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
	// The window starts in the project's folder, or the session's for general
	// instructions, so its start directory does not depend on anything else.
	cwd := projectPath
	if cwd == "" {
		cwd = manifest.Cwd
	}
	windowID, err := handle.Client().NewWindow(ctx, sessionID, instructionsWindowName, cwd,
		instructionsEditCommand(instructionsShell(), store.Root(), instructionsBinary(), audience, projectPath))
	if err != nil {
		return nil, err
	}
	return InstructionsEditResult{Audience: audience, ProjectID: payload.ProjectID, SessionID: sessionID, WindowID: windowID}, nil
}

// instructionsEditCommand is the shell command the instructions window runs. A tmux
// window inherits only the tmux server's environment, which does not carry the
// EDITOR or VISUAL that a shell startup file exports, so the edit runs through the
// session's shell as an interactive shell, which reads that file. The qm binary edits
// against the state root this server reads. A failed edit waits for Enter, so its
// message stays on screen when the window would otherwise close. An empty projectPath
// edits the general instructions.
func instructionsEditCommand(shell, stateRoot, bin, audience, projectPath string) string {
	scope := "--global"
	if projectPath != "" {
		scope = "--project " + config.ShellQuote(projectPath)
	}
	edit := "export " + state.StateRootEnv + "=" + config.ShellQuote(stateRoot) + "; " +
		config.ShellQuote(bin) + " instructions edit --audience " + config.ShellQuote(audience) + " " + scope +
		` || { s=$?; printf '\ninstructions edit failed (exit %s); press Enter to close.' "$s"; read -r _; }`
	return "unset TMUX TMUX_PANE TMUX_TMPDIR; " + config.ShellQuote(shell) + " -i -c " + config.ShellQuote(edit)
}

// instructionsShell is the shell an instructions window runs its command through:
// the user's SHELL, or /bin/sh when SHELL is unset or blank.
func instructionsShell() string {
	if shell := strings.TrimSpace(os.Getenv("SHELL")); shell != "" {
		return shell
	}
	return "/bin/sh"
}

// instructionsBinary is the qm binary an instructions window runs: the one that
// launches the session (QUESTMASTER_BIN), else this process's own executable.
func instructionsBinary() string {
	if bin := os.Getenv("QUESTMASTER_BIN"); bin != "" {
		return bin
	}
	if exe, err := os.Executable(); err == nil {
		return exe
	}
	return "questmaster"
}

// mutateInstructionsReset removes one audience's saved instructions in one scope.
// A scope with no saved file is left as it is.
func (s *Server) mutateInstructionsReset(raw json.RawMessage) (any, error) {
	payload, err := decodeInstructionsPayload(raw)
	if err != nil {
		return nil, err
	}
	audience, _, err := s.instructionsScope(payload)
	if err != nil {
		return nil, err
	}
	if err := state.NewInstructionsStore(s.mutationStore().Root()).Reset(audience, payload.ProjectID); err != nil {
		return nil, err
	}
	return InstructionsResetResult{Audience: audience, ProjectID: payload.ProjectID}, nil
}
