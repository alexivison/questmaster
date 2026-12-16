package cmd

import (
	"fmt"
	"strings"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/agentavailability"
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/spf13/cobra"
)

type modelsOptions struct {
	role    string
	query   string
	limit   int
	refresh bool
	text    bool
}

// modelsCatalogFetch overrides the catalog fetcher `questmaster agent models` uses.
// Nil (the default) leaves modelsuggest to use its own HTTPFetcher. Tests set
// this so --refresh's cache-bypass behavior can be proven at the CLI layer
// without ever reaching the network.
var modelsCatalogFetch modelsuggest.Fetcher

// newAgentModelsCmd lists the models an agent can be launched with, resolved at
// runtime from the harness itself, the models.dev catalog, and models this
// agent has run here before. It is what a master reads before passing
// `worker spawn --model <id>`, and what the native app's picker shows.
func newAgentModelsCmd(store *state.Store) *cobra.Command {
	var opts modelsOptions

	cmd := &cobra.Command{
		Use:   "models <agent>",
		Short: "List the models an agent can be launched with",
		Long: `List the models an agent can be launched with.

The list is resolved at runtime — from the harness itself where it can
enumerate its models, from the models.dev catalog (cached under the state
root), and from models this agent has already run here — so a newly released
model appears without a questmaster update. It is advisory: session new --model
and worker spawn --model accept any id the harness understands, listed or not.`,
		Args: cobra.MaximumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			agentName := ""
			if len(args) == 1 {
				agentName = strings.TrimSpace(args[0])
			}
			if agentName == "" {
				names, err := agentavailability.EnabledNames(store.Root())
				if err != nil {
					return err
				}
				if len(names) == 0 {
					return fmt.Errorf("no agents are enabled. Enable at least one in Settings before requesting model suggestions.")
				}
				return fmt.Errorf("agent is required (one of: %s)", strings.Join(names, ", "))
			}
			if err := agentavailability.RequireBuiltinEnabled(store.Root(), agentName); err != nil {
				return err
			}
			role, err := parseModelsRoleFlag(opts.role)
			if err != nil {
				return err
			}

			suggestions := modelsuggest.Resolve(cmd.Context(), modelsuggest.ResolveOptions{
				Agent:   agentName,
				Role:    role,
				Query:   opts.query,
				Limit:   opts.limit,
				Refresh: opts.refresh,
				Root:    store.Root(),
				Store:   store,
				Fetch:   modelsCatalogFetch,
			})
			if opts.text {
				writeModelsText(cmd, suggestions)
				return nil
			}
			return writeJSON(cmd.OutOrStdout(), suggestions)
		},
	}

	cmd.Flags().StringVar(&opts.role, "role", "master", "role the model would launch in (master or worker)")
	cmd.Flags().StringVar(&opts.query, "query", "", "filter models by substring")
	cmd.Flags().IntVar(&opts.limit, "limit", 0, "maximum models to list (0 uses the default)")
	cmd.Flags().BoolVar(&opts.refresh, "refresh", false, "refetch the model catalog instead of using the cache")
	cmd.Flags().BoolVar(&opts.text, "text", false, "print human-readable text instead of JSON")
	return cmd
}

// parseModelsRoleFlag validates --role before it reaches model resolution.
func parseModelsRoleFlag(value string) (agent.SessionRole, error) {
	switch strings.ToLower(strings.TrimSpace(value)) {
	case "master":
		return agent.RoleMaster, nil
	case "worker":
		return agent.RoleWorker, nil
	case "":
		return agent.RoleMaster, nil
	default:
		return agent.RoleMaster, fmt.Errorf("invalid --role %q (want master or worker)", value)
	}
}

func writeModelsText(cmd *cobra.Command, suggestions modelsuggest.Suggestions) {
	out := cmd.OutOrStdout()
	fmt.Fprintf(out, "%s (%s) · default: %s · reasoning: %s · source: %s\n",
		suggestions.Agent, suggestions.Role, defaultLabel(suggestions.Default),
		defaultLabel(suggestions.DefaultReasoningEffort), suggestions.Source)
	if len(suggestions.Models) == 0 {
		fmt.Fprintln(out, "  no models resolved — pass any id the harness understands")
		return
	}
	for _, model := range suggestions.Models {
		if model.Note == "" {
			fmt.Fprintf(out, "  %s\n", model.ID)
			continue
		}
		fmt.Fprintf(out, "  %-32s %s\n", model.ID, model.Note)
	}
}

func defaultLabel(value string) string {
	if strings.TrimSpace(value) == "" {
		return "harness default"
	}
	return value
}
