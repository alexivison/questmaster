//go:build linux || darwin

package serve

import (
	"time"

	"github.com/alexivison/questmaster/internal/pendingprompt"
	"github.com/alexivison/questmaster/internal/state"
)

// TrackerSnapshot is the native tracker's read model.
type TrackerSnapshot struct {
	ObservedAt      time.Time                `json:"observed_at"`
	Sessions        []SessionSnapshot        `json:"sessions"`
	Projects        []ProjectSnapshot        `json:"projects,omitempty"`
	UnlistedFolders []UnlistedFolderSnapshot `json:"unlisted_folders,omitempty"`
	Artifacts       []ArtifactSnapshot       `json:"artifacts,omitempty"`
	Quests          []QuestSnapshot          `json:"quests,omitempty"`
	// Instructions marks the audiences that have a general instructions file.
	// For the master and worker audiences that means customized: the saved file
	// replaces the built-in default. Omitted while no file exists.
	Instructions *InstructionsSnapshot `json:"instructions,omitempty"`
	// InstructionsRevs holds the rev of each general instructions file, so a client
	// notices an edit of the text, which Instructions does not show. Omitted while
	// no file exists.
	InstructionsRevs *InstructionsRevsSnapshot `json:"instructions_revs,omitempty"`
	// HealthLimitTokens is the session health hand-off limit L: the size of one
	// full context, before a harness's window caps it. HealthBudgetContexts is K,
	// how many full contexts a conversation may spend before its score reaches 0.
	HealthLimitTokens    int64 `json:"health_limit_tokens"`
	HealthBudgetContexts int   `json:"health_budget_contexts"`
	// UsageLimits is each account's plan usage as its sessions last reported it.
	// Omitted while none has been.
	UsageLimits []UsageLimitsSnapshot `json:"usage_limits,omitempty"`
}

// UsageLimitsSnapshot is one account's quota windows: the percent used, when it
// resets and when that was seen. A window nothing reported is omitted. A reset
// time that has passed means the percent is no longer true.
type UsageLimitsSnapshot struct {
	Account string `json:"account"`
	state.UsageAccount
}

// ArtifactSnapshot is a tracker-visible runtime artifact reference.
type ArtifactSnapshot struct {
	ID                 string   `json:"id"`
	Kind               string   `json:"kind"`
	Path               string   `json:"path"`
	Label              string   `json:"label"`
	SessionID          string   `json:"session_id"`
	SessionIDs         []string `json:"session_ids"`
	CreatedBySessionID string   `json:"created_by_session_id"`
	ProjectID          string   `json:"project_id"`
	AddedAt            string   `json:"added_at"`
	Missing            bool     `json:"missing,omitempty"`
}

// ProjectSnapshot is one project in the user's order. Name is the effective
// display name; DefaultName is the folder name it falls back to. Path is the
// project folder: a repo's main root or an added folder.
type ProjectSnapshot struct {
	ID          string `json:"id"`
	Name        string `json:"name,omitempty"`
	DefaultName string `json:"default_name,omitempty"`
	Path        string `json:"path,omitempty"`
	Color       string `json:"color,omitempty"`
	// Instructions marks the audiences that have a project instructions file for
	// this project. Omitted when it has none.
	Instructions *InstructionsSnapshot `json:"instructions,omitempty"`
	// InstructionsRevs holds the rev of each of this project's instructions files.
	// Omitted when it has none.
	InstructionsRevs *InstructionsRevsSnapshot `json:"instructions_revs,omitempty"`
}

// InstructionsSnapshot says, per audience, whether a file of instructions exists
// in one scope. At the top level the scope is general; on a project row it is that
// project. An audience is omitted while it has no file. The text itself is read with
// the instructions command, never over the socket.
type InstructionsSnapshot struct {
	Shared bool `json:"shared,omitempty"`
	Master bool `json:"master,omitempty"`
	Worker bool `json:"worker,omitempty"`
}

// InstructionsRevsSnapshot holds the content rev (a short hash, as instructions.read
// reports it) of each audience's file in one scope, omitting an audience without a
// file. A changed rev tells a client that the text changed, not only that a file exists.
type InstructionsRevsSnapshot struct {
	Shared string `json:"shared,omitempty"`
	Master string `json:"master,omitempty"`
	Worker string `json:"worker,omitempty"`
}

// UnlistedFolderSnapshot is a folder that holds sessions but belongs to no
// project. Path is the session cwd as stored, not the folder's repo or parent.
// SessionCount counts the sessions whose cwd is exactly that path.
type UnlistedFolderSnapshot struct {
	Path         string `json:"path"`
	SessionCount int    `json:"session_count"`
}

type QuestSnapshot struct {
	Attachments []state.QuestAttachment `json:"attachments,omitempty"`
	ID          string                  `json:"id"`
	Content     string                  `json:"content"`
	Types       []string                `json:"types,omitempty"`
	Size        string                  `json:"size,omitempty"`
	// PullRequests are `pr watch` keys (host/owner/repo#n), set by hand.
	PullRequests []string `json:"pull_requests,omitempty"`
	ProjectID    string   `json:"project_id,omitempty"`
	ProjectPath  string   `json:"project_path,omitempty"`
	ProjectName  string   `json:"project_name,omitempty"`
	CreatedAt    string   `json:"created_at,omitempty"`
	UpdatedAt    string   `json:"updated_at,omitempty"`
	SessionID    string   `json:"session_id,omitempty"`
}

// ExchangeRow is the last master-worker instructions or report for a tracker row.
type ExchangeRow struct {
	Kind string    `json:"kind"`
	At   time.Time `json:"at"`
}

// LastMessageRow is a preview of an agent's latest assistant text, as it wrote it (line breaks kept,
// cut to state.LastMessagePreviewRunes); the last_message topic serves the full text.
type LastMessageRow struct {
	Text string    `json:"text"`
	At   time.Time `json:"at"`
	// Final is true when the text is the agent's turn-end reply and false while it is a mid-turn message. Always sent: a client
	// that finds it missing is talking to a daemon that does not mark them, and takes the text as final.
	Final bool `json:"final"`
}

// PullRequestCounts totals the known git states of a master's watched PRs, including its workers' watches.
// An open or draft PR with merge conflicts counts under Conflicts instead of Open or Draft, so each PR counts once.
type PullRequestCounts struct {
	Conflicts int `json:"conflicts,omitempty"`
	Open      int `json:"open,omitempty"`
	Draft     int `json:"draft,omitempty"`
	Merged    int `json:"merged,omitempty"`
	Closed    int `json:"closed,omitempty"`
}

// SessionSnapshot is one tracker row with live activity already applied.
type SessionSnapshot struct {
	ID              string            `json:"id"`
	Title           string            `json:"title,omitempty"`
	Status          string            `json:"status"`
	State           string            `json:"state,omitempty"`
	ElapsedMS       int64             `json:"elapsed_ms"`
	ElapsedSince    *time.Time        `json:"elapsed_since,omitempty"`
	LastChatAt      *time.Time        `json:"last_chat_at,omitempty"`
	LastExchange    *ExchangeRow      `json:"last_exchange,omitempty"`
	ActiveSubagents int               `json:"active_subagents,omitempty"`
	Narration       string            `json:"narration,omitempty"`
	LastMessage     *LastMessageRow   `json:"last_message,omitempty"`
	SpokenAt        *time.Time        `json:"spoken_at,omitempty"` // the last say or reply; last_message may be newer thinking
	ConversationAt  *time.Time        `json:"conversation_at,omitempty"`
	Compacting      *state.Compacting `json:"compacting,omitempty"`
	PiProgress      string            `json:"pi_progress,omitempty"`
	// PendingPrompt is the newest prompt an active master is blocked on that the
	// app can show; prompt.answer answers it.
	PendingPrompt     *pendingprompt.Prompt `json:"pending_prompt,omitempty"`
	Cast              *CastSnapshot         `json:"cast,omitempty"`
	LatestActivity    string                `json:"latest_activity,omitempty"`
	LastKind          string                `json:"last_kind,omitempty"`
	WorktreePath      string                `json:"worktree_path,omitempty"`
	Agent             string                `json:"agent,omitempty"`
	SessionType       string                `json:"session_type,omitempty"`
	ParentID          string                `json:"parent_id,omitempty"`
	WorkerCount       int                   `json:"worker_count"`
	PullRequestsRev   string                `json:"pull_requests_rev,omitempty"`
	PullRequestCounts *PullRequestCounts    `json:"pull_request_counts,omitempty"`
	Artifacts         []ArtifactSnapshot    `json:"artifacts,omitempty"`
	Repo              RepoSnapshot          `json:"repo,omitempty"`
	DisplayColor      string                `json:"display_color,omitempty"`
	Class             string                `json:"class,omitempty"`
	state.AgentRuntime

	Health state.SessionHealth `json:"health,omitzero"`
}

type CastSnapshot struct {
	Tool      string    `json:"tool"`
	StartedAt time.Time `json:"started_at"`
	TypicalMS int64     `json:"typical_ms"`
}

// RepoSnapshot carries tracker repo grouping metadata.
type RepoSnapshot struct {
	Identity string `json:"identity,omitempty"`
	Name     string `json:"name,omitempty"`
	Color    string `json:"color,omitempty"`
}
