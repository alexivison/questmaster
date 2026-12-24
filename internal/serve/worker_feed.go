//go:build linux || darwin

package serve

import "github.com/alexivison/questmaster/internal/workerfeed"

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
	payload, err := decodeRequiredData[workerFeedPayload]("worker_feed", req.Data)
	if err != nil {
		return nil, err
	}
	if _, err := requiredValue("master_id", payload.MasterID); err != nil {
		return nil, err
	}
	root := s.mutationStore().Root()
	if payload.IncludeThinking {
		return workerfeed.ReadSinceWithThinking(root, payload.MasterID, payload.Cursors, payload.ThinkingCursors, payload.VisibleWorkerIDs)
	}
	if payload.VisibleWorkerIDs == nil {
		return workerfeed.ReadSince(root, payload.MasterID, payload.Cursors)
	}
	return workerfeed.ReadSinceWithVisibleWorkers(root, payload.MasterID, payload.Cursors, payload.VisibleWorkerIDs)
}
