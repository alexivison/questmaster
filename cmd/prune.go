package cmd

import (
	"context"
	"fmt"
	"path/filepath"

	"github.com/alexivison/questmaster/internal/sessionprune"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

const defaultPruneDays = 7

type pruneResult = sessionprune.Result

func newPruneCmd(store *state.Store, client *tmux.Client, router *tmuxroute.Router, routerErr error) *cobra.Command {
	var (
		days   int
		dryRun bool
	)

	cmd := &cobra.Command{
		Use:   "prune",
		Short: "Remove stale session manifests and orphaned state and runtime directories (\"prune auto\" sets the daemon's own)",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if routerErr != nil {
				return fmt.Errorf("tmux router: %w", routerErr)
			}
			result, err := pruneManifests(cmd.Context(), store, client, days, dryRun, router)
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), result)
		},
	}
	cmd.AddCommand(newPruneAutoCmd(store))
	cmd.Flags().IntVar(&days, "days", defaultPruneDays, "max age in days before pruning")
	cmd.Flags().BoolVar(&dryRun, "dry-run", false, "show what would be deleted without deleting")
	return cmd
}

func pruneManifests(ctx context.Context, store *state.Store, client *tmux.Client, maxDays int, dryRun bool, routers ...*tmuxroute.Router) (pruneResult, error) {
	if len(routers) == 0 || routers[0] == nil {
		return pruneResult{Days: maxDays, DryRun: dryRun}, fmt.Errorf("tmux router is required for prune")
	}
	legacyRoot := ""
	if filepath.Clean(store.Root()) == filepath.Clean(state.StateRoot()) {
		legacyRoot = "/tmp"
	}
	return pruneManifestsWithLegacyRoot(ctx, store, client, maxDays, dryRun, legacyRoot, routers...)
}

// legacyRoot is supplied by tests so they never scan or remove real /tmp paths.
func pruneManifestsWithLegacyRoot(ctx context.Context, store *state.Store, _ *tmux.Client, maxDays int, dryRun bool, legacyRoot string, routers ...*tmuxroute.Router) (pruneResult, error) {
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	return sessionprune.Run(ctx, store, router, sessionprune.Options{
		Days:        maxDays,
		DryRun:      dryRun,
		LegacyRoot:  legacyRoot,
		LegacyShims: filepath.Clean(store.Root()) == filepath.Clean(state.StateRoot()),
	})
}

// newPruneAutoCmd shows or sets the daemon's automatic prune: prune-settings.json
// in the state root.
func newPruneAutoCmd(store *state.Store) *cobra.Command {
	var (
		days    int
		on, off bool
	)
	cmd := &cobra.Command{
		Use:   "auto",
		Short: "Show or set the daemon's automatic prune (on by default, 30 days)",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			if on && off {
				return fmt.Errorf("--on and --off cannot be used together")
			}
			if !on && !off && !cmd.Flags().Changed("days") {
				settings, err := state.ReadPruneSettings(store.Root())
				if err != nil {
					return fmt.Errorf("%w; the daemon uses the defaults (on, %d days) until it is fixed or removed", err, state.DefaultPruneDays)
				}
				return writeJSON(cmd.OutOrStdout(), settings)
			}
			settings, err := state.UpdatePruneSettings(store.Root(), func(s *state.PruneSettings) {
				if on {
					s.Enabled = true
				}
				if off {
					s.Enabled = false
				}
				if cmd.Flags().Changed("days") {
					s.Days = days
				}
			})
			if err != nil {
				return err
			}
			return writeJSON(cmd.OutOrStdout(), settings)
		},
	}
	cmd.Flags().IntVar(&days, "days", state.DefaultPruneDays, "age in days before the daemon prunes a stopped session (at least 1)")
	cmd.Flags().BoolVar(&on, "on", false, "turn automatic prune on")
	cmd.Flags().BoolVar(&off, "off", false, "turn automatic prune off")
	return cmd
}
