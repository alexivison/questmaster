//go:build linux || darwin

package serve

import (
	"context"
	"errors"
	"fmt"
	"os"
	"time"

	"github.com/alexivison/questmaster/internal/claudeusage"
	"github.com/alexivison/questmaster/internal/session"
	"github.com/alexivison/questmaster/internal/state"
)

// UsageRefreshResult is the reply to usage.refresh: the account whose stored
// reading was replaced. The figures reach clients in the snapshot's
// usage_limits. A read that failed is an error reply that says why.
type UsageRefreshResult struct {
	Account string `json:"account"`
}

// usageFetch is the usage read under way: err is set before done closes.
type usageFetch struct {
	done chan struct{}
	err  error
}

// mutateUsageRefresh reads Claude's plan usage from the account and stores it.
// One read runs at a time: a request that arrives during one gets its outcome.
func (s *Server) mutateUsageRefresh(ctx context.Context) (any, error) {
	s.usageMu.Lock()
	fetch := s.usageFetch
	leads := fetch == nil
	if leads {
		fetch = &usageFetch{done: make(chan struct{})}
		s.usageFetch = fetch
	}
	s.usageMu.Unlock()

	if leads {
		fetch.err = s.refreshUsage(ctx)
		s.usageMu.Lock()
		s.usageFetch = nil
		s.usageMu.Unlock()
		close(fetch.done)
	}
	select {
	case <-fetch.done:
	case <-ctx.Done():
		return nil, ctx.Err()
	}
	if fetch.err != nil {
		return nil, fetch.err
	}
	return UsageRefreshResult{Account: state.UsageAccountClaude}, nil
}

func (s *Server) refreshUsage(ctx context.Context) error {
	root := s.mutationStore().Root()
	read := s.ReadUsage
	if read == nil {
		read = readClaudeUsage
	}
	reading, err := read(ctx, root)
	if err != nil {
		return err
	}
	if err := state.ReplaceUsage(root, state.UsageAccountClaude, reading, time.Now()); err != nil {
		return fmt.Errorf("the reading could not be saved: %w", err)
	}
	return nil
}

// readClaudeUsage runs the claude a new session would launch with, in the state
// root, which belongs to no project.
func readClaudeUsage(ctx context.Context, root string) (state.UsageReading, error) {
	binary, path, ok := session.AgentLaunch("claude")
	if !ok {
		return state.UsageReading{}, errors.New("claude was not found")
	}
	if err := state.EnsurePrivateStateRoot(root); err != nil {
		return state.UsageReading{}, fmt.Errorf("create state root: %w", err)
	}
	return claudeusage.Fetch(ctx, claudeusage.Options{Binary: binary, Path: path, Dir: root, Env: os.Environ()})
}
