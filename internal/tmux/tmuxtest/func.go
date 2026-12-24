package tmuxtest

import "context"

// RunnerFunc is a tmux.Runner made of a function: a unit test's fake server.
type RunnerFunc func(ctx context.Context, args ...string) (string, error)

// Run calls f.
func (f RunnerFunc) Run(ctx context.Context, args ...string) (string, error) {
	return f(ctx, args...)
}
