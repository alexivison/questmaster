//go:build linux || darwin

// Package serve exposes questmaster runtime snapshots and socket mutations over
// a local transport. It is a presentation layer over existing runtime and
// tracker readers; it never owns orchestration state.
package serve

import (
	"context"
	"fmt"
	"maps"
	"path/filepath"
	"reflect"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
)

// Snapshotter builds the read-only data surfaces served to clients.
type Snapshotter struct {
	store        *state.Store
	tmuxClient   *tmux.Client
	router       *tmuxroute.Router
	fetcher      tracker.SessionFetcher
	projects     *state.ProjectResolver
	now          func() time.Time
	mu           sync.Mutex
	trackerCache *TrackerSnapshot
}

// NewSnapshotter creates a snapshot reader from existing qm services.
func NewSnapshotter(store *state.Store, tmuxClient *tmux.Client, now func() time.Time, routers ...*tmuxroute.Router) *Snapshotter {
	if store == nil {
		store = state.OpenStore(state.StateRoot())
	}
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	if now == nil {
		now = time.Now
	}
	projects := state.NewProjectResolver()
	return &Snapshotter{
		store:      store,
		tmuxClient: tmuxClient,
		router:     router,
		fetcher:    tracker.NewLiveSessionFetcher(tmuxClient, store, projects, router),
		projects:   projects,
		now:        now,
	}
}

// StateRoot returns the durable session-state root read by serve.
func (s *Snapshotter) StateRoot() string {
	if s == nil || s.store == nil {
		return state.StateRoot()
	}
	return s.store.Root()
}

// TrackerSnapshot is the native tracker's read model.
type TrackerSnapshot struct {
	ObservedAt      time.Time                `json:"observed_at"`
	Current         *CurrentSession          `json:"current,omitempty"`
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

// CurrentSession identifies the session the current process is attached to,
// when QUESTMASTER_SESSION gives serve that context.
type CurrentSession struct {
	ID          string `json:"id"`
	Title       string `json:"title,omitempty"`
	SessionType string `json:"session_type,omitempty"`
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

// instructionsPresence reads which audiences have a file in the scope (projectID ""
// is general), or nil when none does.
func instructionsPresence(store *state.InstructionsStore, projectID string) *InstructionsSnapshot {
	presence := InstructionsSnapshot{
		Shared: store.Exists(state.InstructionAudienceShared, projectID),
		Master: store.Exists(state.InstructionAudienceMaster, projectID),
		Worker: store.Exists(state.InstructionAudienceWorker, projectID),
	}
	if presence == (InstructionsSnapshot{}) {
		return nil
	}
	return &presence
}

// InstructionsRevsSnapshot holds the content rev (a short hash, as instructions.read
// reports it) of each audience's file in one scope, omitting an audience without a
// file. A changed rev tells a client that the text changed, not only that a file exists.
type InstructionsRevsSnapshot struct {
	Shared string `json:"shared,omitempty"`
	Master string `json:"master,omitempty"`
	Worker string `json:"worker,omitempty"`
}

// instructionsRevs reads the rev of each audience's file in the scope (projectID ""
// is general), or nil when none has a file. Revs of unchanged files come from a
// cache keyed on size, modification time and inode, so a rebuild reads only files
// that changed.
func instructionsRevs(store *state.InstructionsStore, projectID string) *InstructionsRevsSnapshot {
	revs := InstructionsRevsSnapshot{
		Shared: store.Rev(state.InstructionAudienceShared, projectID),
		Master: store.Rev(state.InstructionAudienceMaster, projectID),
		Worker: store.Rev(state.InstructionAudienceWorker, projectID),
	}
	if revs == (InstructionsRevsSnapshot{}) {
		return nil
	}
	return &revs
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
	ID                string             `json:"id"`
	Title             string             `json:"title,omitempty"`
	Status            string             `json:"status"`
	State             string             `json:"state,omitempty"`
	ElapsedMS         int64              `json:"elapsed_ms"`
	ElapsedSince      *time.Time         `json:"elapsed_since,omitempty"`
	LastChatAt        *time.Time         `json:"last_chat_at,omitempty"`
	LastExchange      *ExchangeRow       `json:"last_exchange,omitempty"`
	ActiveSubagents   int                `json:"active_subagents,omitempty"`
	Narration         string             `json:"narration,omitempty"`
	LastMessage       *LastMessageRow    `json:"last_message,omitempty"`
	ConversationAt    *time.Time         `json:"conversation_at,omitempty"`
	Compacting        *state.Compacting  `json:"compacting,omitempty"`
	PiProgress        string             `json:"pi_progress,omitempty"`
	Cast              *CastSnapshot      `json:"cast,omitempty"`
	LatestActivity    string             `json:"latest_activity,omitempty"`
	LastKind          string             `json:"last_kind,omitempty"`
	WorktreePath      string             `json:"worktree_path,omitempty"`
	Agent             string             `json:"agent,omitempty"`
	SessionType       string             `json:"session_type,omitempty"`
	ParentID          string             `json:"parent_id,omitempty"`
	WorkerCount       int                `json:"worker_count"`
	PullRequestsRev   string             `json:"pull_requests_rev,omitempty"`
	PullRequestCounts *PullRequestCounts `json:"pull_request_counts,omitempty"`
	Artifacts         []ArtifactSnapshot `json:"artifacts,omitempty"`
	Repo              RepoSnapshot       `json:"repo,omitempty"`
	DisplayColor      string             `json:"display_color,omitempty"`
	Class             string             `json:"class,omitempty"`
	// Mode is how the agent runs: "headless" (no terminal UI, under a launcher)
	// or "tui". Omitted for a plain terminal session. A worker that jumped to its
	// TUI goes back to headless by hand or once the daemon finds it idle.
	Mode string `json:"mode,omitempty"`
	// Model and ReasoningEffort are what a headless harness reported when it
	// started. A switch to the TUI keeps them (it resumes with the same flags);
	// a relaunch drops them. They are omitted for a session that never ran headless.
	Model           string `json:"model,omitempty"`
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	// ModelName is the harness's own display name for Model, as it gave it;
	// omitted when it gave none (only Pi does).
	ModelName string `json:"model_name,omitempty"`
	// RequestedModel and RequestedReasoningEffort are what the agent was
	// launched with on request (the manifest's, whatever its mode), so a
	// client can show them when the harness reported nothing. Each is omitted
	// when the launch took the default.
	RequestedModel           string `json:"requested_model,omitempty"`
	RequestedReasoningEffort string `json:"requested_reasoning_effort,omitempty"`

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

type toolTypicalDurationCache struct {
	loaded bool
	values map[state.ToolDurationKey]int64
}

func (s *Snapshotter) toolTypicalsForRunningTool(cache *toolTypicalDurationCache, running *state.RunningTool) map[state.ToolDurationKey]int64 {
	if running == nil || cache.loaded {
		return cache.values
	}
	cache.values, _ = state.LoadToolTypicalDurationsAt(s.StateRoot())
	cache.loaded = true
	return cache.values
}

func (s *Snapshotter) Invalidate(change Change) {
	if contains(change.Topics, topicTracker) {
		if change.Clock && len(change.SessionIDs) == 0 {
			return
		}
		// A state.json/artifacts.json rewrite cannot change tmux liveness, so
		// those keep the router's 1s list-sessions cache (worst case: a status
		// flip lags by the TTL). Lifecycle and broad changes still clear it.
		if s.router != nil && (change.BroadTracker || change.Lifecycle || len(change.SessionIDs) == 0) {
			s.router.Invalidate()
		}
		if change.BroadTracker || len(change.SessionIDs) == 0 {
			s.clearTrackerCache()
		}
	}
}

func (s *Snapshotter) clearTrackerCache() {
	s.mu.Lock()
	s.trackerCache = nil
	s.mu.Unlock()
}

func (s *Snapshotter) TrackerForChange(change Change) (TrackerSnapshot, error) {
	// A broad (session-agnostic) tracker change such as a repo-color edit only
	// surfaces through the full rebuild path; the per-session delta below never
	// touches row.Repo / row.DisplayColor. Honor it even when it coalesced with
	// per-session changes that left SessionIDs populated.
	if change.BroadTracker {
		return s.refreshTracker()
	}
	if change.Clock && len(change.SessionIDs) == 0 {
		return s.clockTracker()
	}
	if len(change.SessionIDs) == 0 {
		return s.refreshTracker()
	}
	s.mu.Lock()
	cached := s.trackerCache
	s.mu.Unlock()
	if cached == nil {
		return s.fullTracker()
	}
	liveSessions, err := s.liveSessionSet()
	if err != nil {
		return s.refreshTracker()
	}

	next := cloneTrackerSnapshot(*cached)
	observedAt := s.now().UTC()
	if observedAt.IsZero() {
		observedAt = time.Now().UTC()
	}
	artifacts := s.globalArtifacts()
	quests := s.globalQuests()
	var typicalCache toolTypicalDurationCache
	next.Artifacts = artifactSnapshots(artifacts)
	next.Quests = questSnapshots(quests)
	changed := !artifactsEqual(cached.Artifacts, next.Artifacts) || !questsEqual(cached.Quests, next.Quests)
	for _, sessionID := range change.SessionIDs {
		idx := trackerSessionIndex(next.Sessions, sessionID)
		if idx < 0 {
			return s.refreshTracker()
		}
		before := next.Sessions[idx]
		manifest, manifestErr := s.store.Read(sessionID)
		if manifestErr != nil {
			return s.refreshTracker()
		}
		next.Sessions[idx].Status = "stopped"
		if !manifest.NeedsTmuxBackfill() {
			handle, routeErr := s.router.Route(manifest)
			if routeErr != nil {
				return s.refreshTracker()
			}
			if _, live := liveSessions[handle.Label()+"\x00"+sessionID]; live {
				next.Sessions[idx].Status = "active"
			}
		}
		if next.Sessions[idx].Status == "active" {
			_, _ = state.MarkSessionObservedAt(s.StateRoot(), sessionID, observedAt)
		}
		ss, err := state.LoadSessionStateAt(s.StateRoot(), sessionID)
		if err != nil || ss == nil {
			return s.refreshTracker()
		}
		s.applySessionState(&next.Sessions[idx], ss, observedAt, &typicalCache)
		next.Sessions[idx].Artifacts = artifactSnapshots(state.FilterArtifacts(artifacts, state.ArtifactScopeSession, sessionID, ""))
		if !sameClockTrackerRow(before, next.Sessions[idx]) {
			changed = true
		}
	}
	// No material row change: return the cached snapshot (old ObservedAt and
	// all) so the server-side bytes.Equal dedupe suppresses the push, exactly
	// as clockTracker does for idle ticks.
	if !changed {
		return cloneTrackerSnapshot(*cached), nil
	}
	next.ObservedAt = observedAt

	s.mu.Lock()
	s.trackerCache = &next
	s.mu.Unlock()
	return next, nil
}

func (s *Snapshotter) clockTracker() (TrackerSnapshot, error) {
	s.mu.Lock()
	cached := s.trackerCache
	s.mu.Unlock()
	if cached == nil {
		return s.fullTracker()
	}

	next := cloneTrackerSnapshot(*cached)
	observedAt := s.now().UTC()
	if observedAt.IsZero() {
		observedAt = time.Now().UTC()
	}
	changed := false
	var typicalCache toolTypicalDurationCache
	for i := range next.Sessions {
		if next.Sessions[i].Status != "active" {
			continue
		}
		rowChanged, err := s.reconcileClockTrackerRow(&next.Sessions[i], observedAt, &typicalCache)
		if err != nil {
			return s.refreshTracker()
		}
		if !rowChanged {
			continue
		}
		changed = true
	}
	if !changed {
		return cloneTrackerSnapshot(*cached), nil
	}
	next.ObservedAt = observedAt

	s.mu.Lock()
	s.trackerCache = &next
	s.mu.Unlock()
	return next, nil
}

func (s *Snapshotter) reconcileClockTrackerRow(row *SessionSnapshot, observedAt time.Time, typicalCache *toolTypicalDurationCache) (bool, error) {
	// Completed turns and SessionStart with no following prompt become idle
	// after their grace periods. Other states are driven by fsnotify.
	if row.State != "done" && row.State != "starting" {
		return false, nil
	}
	before := *row
	_, _ = state.MarkSessionObservedAt(s.StateRoot(), row.ID, observedAt)
	ss, err := state.LoadSessionStateAt(s.StateRoot(), row.ID)
	if err != nil {
		return false, err
	}
	if ss == nil {
		return false, nil
	}
	s.applySessionState(row, ss, observedAt, typicalCache)
	if sameClockTrackerRow(before, *row) {
		*row = before
		return false, nil
	}
	return true, nil
}

func sameClockTrackerRow(a, b SessionSnapshot) bool {
	return a.Status == b.Status &&
		a.State == b.State &&
		a.Health.Equal(b.Health) &&
		a.LatestActivity == b.LatestActivity &&
		a.Narration == b.Narration &&
		sameLastMessage(a.LastMessage, b.LastMessage) &&
		sameTime(a.ConversationAt, b.ConversationAt) &&
		sameCompacting(a.Compacting, b.Compacting) &&
		a.PiProgress == b.PiProgress &&
		sameCast(a.Cast, b.Cast) &&
		a.LastKind == b.LastKind &&
		sameTime(a.LastChatAt, b.LastChatAt) &&
		sameExchange(a.LastExchange, b.LastExchange) &&
		a.ActiveSubagents == b.ActiveSubagents &&
		artifactsEqual(a.Artifacts, b.Artifacts)
}

func sameCast(a, b *CastSnapshot) bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.Tool == b.Tool && a.StartedAt.Equal(b.StartedAt) && a.TypicalMS == b.TypicalMS
}

func sameTime(a, b *time.Time) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.Equal(*b)
}

func sameCompacting(a, b *state.Compacting) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.Trigger == b.Trigger && a.Since.Equal(b.Since)
}

func sameLastMessage(a, b *LastMessageRow) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.Text == b.Text && a.At.Equal(b.At) && a.Final == b.Final
}

func sameExchange(a, b *ExchangeRow) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return a.Kind == b.Kind && a.At.Equal(b.At)
}

func (s *Snapshotter) liveSessionSet() (map[string]struct{}, error) {
	if s.router == nil {
		return nil, fmt.Errorf("tmux router is required")
	}
	inv := s.router.Inventory(context.Background())
	for _, server := range inv.Servers {
		if server.Outcome == tmuxroute.Unavailable {
			return nil, fmt.Errorf("tmux server %s unavailable: %s", server.Label, server.Error)
		}
	}
	live := make(map[string]struct{}, len(inv.Rows))
	for _, row := range inv.Rows {
		live[row.Label+"\x00"+row.ID] = struct{}{}
	}
	return live, nil
}

func (s *Snapshotter) refreshTracker() (TrackerSnapshot, error) {
	s.clearTrackerCache()
	return s.fullTracker()
}

func (s *Snapshotter) fullTracker() (TrackerSnapshot, error) {
	current := s.currentSession()
	snap, err := s.fetcher(current)
	if err != nil {
		return TrackerSnapshot{}, err
	}
	tracker.InheritWorkerClasses(snap.Sessions)
	observedAt := snap.ObservedAt.UTC()
	if observedAt.IsZero() {
		observedAt = s.now().UTC()
	}
	artifacts := s.globalArtifacts()
	quests := s.globalQuests()
	// ponytail: a corrupt PR registry omits revisions but leaves the tracker usable; add an error state if the dock needs recovery controls.
	prs, _ := state.LivePullRequests(s.store, nil)
	statuses, _ := state.LoadPullRequestStatuses(s.store.Root())
	state.AttachPullRequestStatuses(prs, statuses)
	s.observeTrackerRows(snap.Sessions, observedAt)
	projects, unlisted, err := buildProjectSnapshots(s.store, s.projects, artifacts, quests)
	if err != nil {
		return TrackerSnapshot{}, err
	}
	health := state.ReadHealthSettings(s.StateRoot())
	return s.cacheTracker(TrackerSnapshot{
		ObservedAt:      observedAt,
		Current:         currentSessionSnapshot(current),
		Sessions:        s.sessionSnapshots(snap.Sessions, observedAt, artifacts, prs),
		Projects:        projects,
		UnlistedFolders: unlisted,
		Artifacts:       artifactSnapshots(artifacts),
		Quests:          questSnapshots(quests),
		Instructions:    instructionsPresence(state.NewInstructionsStore(s.store.Root()), ""),

		InstructionsRevs: instructionsRevs(state.NewInstructionsStore(s.store.Root()), ""),

		HealthLimitTokens:    health.ContextLimitTokens,
		HealthBudgetContexts: health.BudgetContexts,
		UsageLimits:          s.usageLimits(),
	}), nil
}

func (s *Snapshotter) cacheTracker(snapshot TrackerSnapshot) TrackerSnapshot {
	cached := cloneTrackerSnapshot(snapshot)
	s.mu.Lock()
	s.trackerCache = &cached
	s.mu.Unlock()
	return snapshot
}

func (s *Snapshotter) observeTrackerRows(rows []tracker.SessionRow, observedAt time.Time) {
	for _, row := range rows {
		if row.Status == "active" {
			_, _ = state.MarkSessionObservedAt(s.StateRoot(), row.ID, observedAt)
		}
	}
}

func cloneTrackerSnapshot(snapshot TrackerSnapshot) TrackerSnapshot {
	snapshot.Sessions = append([]SessionSnapshot(nil), snapshot.Sessions...)
	for i := range snapshot.Sessions {
		snapshot.Sessions[i].Artifacts = cloneArtifactSnapshots(snapshot.Sessions[i].Artifacts)
		if snapshot.Sessions[i].Cast != nil {
			cast := *snapshot.Sessions[i].Cast
			snapshot.Sessions[i].Cast = &cast
		}
	}
	snapshot.Artifacts = cloneArtifactSnapshots(snapshot.Artifacts)
	snapshot.Quests = append([]QuestSnapshot(nil), snapshot.Quests...)
	for i := range snapshot.Quests {
		snapshot.Quests[i].Types = append([]string(nil), snapshot.Quests[i].Types...)
	}
	snapshot.Projects = append([]ProjectSnapshot(nil), snapshot.Projects...)
	for i := range snapshot.Projects {
		snapshot.Projects[i].Instructions = cloneInstructionsSnapshot(snapshot.Projects[i].Instructions)
		snapshot.Projects[i].InstructionsRevs = cloneInstructionsRevs(snapshot.Projects[i].InstructionsRevs)
	}
	snapshot.Instructions = cloneInstructionsSnapshot(snapshot.Instructions)
	snapshot.InstructionsRevs = cloneInstructionsRevs(snapshot.InstructionsRevs)
	snapshot.UnlistedFolders = append([]UnlistedFolderSnapshot(nil), snapshot.UnlistedFolders...)
	// Windows are pointers, but a rebuild replaces them and nothing edits one.
	snapshot.UsageLimits = append([]UsageLimitsSnapshot(nil), snapshot.UsageLimits...)
	return snapshot
}

func cloneInstructionsSnapshot(instructions *InstructionsSnapshot) *InstructionsSnapshot {
	if instructions == nil {
		return nil
	}
	cloned := *instructions
	return &cloned
}

func cloneInstructionsRevs(revs *InstructionsRevsSnapshot) *InstructionsRevsSnapshot {
	if revs == nil {
		return nil
	}
	cloned := *revs
	return &cloned
}

func cloneArtifactSnapshots(artifacts []ArtifactSnapshot) []ArtifactSnapshot {
	cloned := append([]ArtifactSnapshot(nil), artifacts...)
	for i := range cloned {
		cloned[i].SessionIDs = append([]string(nil), cloned[i].SessionIDs...)
	}
	return cloned
}

func trackerSessionIndex(rows []SessionSnapshot, sessionID string) int {
	for i := range rows {
		if rows[i].ID == sessionID {
			return i
		}
	}
	return -1
}

// healthScoring is the clock and health settings a session's health score is
// computed with.
func (s *Snapshotter) healthScoring(now time.Time) state.HealthScoring {
	return state.HealthScoring{Now: now, Settings: state.ReadHealthSettings(s.StateRoot())}
}

func (s *Snapshotter) applySessionState(row *SessionSnapshot, ss *state.SessionState, observedAt time.Time, typicalCache *toolTypicalDurationCache) {
	if row == nil || ss == nil {
		return
	}
	row.Health = state.SessionHealthFromState(row.Agent, row.Health.CreatedAt, ss, s.healthScoring(observedAt))
	if row.Status != "active" {
		row.State = "stopped"
		row.ElapsedMS = 0
		row.ElapsedSince = nil
		row.LastChatAt = nil
		row.LastExchange = nil
		row.ActiveSubagents = 0
		stopped := sessionactivity.FromState(ss, "")
		row.Narration = stopped.Narration
		row.LastMessage = lastMessageRow(stopped)
		row.ConversationAt = timePtr(stopped.ConversationAt)
		row.Compacting = nil
		row.PiProgress = ""
		row.Cast = nil
		row.LatestActivity = ""
		row.LastKind = ""
		return
	}
	result := sessionactivity.FromState(ss, row.Agent)
	typicals := s.toolTypicalsForRunningTool(typicalCache, result.RunningTool)
	row.LastChatAt = timePtr(result.LastChatAt)
	row.LastExchange = exchangeRow(result)
	row.ActiveSubagents = result.ActiveSubagents
	row.Narration = result.Narration
	row.LastMessage = lastMessageRow(result)
	row.ConversationAt = timePtr(result.ConversationAt)
	row.Compacting = result.Compacting()
	row.PiProgress = result.PiProgress
	row.Cast = castSnapshot(result, row.Agent, typicals)
	if result.State != "" {
		row.State = result.State
	}
	if result.LastKind != "" || result.State == "unknown" {
		row.LastKind = result.LastKind
	}
	if result.Activity != "" || result.State == "unknown" {
		row.LatestActivity = result.Activity
	}
	elapsedSince := result.WorkingSince
	if elapsedSince.IsZero() {
		elapsedSince = result.LastEvent
	}
	row.ElapsedMS = elapsedMS(observedAt, elapsedSince)
	row.ElapsedSince = timePtr(elapsedSince)
}

func (s *Snapshotter) currentSession() tracker.SessionInfo {
	id := state.SessionIDFromEnv()
	if id == "" || !state.IsValidSessionID(id) {
		return tracker.SessionInfo{}
	}
	m, err := s.store.Read(id)
	if err != nil {
		return tracker.SessionInfo{ID: id}
	}
	return tracker.SessionInfo{
		ID:          id,
		Title:       m.Title,
		Cwd:         m.Cwd,
		SessionType: m.SessionRole(),
		Manifest:    m,
	}
}

func currentSessionSnapshot(current tracker.SessionInfo) *CurrentSession {
	if current.ID == "" {
		return nil
	}
	return &CurrentSession{
		ID:          current.ID,
		Title:       current.Title,
		SessionType: current.SessionType,
	}
}

func (s *Snapshotter) sessionSnapshots(rows []tracker.SessionRow, observedAt time.Time, artifacts []state.Artifact, prs []state.PullRequest) []SessionSnapshot {
	var typicalCache toolTypicalDurationCache
	var prScopes map[string]map[string]bool
	if len(prs) > 0 {
		prScopes = make(map[string]map[string]bool)
		for _, row := range rows {
			if row.SessionType == "master" {
				if prScopes[row.ID] == nil {
					prScopes[row.ID] = map[string]bool{}
				}
				prScopes[row.ID][row.ID] = true
			} else if row.SessionType == "worker" && row.ParentID != "" {
				if prScopes[row.ParentID] == nil {
					prScopes[row.ParentID] = map[string]bool{}
				}
				prScopes[row.ParentID][row.ID] = true
			}
		}
	}

	out := make([]SessionSnapshot, len(rows))
	root := s.StateRoot()
	scoring := s.healthScoring(observedAt)
	for i, row := range rows {
		ss, _ := state.LoadSessionStateAt(root, row.ID)
		var result sessionactivity.Result
		if row.Status == "active" {
			result = sessionactivity.FromState(ss, row.Agent)
		} else {
			stopped := sessionactivity.FromState(ss, "")
			result = sessionactivity.Result{State: "stopped", Narration: stopped.Narration, LastMessage: stopped.LastMessage, LastMessageAt: stopped.LastMessageAt, LastMessageFinal: stopped.LastMessageFinal, ConversationAt: stopped.ConversationAt}
		}
		var running *state.RunningTool
		if row.Status == "active" {
			running = result.RunningTool
		}
		typicals := s.toolTypicalsForRunningTool(&typicalCache, running)
		stateName := row.State
		if row.Status != "active" {
			stateName = "stopped"
		}
		if stateName == "" {
			stateName = result.State
		}
		lastKind := row.LastKind
		if row.Status != "active" {
			lastKind = ""
		}
		if lastKind == "" {
			lastKind = result.LastKind
		}
		snippet := row.Snippet
		if row.Status != "active" {
			snippet = ""
		} else if result.Activity != "" {
			snippet = result.Activity
		}
		elapsedSince := result.WorkingSince
		if elapsedSince.IsZero() {
			elapsedSince = result.LastEvent
		}
		if row.Status != "active" {
			elapsedSince = time.Time{}
		}
		prRev := ""
		var prCounts *PullRequestCounts
		if len(prs) > 0 {
			scope := map[string]bool{row.ID: true}
			if row.SessionType == "master" {
				scope = prScopes[row.ID]
			}
			scoped := filterPullRequests(prs, scope)
			prRev = pullRequestsRevision(scoped)
			if row.SessionType == "master" {
				prCounts = countPullRequests(scoped)
			}
		}
		out[i] = SessionSnapshot{
			ID:                row.ID,
			Title:             row.Title,
			Status:            row.Status,
			State:             stateName,
			Health:            state.SessionHealthFromState(row.Agent, row.CreatedAt, ss, scoring),
			ElapsedMS:         elapsedMS(observedAt, elapsedSince),
			ElapsedSince:      timePtr(elapsedSince),
			LastChatAt:        timePtr(result.LastChatAt),
			LastExchange:      exchangeRow(result),
			ActiveSubagents:   result.ActiveSubagents,
			Narration:         result.Narration,
			LastMessage:       lastMessageRow(result),
			ConversationAt:    timePtr(result.ConversationAt),
			Compacting:        result.Compacting(),
			PiProgress:        result.PiProgress,
			Cast:              castSnapshot(result, row.Agent, typicals),
			LatestActivity:    snippet,
			LastKind:          lastKind,
			WorktreePath:      row.Cwd,
			Agent:             row.Agent,
			SessionType:       row.SessionType,
			ParentID:          row.ParentID,
			WorkerCount:       row.WorkerCount,
			PullRequestsRev:   prRev,
			PullRequestCounts: prCounts,
			Artifacts:         artifactSnapshots(state.FilterArtifacts(artifacts, state.ArtifactScopeSession, row.ID, "")),
			Repo: RepoSnapshot{
				Identity: row.RepoIdentity,
				Name:     row.RepoName,
				Color:    row.RepoColor,
			},
			DisplayColor: row.DisplayColor,
			Class:        row.Class,

			Mode:            row.Mode,
			Model:           row.Model,
			ReasoningEffort: row.ReasoningEffort,
			ModelName:       row.ModelName,

			RequestedModel:           row.RequestedModel,
			RequestedReasoningEffort: row.RequestedReasoningEffort,
		}
		if row.Status != "active" {
			out[i].Cast = nil
			out[i].LastChatAt = nil
			out[i].LastExchange = nil
			out[i].ActiveSubagents = 0
			out[i].Compacting = nil
		}
	}
	return out
}

func castSnapshot(result sessionactivity.Result, fallbackAgent string, typicals map[state.ToolDurationKey]int64) *CastSnapshot {
	if result.RunningTool == nil {
		return nil
	}
	agent := result.Agent
	if agent == "" {
		agent = fallbackAgent
	}
	typicalMS, ok := typicals[state.ToolDurationKey{Agent: agent, Tool: result.RunningTool.Tool, Command: result.RunningTool.Command}]
	if !ok {
		typicalMS = typicals[state.ToolDurationKey{Agent: agent, Tool: result.RunningTool.Tool}]
	}
	return &CastSnapshot{
		Tool:      result.RunningTool.Tool,
		StartedAt: result.RunningTool.StartedAt,
		TypicalMS: typicalMS,
	}
}

func (s *Snapshotter) globalArtifacts() []state.Artifact {
	artifacts, err := state.LoadArtifactsGlobal(s.StateRoot())
	if err != nil {
		return nil
	}
	return artifacts
}

func (s *Snapshotter) globalQuests() []state.Quest {
	quests, err := state.LoadQuestsAt(s.StateRoot())
	if err != nil {
		return nil
	}
	return quests
}

// usageLimits lists the stored accounts by name. An unreadable file lists none.
func (s *Snapshotter) usageLimits() []UsageLimitsSnapshot {
	accounts, err := state.LoadUsageLimits(s.StateRoot())
	if err != nil {
		return nil
	}
	var limits []UsageLimitsSnapshot
	for _, name := range slices.Sorted(maps.Keys(accounts)) {
		limits = append(limits, UsageLimitsSnapshot{Account: name, UsageAccount: accounts[name]})
	}
	return limits
}

// buildProjectSnapshots lists every project the tracker shows, in the user's
// order, and the session folders that belong to none. A project is found from
// a session cwd, a repo color, an artifact, or a quest. An added folder is
// listed even when nothing lives in it yet.
func buildProjectSnapshots(store *state.Store, resolver *state.ProjectResolver, artifacts []state.Artifact, quests []state.Quest) ([]ProjectSnapshot, []UnlistedFolderSnapshot, error) {
	manifests, err := store.DiscoverSessions()
	if err != nil {
		return nil, nil, err
	}
	// Graceful degradation: an unreadable store leaves no added folders, names or order.
	registry, _ := state.NewProjectStore(store.Root()).Load()
	colors, _ := state.NewRepoColorStore(store.Root()).Load()

	found := make(map[string]state.Project)
	addPath := func(path string) bool {
		if !isProjectPath(path) {
			return false
		}
		project, ok := resolver.Resolve(registry, path)
		if ok {
			found[project.ID] = project
		}
		return ok
	}
	// A deleted project's folder is not an unlisted folder either: Settings does not offer it back
	// until the folder is added again. Its sessions stay in the tracker, ungrouped.
	deletedPath := func(path string) bool {
		return isProjectPath(path) && resolver.HiddenAt(registry, path)
	}
	sessionCwdCounts := make(map[string]int)
	for _, manifest := range manifests {
		if !addPath(manifest.Cwd) && !deletedPath(manifest.Cwd) {
			sessionCwdCounts[manifest.Cwd]++
		}
	}
	unlisted := unlistedFolderSnapshots(sessionCwdCounts, store.Root())
	for _, project := range registry.AddedProjects() {
		found[project.ID] = project
	}
	for id := range colors {
		addPath(id)
	}
	for _, artifact := range artifacts {
		addPath(artifact.ProjectID)
	}
	for _, quest := range quests {
		if !addPath(quest.ProjectID) {
			addPath(quest.ProjectPath)
		}
	}
	if len(found) == 0 {
		return nil, unlisted, nil
	}

	instructions := state.NewInstructionsStore(store.Root())
	out := make([]ProjectSnapshot, 0, len(found))
	for _, project := range found {
		out = append(out, ProjectSnapshot{
			ID:           project.ID,
			Name:         project.Name,
			DefaultName:  project.DefaultName,
			Path:         project.Path,
			Color:        colors[project.ID].Color,
			Instructions: instructionsPresence(instructions, project.ID),

			InstructionsRevs: instructionsRevs(instructions, project.ID),
		})
	}
	ranks := state.NewProjectOrder(registry.Order)
	sort.SliceStable(out, func(i, j int) bool {
		return ranks.Less(out[i].ID, out[i].Name, out[j].ID, out[j].Name)
	})
	return out, unlisted, nil
}

// unlistedFolderSnapshots keeps the session folders that still exist, sit
// outside the state root, and are project paths, sorted by path. Each distinct
// folder is looked up once, however many sessions it holds.
func unlistedFolderSnapshots(sessionCounts map[string]int, stateRoot string) []UnlistedFolderSnapshot {
	resolvedRoot := resolvedFolderPath(stateRoot)
	var out []UnlistedFolderSnapshot
	for path, count := range sessionCounts {
		if !isProjectPath(path) {
			continue
		}
		// EvalSymlinks also fails when the folder no longer exists.
		resolved, err := filepath.EvalSymlinks(path)
		if err != nil || state.PathWithin(resolvedRoot, resolved) {
			continue
		}
		out = append(out, UnlistedFolderSnapshot{Path: path, SessionCount: count})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out
}

// resolvedFolderPath follows symlinks when the path exists, so a state root
// reached through a link still matches the real path of a session folder.
func resolvedFolderPath(path string) string {
	if resolved, err := filepath.EvalSymlinks(path); err == nil {
		return resolved
	}
	return filepath.Clean(path)
}

// isProjectPath reports whether a stored reference names a folder. Pseudo
// buckets such as "_misc" or "ungrouped", and relative paths, name no project.
func isProjectPath(path string) bool {
	path = strings.TrimSpace(path)
	return path != "" && !strings.HasPrefix(path, "_") && path != "ungrouped" && filepath.IsAbs(path)
}

func artifactSnapshots(artifacts []state.Artifact) []ArtifactSnapshot {
	sorted := state.SortedArtifacts(artifacts)
	if len(sorted) == 0 {
		return nil
	}
	out := make([]ArtifactSnapshot, 0, len(sorted))
	for _, artifact := range sorted {
		out = append(out, ArtifactSnapshot{
			ID:                 artifact.ID,
			Kind:               artifact.Kind,
			Path:               artifact.Path,
			Label:              artifact.Label,
			SessionID:          artifact.SessionID,
			SessionIDs:         artifact.SessionIDs,
			CreatedBySessionID: artifact.CreatedBySessionID,
			ProjectID:          artifact.ProjectID,
			AddedAt:            artifact.AddedAt,
			Missing:            state.ArtifactMissing(artifact.Path),
		})
	}
	return out
}

func questSnapshots(quests []state.Quest) []QuestSnapshot {
	sorted := state.SortedQuests(quests)
	if len(sorted) == 0 {
		return nil
	}
	out := make([]QuestSnapshot, 0, len(sorted))
	for _, quest := range sorted {
		out = append(out, QuestSnapshot{
			Attachments:  quest.Attachments,
			ID:           quest.ID,
			Content:      quest.Content,
			Types:        quest.Types,
			Size:         quest.Size,
			PullRequests: quest.PullRequests,
			ProjectID:    quest.ProjectID,
			ProjectPath:  quest.ProjectPath,
			ProjectName:  quest.ProjectName,
			CreatedAt:    quest.CreatedAt,
			UpdatedAt:    quest.UpdatedAt,
			SessionID:    quest.SessionID,
		})
	}
	return out
}

func elapsedMS(observedAt, since time.Time) int64 {
	if since.IsZero() || observedAt.Before(since) {
		return 0
	}
	return observedAt.Sub(since).Milliseconds()
}

func timePtr(t time.Time) *time.Time {
	if t.IsZero() {
		return nil
	}
	utc := t.UTC()
	return &utc
}

func lastMessageRow(result sessionactivity.Result) *LastMessageRow {
	if result.LastMessage == "" {
		return nil
	}
	return &LastMessageRow{Text: state.LastMessagePreview(result.LastMessage), At: result.LastMessageAt.UTC(), Final: result.LastMessageFinal}
}

func exchangeRow(result sessionactivity.Result) *ExchangeRow {
	if result.LastExchangeKind == "" || result.LastExchangeAt.IsZero() {
		return nil
	}
	return &ExchangeRow{Kind: result.LastExchangeKind, At: result.LastExchangeAt.UTC()}
}

func artifactsEqual(a, b []ArtifactSnapshot) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if !reflect.DeepEqual(a[i], b[i]) {
			return false
		}
	}
	return true
}

func questsEqual(a, b []QuestSnapshot) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if !reflect.DeepEqual(a[i], b[i]) {
			return false
		}
	}
	return true
}
