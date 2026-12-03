//go:build linux || darwin

package serve

import (
	"bytes"
	"encoding/json"
	"fmt"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/workerfeed"
)

type workerFeedPayload struct {
	MasterID         string                       `json:"master_id"`
	Cursors          map[string]workerfeed.Cursor `json:"cursors"`
	VisibleWorkerIDs []string                     `json:"visible_worker_ids"`
	// IncludeThinking asks for the workers' thinking entries too, with their own
	// ThinkingCursors, which the reply carries as thinking_cursors. A caller that
	// leaves it out gets the feed it always got, and its cursors are unchanged.
	IncludeThinking bool                         `json:"include_thinking"`
	ThinkingCursors map[string]workerfeed.Cursor `json:"thinking_cursors"`
}

func (s *Server) workerFeed(req Request) (any, error) {
	payload, err := decodeWorkerFeedPayload(req.Data)
	if err != nil {
		return nil, err
	}
	if _, err := requiredValue("master_id", payload.MasterID); err != nil {
		return nil, err
	}
	root := state.StateRoot()
	if s.Snapshotter != nil {
		root = s.Snapshotter.StateRoot()
	}
	if payload.IncludeThinking {
		return workerfeed.ReadSinceWithThinking(root, payload.MasterID, payload.Cursors, payload.ThinkingCursors, payload.VisibleWorkerIDs)
	}
	if payload.VisibleWorkerIDs == nil {
		return workerfeed.ReadSince(root, payload.MasterID, payload.Cursors)
	}
	return workerfeed.ReadSinceWithVisibleWorkers(root, payload.MasterID, payload.Cursors, payload.VisibleWorkerIDs)
}

func decodeWorkerFeedPayload(raw json.RawMessage) (workerFeedPayload, error) {
	if len(bytes.TrimSpace(raw)) == 0 {
		return workerFeedPayload{}, fmt.Errorf("worker_feed data is required")
	}
	var payload workerFeedPayload
	if err := json.Unmarshal(raw, &payload); err != nil {
		return workerFeedPayload{}, fmt.Errorf("decode worker_feed data: %w", err)
	}
	return payload, nil
}
