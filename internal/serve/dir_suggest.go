//go:build linux || darwin

package serve

import (
	"bytes"
	"encoding/json"
	"fmt"
	"strings"

	"github.com/alexivison/questmaster/internal/dirsuggest"
	"github.com/alexivison/questmaster/internal/state"
)

const maxServeDirSuggestions = 8

type dirSuggestPayload struct {
	Query string `json:"query"`
	Limit int    `json:"limit"`
}

func (s *Server) dirSuggest(req Request) (any, error) {
	payload, err := decodeDirSuggestPayload(req.Data)
	if err != nil {
		return nil, err
	}
	limit := payload.Limit
	if limit <= 0 || limit > maxServeDirSuggestions {
		limit = maxServeDirSuggestions
	}

	querier := s.DirQuerier
	if querier == nil {
		querier = dirsuggest.NewZoxideDirQuerier()
	}
	store := state.OpenStore(state.StateRoot())
	if s.Snapshotter != nil {
		store = state.OpenStore(s.Snapshotter.StateRoot())
	}
	return dirsuggest.Query(store, querier, payload.Query, limit)
}

func decodeDirSuggestPayload(raw json.RawMessage) (dirSuggestPayload, error) {
	raw = bytes.TrimSpace(raw)
	if len(raw) > 0 && raw[0] == '"' {
		var query string
		if err := json.Unmarshal(raw, &query); err != nil {
			return dirSuggestPayload{}, fmt.Errorf("decode dir_suggest query: %w", err)
		}
		return dirSuggestPayload{Query: strings.TrimSpace(query)}, nil
	}
	payload, err := decodeData[dirSuggestPayload]("dir_suggest", raw)
	if err != nil {
		return payload, err
	}
	payload.Query = strings.TrimSpace(payload.Query)
	return payload, nil
}
