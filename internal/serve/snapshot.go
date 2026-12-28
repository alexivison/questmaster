//go:build linux || darwin

// Package serve exposes questmaster runtime snapshots and socket mutations over
// a local transport. It is a presentation layer over existing runtime and
// tracker readers; it never owns orchestration state.
package serve

import (
	"context"
	"fmt"
	"maps"
	"reflect"
	"slices"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tracker"
)

// Snapshotter builds the read-only data surfaces served to clients.
type Snapshotter struct {
	store        *state.Store
	router       *tmuxroute.Router
	fetcher      tracker.SessionFetcher
	projects     *state.ProjectResolver
	now          func() time.Time
	mu           sync.Mutex
	trackerCache *TrackerSnapshot
}

// NewSnapshotter creates a snapshot reader from existing qm services.
func NewSnapshotter(store *state.Store, now func() time.Time, router *tmuxroute.Router) *Snapshotter {
	if store == nil {
		store = state.OpenStore(state.StateRoot())
	}
	if now == nil {
		now = time.Now
	}
	projects := state.NewProjectResolver()
	return &Snapshotter{
		store:    store,
		router:   router,
		fetcher:  tracker.NewLiveSessionFetcher(store, projects, router),
		projects: projects,
		now:      now,
	}
}

// StateRoot returns the durable session-state root read by serve.
func (s *Snapshotter) StateRoot() string {
	if s == nil || s.store == nil {
		return state.StateRoot()
	}
	return s.store.Root()
}

func (s *Snapshotter) Invalidate(change Change) {
	if contains(change.Topics, topicTracker) {
		if change.Clock && len(change.SessionIDs) == 0 {
			return
		}
		// A state.json or state.jsonl rewrite cannot change tmux liveness, so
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
	changed := !elementsDeepEqual(cached.Artifacts, next.Artifacts) || !elementsDeepEqual(cached.Quests, next.Quests)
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
		if !manifest.LacksDedicatedServer() {
			handle, routeErr := s.router.Route(manifest)
			if routeErr != nil {
				return s.refreshTracker()
			}
			if liveSessions[tmuxroute.SessionKey{Label: handle.Label(), ID: sessionID}] {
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
	// A killed prompt hook leaves no file event behind.
	prompted := false
	if row.PendingPrompt != nil {
		prompt := s.pendingPrompt(row.ID, row.Status, row.SessionType)
		prompted = !samePrompt(row.PendingPrompt, prompt)
		row.PendingPrompt = prompt
	}
	// Completed turns and SessionStart with no following prompt become idle
	// after their grace periods. Other states are driven by fsnotify.
	if row.State != "done" && row.State != "starting" {
		return prompted, nil
	}
	before := *row
	_, _ = state.MarkSessionObservedAt(s.StateRoot(), row.ID, observedAt)
	ss, err := state.LoadSessionStateAt(s.StateRoot(), row.ID)
	if err != nil {
		return false, err
	}
	if ss == nil {
		return prompted, nil
	}
	s.applySessionState(row, ss, observedAt, typicalCache)
	if sameClockTrackerRow(before, *row) {
		*row = before
		return prompted, nil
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
		sameTime(a.SpokenAt, b.SpokenAt) &&
		sameTime(a.ConversationAt, b.ConversationAt) &&
		sameCompacting(a.Compacting, b.Compacting) &&
		a.PiProgress == b.PiProgress &&
		samePrompt(a.PendingPrompt, b.PendingPrompt) &&
		sameCast(a.Cast, b.Cast) &&
		a.LastKind == b.LastKind &&
		sameTime(a.LastChatAt, b.LastChatAt) &&
		sameExchange(a.LastExchange, b.LastExchange) &&
		a.ActiveSubagents == b.ActiveSubagents &&
		elementsDeepEqual(a.Artifacts, b.Artifacts)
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

func (s *Snapshotter) liveSessionSet() (map[tmuxroute.SessionKey]bool, error) {
	if s.router == nil {
		return nil, fmt.Errorf("tmux router is required")
	}
	inv := s.router.Inventory(context.Background())
	for _, server := range inv.Servers {
		if server.Outcome == tmuxroute.Unavailable {
			return nil, fmt.Errorf("tmux server %s unavailable: %s", server.Label, server.Error)
		}
	}
	return inv.Live(), nil
}

func (s *Snapshotter) refreshTracker() (TrackerSnapshot, error) {
	s.clearTrackerCache()
	return s.fullTracker()
}

func (s *Snapshotter) fullTracker() (TrackerSnapshot, error) {
	snap, err := s.fetcher()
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

// elementsDeepEqual is reflect.DeepEqual on slices, except that nil and empty are equal.
func elementsDeepEqual[T any](a, b []T) bool {
	return slices.EqualFunc(a, b, func(x, y T) bool { return reflect.DeepEqual(x, y) })
}
