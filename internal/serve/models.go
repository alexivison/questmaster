//go:build linux || darwin

package serve

import (
	"context"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/agentavailability"
	"github.com/alexivison/questmaster/internal/modelsuggest"
	"github.com/alexivison/questmaster/internal/state"
)

const (
	maxServeModelSuggestions = 60
	modelsOperationTimeout   = 25 * time.Second
)

type modelsPayload struct {
	Agent     string `json:"agent"`
	Role      string `json:"role"`
	Query     string `json:"query"`
	Limit     int    `json:"limit"`
	AllNative bool   `json:"all_native"`
	Refresh   bool   `json:"refresh"`
}

// models answers the request/response models topic: the selectable models for
// one agent and role, resolved at runtime so a newly released model needs no
// app or backend change. It is deliberately advisory — the start mutation
// accepts any model string, whether or not it appears here.
func (s *Server) models(ctx context.Context, req Request) (any, error) {
	payload, err := decodeData[modelsPayload]("models", req.Data)
	if err != nil {
		return nil, err
	}
	agentName, err := requiredValue("agent", payload.Agent)
	if err != nil {
		return nil, err
	}
	agentName = strings.ToLower(strings.TrimSpace(agentName))
	root := s.mutationStore().Root()
	if err := agentavailability.RequireBuiltinEnabled(root, agentName); err != nil {
		return nil, err
	}
	limit := payload.Limit
	if limit <= 0 || limit > maxServeModelSuggestions {
		limit = maxServeModelSuggestions
	}
	role, err := modelsuggest.ParseRole(payload.Role)
	if err != nil {
		return nil, err
	}

	ctx, cancel := context.WithTimeout(ctx, modelsOperationTimeout)
	defer cancel()

	return modelsuggest.Resolve(ctx, modelsuggest.ResolveOptions{
		Agent:     agentName,
		Role:      role,
		Query:     strings.TrimSpace(payload.Query),
		Limit:     limit,
		AllNative: payload.AllNative,
		Refresh:   payload.Refresh,
		// The daemon outlives the request, so it may answer from a stale catalog
		// and refresh it in the background.
		Background: true,
		Root:       root,
		Store:      state.OpenStore(root),
	}), nil
}
