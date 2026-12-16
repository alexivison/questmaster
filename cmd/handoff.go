package cmd

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/daemon"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newHandoffCmd(store *state.Store, client *tmux.Client, repoRoot string, router *tmuxroute.Router) *cobra.Command {
	var notesFile, masterID string
	var status, workersOnly bool
	cmd := &cobra.Command{
		Use:   "handoff [--master <id>] [--workers] --notes-file <file>",
		Short: "Start fresh conversations for a master and its workers, or for some workers",
		Long: `Queue a handoff for a master and its live workers. Notes are a JSON object
mapping each session ID to a non-blank startup prompt. Include the master and
every live worker. A note for a stopped worker is staged for its next Continue.

With --workers, hand off only the workers named in the notes. The notes name
workers of this master and no one else: a note for the master is refused, and
workers left out keep their conversations. Each named worker keeps its session
ID, working directory and PR watches, and starts a fresh conversation from its
note. Only the named workers are held while the handoff is pending: the master
and the other workers keep messaging and working. A master has at most one
pending handoff.

The command returns after queuing. The daemon waits for idle turn boundaries and
replaces the agent processes in their recorded panes. Use --status to inspect
the pending or latest handoff (a worker-only one shows "workers_only": true).
--master defaults to the current session, which must be a master.`,
		Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			ctx := cmd.Context()
			if masterID == "" {
				var err error
				masterID, err = discoverMasterSessionRouted(ctx, store, router)
				if err != nil {
					return err
				}
			}
			if status {
				if notesFile != "" || workersOnly {
					return errors.New("--status cannot be used with --notes-file or --workers")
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
			h, err := service.QueueHandoff(ctx, masterID, notes, workersOnly)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), h)
		},
	}
	cmd.Flags().StringVar(&masterID, "master", "", "master session ID (default: the current session)")
	cmd.Flags().StringVar(&notesFile, "notes-file", "", "JSON map of session IDs to notes, or '-' for stdin")
	cmd.Flags().BoolVar(&workersOnly, "workers", false, "hand off only the workers named in the notes; the master and other workers keep running")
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

// handoffGateEnsure starts the daemon whose handoff job resolves a pending
// record. A variable so tests can inject it.
var handoffGateEnsure = func(ctx context.Context, store *state.Store) error {
	return ensureHandoffDaemon(ctx, store)
}

// ensureDaemonOnHandoffGate wraps the commands a pending handoff gates (and their
// subcommands) so a refusal for a held session also starts the daemon: after a
// reboot or `qm daemon stop` nothing else would resolve the record. The command's
// own refusal is returned unchanged; a daemon that will not start is not allowed
// to hide it.
func ensureDaemonOnHandoffGate(store *state.Store, commands ...*cobra.Command) {
	var wrap func(c *cobra.Command)
	wrap = func(c *cobra.Command) {
		if run := c.RunE; run != nil {
			c.RunE = func(cmd *cobra.Command, args []string) error {
				err := run(cmd, args)
				if errors.Is(err, state.ErrHandoffInProgress) {
					ctx, cancel := context.WithTimeout(cmd.Context(), 10*time.Second)
					defer cancel()
					if ensureErr := handoffGateEnsure(ctx, store); ensureErr != nil {
						fmt.Fprintf(cmd.ErrOrStderr(), "questmaster: could not start the daemon that resolves the handoff: %v\n", ensureErr)
					}
				}
				return err
			}
		}
		for _, sub := range c.Commands() {
			wrap(sub)
		}
	}
	for _, c := range commands {
		wrap(c)
	}
}
