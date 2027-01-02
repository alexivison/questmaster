//go:build linux || darwin

package acp

// Profile is what one ACP agent adds to the generic launcher. Everything else,
// the protocol, turns, questions, permissions and models, is the same for all.
type Profile struct {
	// Args are the arguments that make the agent's binary serve ACP, keeping its
	// configuration and conversations under home, a directory private to the
	// session.
	Args func(home string) []string
	// Prepare writes what home needs before a launch, the guard's hook included.
	Prepare func(Launch) error
	// SessionMeta is the _meta of session/new and session/resume that appends
	// systemPrompt to the agent's own.
	SessionMeta func(systemPrompt string) map[string]any
	// Tool names one of the agent's tool calls in the words the activity hooks
	// read (see ToolCall).
	Tool func(name string, args map[string]any) ToolCall
}

// Launch is the session Prepare writes for.
type Launch struct {
	Home      string
	SessionID string
	StateRoot string
	// Questmaster is the binary the agent's hooks call.
	Questmaster string
}

// ToolCall is a tool call in Pi's vocabulary: Name is a Pi tool name ("bash",
// "read", "edit", "write") or the agent's own for a tool Pi has none for, and
// Args holds the few arguments the Worker Log shows ("command", "path",
// "description").
type ToolCall struct {
	Name string
	Args map[string]any
	// Subagent is set for a call that starts a sub-agent.
	Subagent *Subagent
}

// Subagent describes a sub-agent a tool call starts.
type Subagent struct {
	Type, Task string
}
