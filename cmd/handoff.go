package cmd

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"

	"github.com/alexivison/questmaster/internal/daemon"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newHandoffCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	var notesFile string
	var status bool
	cmd := &cobra.Command{
		Use:   "handoff [master-id] --notes-file <file>",
		Short: "Start fresh conversations for a master and its workers",
		Long: `Queue a handoff for a master and its live workers. Notes are a JSON object
mapping each session ID to a non-blank startup prompt. Include the master and
every live worker. A note for a stopped worker is staged for its next Continue.

The command returns after queuing. The daemon waits for idle turn boundaries and
replaces the agent processes in their recorded panes. Use --status to inspect
the pending or latest handoff. Omit master-id when running from the master.`,
		Args: cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			ctx := cmd.Context()
			var masterID string
			if len(args) > 0 {
				masterID = args[0]
			} else {
				var err error
				masterID, err = discoverMasterSessionRouted(ctx, store, router)
				if err != nil {
					return err
				}
			}
			if status {
				if notesFile != "" {
					return errors.New("--status and --notes-file cannot be used together")
				}
				h, err := store.PendingHandoff(masterID)
				if errors.Is(err, os.ErrNotExist) {
					h, err = store.LastHandoff(masterID)
				}
				if err != nil {
					return fmt.Errorf("handoff status for %s: %w", masterID, err)
				}
				return writeJSON(cmd.OutOrStdout(), h.WithoutNotes())
			}
			notes, err := readHandoffNotes(cmd.InOrStdin(), notesFile)
			if err != nil {
				return err
			}
			if err := ensureHandoffDaemon(ctx, store); err != nil {
				return err
			}
			service := session.NewService(store, client, repoRoot)
			service.Router = router
			h, err := service.QueueHandoff(ctx, masterID, notes)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), h)
		},
	}
	cmd.Flags().StringVar(&notesFile, "notes-file", "", "JSON map of session IDs to notes, or '-' for stdin")
	cmd.Flags().BoolVar(&status, "status", false, "show the pending or latest handoff")
	return cmd
}

func ensureHandoffDaemon(ctx context.Context, store *state.Store) error {
	record, err := daemon.Ensure(ctx, daemon.Config{Root: store.Root()})
	if err != nil {
		return err
	}
	if !record.Handoffs {
		return errors.New("the running daemon does not support handoff; update Questmaster")
	}
	if !record.Jobs {
		return errors.New("the handoff daemon must own the background jobs lock")
	}
	return nil
}

func readHandoffNotes(input io.Reader, file string) (map[string]string, error) {
	switch file {
	case "":
		return nil, errors.New("--notes-file is required")
	case "-":
	default:
		r, err := os.Open(file)
		if err != nil {
			return nil, err
		}
		defer r.Close()
		input = r
	}
	data, err := io.ReadAll(io.LimitReader(input, state.MaxHandoffNotesBytes+1))
	if err != nil {
		return nil, err
	}
	if len(data) > state.MaxHandoffNotesBytes {
		return nil, fmt.Errorf("handoff notes file exceeds %d bytes", state.MaxHandoffNotesBytes)
	}
	var notes map[string]string
	if err := json.Unmarshal(data, &notes); err != nil {
		return nil, fmt.Errorf("decode handoff notes: %w", err)
	}
	if len(notes) == 0 {
		return nil, errors.New("handoff requires a JSON object with session IDs and notes")
	}
	return notes, nil
}
