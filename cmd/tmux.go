package cmd

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/sessiontheme"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxconfig"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newTmuxCmd(store *state.Store, router *tmuxroute.Router, routerErr error) *cobra.Command {
	tmuxCmd := &cobra.Command{Use: "tmux", Short: "Questmaster runs on its own tmux server: audit, config, restart, routes"}
	namedClient := func() (*tmux.Client, error) {
		if routerErr != nil {
			return nil, routerErr
		}
		label, err := tmux.EffectiveLabel()
		if err != nil {
			return nil, err
		}
		handle, err := router.Route(state.Manifest{TmuxServer: state.TmuxServer(label)})
		if err != nil {
			return nil, err
		}
		return handle.Client(), nil
	}
	var live bool
	routesCmd := &cobra.Command{Use: "routes [session-id...]", Short: "Report recorded tmux routes", RunE: func(cmd *cobra.Command, ids []string) error {
		if routerErr != nil {
			return routerErr
		}
		routes, err := router.Routes(cmd.Context(), ids, live)
		if err != nil {
			return err
		}
		return json.NewEncoder(cmd.OutOrStdout()).Encode(routes)
	}}
	routesCmd.Flags().BoolVar(&live, "live", false, "include only live sessions")
	tmuxCmd.AddCommand(routesCmd)
	var closedServer string
	closed := &cobra.Command{Use: "session-closed --server <label> -- <session-id>", Hidden: true, Args: cobra.ArbitraryArgs, RunE: func(cmd *cobra.Command, args []string) error {
		if len(args) != 1 {
			fmt.Fprintln(os.Stderr, "questmaster: session-closed: expected one session ID")
			return nil
		}
		if routerErr != nil {
			fmt.Fprintln(os.Stderr, "questmaster: session-closed:", routerErr)
			return nil
		}
		svc := session.NewService(store, nil, "")
		svc.Router = router
		if err := svc.SessionClosed(cmd.Context(), closedServer, args[0]); err != nil {
			fmt.Fprintln(os.Stderr, "questmaster: session-closed:", err)
		}
		return nil
	}}
	closed.Flags().StringVar(&closedServer, "server", "", "recorded tmux server label")
	tmuxCmd.AddCommand(closed)
	var dashboardCwd string
	dashboardShell := &cobra.Command{Use: "dashboard-shell --cwd <dir>", Hidden: true, Args: cobra.NoArgs, RunE: func(cmd *cobra.Command, _ []string) error {
		if routerErr != nil {
			return routerErr
		}
		if strings.TrimSpace(dashboardCwd) == "" {
			return fmt.Errorf("--cwd is required")
		}
		if err := validateStartCwd(dashboardCwd); err != nil {
			return err
		}
		svc := session.NewService(store, nil, "")
		svc.Router = router
		result, err := svc.EnsureDashboardShell(cmd.Context(), dashboardCwd)
		if err != nil {
			return err
		}
		return writeJSON(cmd.OutOrStdout(), result)
	}}
	dashboardShell.Flags().StringVar(&dashboardCwd, "cwd", "", "working directory of a new session")
	tmuxCmd.AddCommand(dashboardShell)
	var backfill bool
	auditCmd := &cobra.Command{Use: "audit", Short: "Audit tmux ownership; optionally backfill stopped manifests", Args: cobra.NoArgs, RunE: func(cmd *cobra.Command, _ []string) error {
		if routerErr != nil {
			return routerErr
		}
		var result *tmuxroute.BackfillResult
		if backfill {
			counts, err := router.Backfill(cmd.Context())
			if err != nil {
				failure := struct {
					Backfill tmuxroute.BackfillResult `json:"backfill"`
					Error    string                   `json:"error"`
				}{counts, err.Error()}
				if encodeErr := json.NewEncoder(cmd.OutOrStdout()).Encode(failure); encodeErr != nil {
					return encodeErr
				}
				return err
			}
			result = &counts
		}
		audit, err := router.Audit(cmd.Context())
		if err != nil {
			return err
		}
		audit.Backfill = result
		return json.NewEncoder(cmd.OutOrStdout()).Encode(audit)
	}}
	auditCmd.Flags().BoolVar(&backfill, "backfill", false, "set stopped manifests with absent or default ownership to questmaster")
	tmuxCmd.AddCommand(auditCmd)
	configCmd := &cobra.Command{Use: "config", Short: "Inspect Questmaster tmux config files"}
	configCmd.AddCommand(&cobra.Command{Use: "status", Short: "Report dedicated server and config status", Args: cobra.NoArgs, RunE: func(cmd *cobra.Command, _ []string) error {
		client, err := namedClient()
		if err != nil {
			return err
		}
		status, err := tmuxconfig.Status(cmd.Context(), client, store.Root())
		if err != nil {
			return err
		}
		return json.NewEncoder(cmd.OutOrStdout()).Encode(status)
	}})
	configCmd.AddCommand(&cobra.Command{Use: "reload", Short: "Source both config files in the running server", Args: cobra.NoArgs, RunE: func(cmd *cobra.Command, _ []string) error {
		client, err := namedClient()
		if err != nil {
			return err
		}
		result, err := tmuxconfig.Reload(cmd.Context(), client, store.Root())
		if err != nil {
			return err
		}
		if result.Running && len(result.Errors) == 0 {
			if err := sessiontheme.Sync(cmd.Context(), store, router, ""); err != nil {
				return err
			}
		}
		return json.NewEncoder(cmd.OutOrStdout()).Encode(result)
	}})
	configCmd.AddCommand(&cobra.Command{
		Use: "path", Short: "Print config file paths", Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			label, err := tmux.EffectiveLabel()
			if err != nil {
				return err
			}
			return json.NewEncoder(cmd.OutOrStdout()).Encode(struct {
				tmuxconfig.FilePaths
				EffectiveLabel string `json:"effective_label"`
			}{tmuxconfig.PathsForLabel(store.Root(), label), label})
		},
	})
	configCmd.AddCommand(&cobra.Command{
		Use: "template", Short: "Print the built-in rendered template", Args: cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			_, err := fmt.Fprint(cmd.OutOrStdout(), tmuxconfig.Template(store.Root()))
			return err
		},
	})
	var file string
	checkCmd := &cobra.Command{
		Use: "check", Short: "Validate a config on a private tmux socket", Args: cobra.NoArgs,
		Long: "Parse and execute a config on a throwaway private tmux server. Load-time run-shell and if-shell commands really run.",
		RunE: func(cmd *cobra.Command, _ []string) error {
			label, err := tmux.EffectiveLabel()
			if err != nil {
				return err
			}
			var errors []string
			if file == "" {
				if err := tmuxconfig.EnsureGenerated(store.Root()); err != nil {
					return err
				}
				paths := tmuxconfig.PathsForLabel(store.Root(), label)
				errors, err = tmuxconfig.Check(cmd.Context(), paths.Config, paths.Enforced)
			} else {
				errors, err = tmuxconfig.Check(cmd.Context(), file)
			}
			if err != nil {
				return err
			}
			return json.NewEncoder(cmd.OutOrStdout()).Encode(tmuxconfig.CheckResult{OK: len(errors) == 0, Errors: errors, EffectiveLabel: label})
		},
	}
	checkCmd.Flags().StringVar(&file, "file", "", "config file to validate")
	configCmd.AddCommand(checkCmd)
	tmuxCmd.AddCommand(configCmd)
	tmuxCmd.AddCommand(&cobra.Command{Use: "restart", Short: "Restart the dedicated server only while empty", Args: cobra.NoArgs, RunE: func(cmd *cobra.Command, _ []string) error {
		client, err := namedClient()
		if err != nil {
			return err
		}
		result, err := tmuxconfig.RestartIfEmpty(cmd.Context(), client, store.Root())
		if err != nil {
			return err
		}
		return json.NewEncoder(cmd.OutOrStdout()).Encode(result)
	}})
	return tmuxCmd
}
