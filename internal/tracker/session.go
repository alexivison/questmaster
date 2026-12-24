package tracker

import (
	"context"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
)

var builtinAgentRegistry = func() *agent.Registry {
	registry, err := agent.NewRegistry(agent.DefaultConfig())
	if err != nil {
		return nil
	}
	return registry
}()

// SessionInfo holds resolved session metadata.
type SessionInfo struct {
	ID          string
	Title       string
	Cwd         string
	SessionType string
	Manifest    state.Manifest
}

// SessionRow is the display-ready session data for the tracker.
//
// State / LastKind come from the per-session state.json that hooks write.
type SessionRow struct {
	ID           string
	Title        string
	Cwd          string
	CreatedAt    string
	Agent        string
	Status       string // "active" or "stopped"
	SessionType  string // "master", "worker", or "shell"
	ParentID     string
	WorkerCount  int
	DisplayColor string // effective (last-write-wins) gutter color
	Class        string
	Snippet      string
	// Mode is the agent's mode, "headless" or "tui"; empty for a plain terminal.
	Mode string
	// Model and ReasoningEffort are what a headless harness reported at start.
	// Empty for a session that never ran headless, and after a relaunch.
	Model, ReasoningEffort string
	// ModelName is the harness's own display name for Model, when it gave one.
	ModelName string
	// RequestedModel and RequestedReasoningEffort are what the agent was
	// launched with on request, empty when it took its default.
	RequestedModel, RequestedReasoningEffort string

	// Repo grouping. RepoIdentity is the canonical parent-repo key (shared by
	// all worktrees of a repo); "" means the cwd is not in a git repo and the
	// row lands in the trailing ungrouped section. RepoColor is the repo's own
	// persisted color (drives the section header), independent of any session
	// override folded into DisplayColor.
	RepoIdentity string
	RepoName     string
	RepoColor    string
	State        string // working|blocked|done|idle|starting|stopped|unknown
	LastKind     string // last hook event kind (drives streaming-prose suffix)
	IsCurrent    bool
}

// TrackerSnapshot is the full rendered data set for one refresh tick.
type TrackerSnapshot struct {
	Sessions   []SessionRow
	Current    CurrentSessionDetail
	ObservedAt time.Time
}

// CurrentSessionDetail carries the current session metadata needed by the
// tracker header.
type CurrentSessionDetail struct {
	Title       string
	SessionType string
}

// SessionFetcher loads all session data for the tracker.
type SessionFetcher func(current SessionInfo) (TrackerSnapshot, error)

type sessionIndex struct {
	liveSessions map[string]struct{}
	servers      map[string]tmuxroute.ServerInventory
}

// NewLiveSessionFetcher creates a SessionFetcher backed by shared services.
// The project resolver and repo-color store are owned by the caller and
// captured by the returned closure, so their memo tables persist across
// refresh ticks (a session's cwd does not change projects within a run).
func NewLiveSessionFetcher(tmuxClient *tmux.Client, store *state.Store, projects *state.ProjectResolver, routers ...*tmuxroute.Router) SessionFetcher {
	var router *tmuxroute.Router
	if len(routers) > 0 {
		router = routers[0]
	}
	if router == nil {
		return func(SessionInfo) (TrackerSnapshot, error) {
			return TrackerSnapshot{}, fmt.Errorf("tmux router is required for tracker")
		}
	}
	lastStatus := map[string]string{}
	var fetchMu sync.Mutex
	repoColors := state.NewRepoColorStore(store.Root())
	projectRegistry := state.NewProjectStore(store.Root())
	return func(current SessionInfo) (TrackerSnapshot, error) {
		fetchMu.Lock()
		defer fetchMu.Unlock()
		manifests, err := store.DiscoverSessions()
		if err != nil {
			return TrackerSnapshot{}, fmt.Errorf("discover sessions: %w", err)
		}
		sort.SliceStable(manifests, func(i, j int) bool {
			return StableSessionOrderKey(manifests[i]) > StableSessionOrderKey(manifests[j])
		})

		ctx := context.Background()
		observedAt := time.Now()
		index := buildSessionIndex(ctx, router)
		// Graceful degradation: a missing or unreadable store reads as "no repo
		// colors" or "no project settings" rather than failing the refresh.
		repoColorMap, _ := repoColors.Load()
		registry, _ := projectRegistry.Load()
		lookup := projectLookup{resolver: projects, registry: registry, colors: repoColorMap}
		rows := make([]SessionRow, 0, len(manifests))
		nextStatus := make(map[string]string, len(manifests))
		manifestByID := make(map[string]state.Manifest, len(manifests))
		for _, manifest := range manifests {
			manifestByID[manifest.SessionID] = manifest
		}

		for _, manifest := range manifests {
			label := ""
			if !manifest.NeedsTmuxBackfill() {
				handle, err := router.Route(manifest)
				if err != nil {
					return TrackerSnapshot{}, fmt.Errorf("route %s: %w", manifest.SessionID, err)
				}
				label = handle.Label()
			}
			key := label + "\x00" + manifest.SessionID
			server := index.servers[label]
			alive := label != "" && index.hasSession(label, manifest.SessionID)
			row := ManifestToSessionRow(manifest.SessionID, manifest, alive)
			if server.Outcome == tmuxroute.Unavailable {
				prior, ok := lastStatus[key]
				if !ok {
					return TrackerSnapshot{}, fmt.Errorf("tmux server %s unavailable: %s", server.Label, server.Error)
				}
				row.Status = prior
			}
			nextStatus[key] = row.Status
			row.IsCurrent = manifest.SessionID == current.ID

			resolvedAgent := resolveManifestAgent(manifest, agent.RoleAgent)
			if resolvedAgent != nil {
				row.Agent = resolvedAgent.Name()
			}

			lookup.resolveRow(&row, manifest)
			rows = append(rows, row)
		}
		inheritWorkerDisplayColors(rows)
		InheritWorkerClasses(rows)
		lastStatus = nextStatus

		return TrackerSnapshot{
			Sessions:   GroupRowsByRepo(OrderSessionRows(rows), state.NewProjectOrder(registry.Order)),
			Current:    buildCurrentSessionDetail(current, manifestByID),
			ObservedAt: observedAt,
		}, nil
	}
}

// ManifestToSessionRow converts manifest data plus liveness into a tracker row.
func ManifestToSessionRow(id string, m state.Manifest, alive bool) SessionRow {
	sessionType := m.SessionRole()
	class := ""
	if sessionType == "master" {
		class = m.DisplayClass()
	}
	status := "stopped"
	if alive {
		status = "active"
	}

	model, effort := m.ActualAgentRuntime()
	requestedModel, requestedEffort := m.RequestedAgentRuntime()
	return SessionRow{
		ID:           id,
		Title:        m.Title,
		Cwd:          m.Cwd,
		CreatedAt:    m.CreatedAt,
		Agent:        strings.TrimSpace(m.AgentName()),
		Status:       status,
		SessionType:  sessionType,
		ParentID:     m.ExtraString("parent_session"),
		WorkerCount:  len(m.Workers),
		DisplayColor: m.DisplayColor(),
		Class:        class,

		Mode:            m.AgentMode(),
		Model:           model,
		ReasoningEffort: effort,
		ModelName:       m.ActualModelName(),

		RequestedModel:           requestedModel,
		RequestedReasoningEffort: requestedEffort,
	}
}

// StableSessionOrderKey returns the newest-first sort key used by tracker rows.
func StableSessionOrderKey(manifest state.Manifest) string {
	if manifest.CreatedAt != "" {
		return manifest.CreatedAt + "|" + manifest.SessionID
	}
	return manifest.SessionID
}

// OrderSessionRows nests workers after their masters while preserving the
// newest-first order inside each level.
func OrderSessionRows(rows []SessionRow) []SessionRow {
	order := make(map[string]int, len(rows))
	exists := make(map[string]struct{}, len(rows))
	children := make(map[string][]SessionRow)
	topLevel := make([]SessionRow, 0, len(rows))
	orphans := make([]SessionRow, 0, len(rows))

	for i := range rows {
		order[rows[i].ID] = i
		exists[rows[i].ID] = struct{}{}
	}

	for _, row := range rows {
		switch row.SessionType {
		case "master":
			topLevel = append(topLevel, row)
		case "worker":
			if _, ok := exists[row.ParentID]; ok {
				children[row.ParentID] = append(children[row.ParentID], row)
			} else {
				orphans = append(orphans, row)
			}
		default:
			topLevel = append(topLevel, row)
		}
	}

	sortByOrder := func(items []SessionRow) {
		sort.SliceStable(items, func(i, j int) bool {
			return order[items[i].ID] < order[items[j].ID]
		})
	}
	sortByOrder(topLevel)
	sortByOrder(orphans)
	for parentID := range children {
		sortByOrder(children[parentID])
	}

	ordered := make([]SessionRow, 0, len(rows))
	for _, row := range topLevel {
		ordered = append(ordered, row)
		if row.SessionType == "master" {
			ordered = append(ordered, children[row.ID]...)
		}
	}
	ordered = append(ordered, orphans...)
	return ordered
}

// GroupRowsByRepo regroups already-tree-ordered rows into project sections in
// the user's project order, with the ungrouped section (cwd not in a project)
// last, while preserving each section's existing within-section order. A
// master and its nested workers move together as one unit, so a tree is never
// split across sections; the unit's section is the top-level row's project, and
// that project is propagated onto its workers so they group and recolor under
// their master.
func GroupRowsByRepo(rows []SessionRow, order state.ProjectOrder) []SessionRow {
	type unit struct {
		identity string
		name     string
		rows     []SessionRow
	}

	units := make([]unit, 0, len(rows))
	for i := 0; i < len(rows); {
		head := rows[i]
		group := []SessionRow{head}
		j := i + 1
		if head.SessionType == "master" {
			for j < len(rows) && rows[j].SessionType == "worker" && rows[j].ParentID == head.ID {
				worker := rows[j]
				worker.RepoIdentity = head.RepoIdentity
				worker.RepoName = head.RepoName
				worker.RepoColor = head.RepoColor
				group = append(group, worker)
				j++
			}
		}
		units = append(units, unit{identity: head.RepoIdentity, name: head.RepoName, rows: group})
		i = j
	}

	sort.SliceStable(units, func(a, b int) bool {
		return lessRepoSection(order, units[a].identity, units[a].name, units[b].identity, units[b].name)
	})

	ordered := make([]SessionRow, 0, len(rows))
	for _, u := range units {
		ordered = append(ordered, u.rows...)
	}
	return ordered
}

// projectLookup carries what row resolution needs. The tracker loads it once
// per refresh, so resolving a row costs no file reads.
type projectLookup struct {
	resolver *state.ProjectResolver
	registry state.ProjectRegistry
	colors   map[string]state.RepoColor
}

// resolveRow resolves a row's project and folds the project color into its
// effective (last-write-wins) DisplayColor. Worker rows are left for
// inheritWorkerDisplayColors, which copies their master's effective color.
func (l projectLookup) resolveRow(row *SessionRow, manifest state.Manifest) {
	project, ok := l.resolver.Resolve(l.registry, manifest.Cwd)
	if !ok {
		return
	}
	// Every row (workers included) gets its own resolved project. For a worker
	// with a live master, GroupRowsByRepo later re-propagates the master's
	// project so the tree groups as one; this own-cwd value is what an orphan
	// worker (master deleted) keeps, so it still lands in its project's section.
	row.RepoIdentity = project.ID
	row.RepoName = project.Name

	rc, hasRepoColor := l.colors[project.ID]
	if hasRepoColor {
		row.RepoColor = rc.Color
	}
	// Workers take their master's effective color via inheritWorkerDisplayColors.
	// Shells keep only a color of their own: a project color never tints them.
	// Masters resolve last-write-wins against the project color here.
	if row.SessionType == "worker" || row.SessionType == "shell" {
		return
	}

	var ownAt time.Time
	if manifest.Display != nil {
		ownAt = state.ParseColorStamp(manifest.Display.ColorChangedAt)
	}
	row.DisplayColor = state.EffectiveColor(row.DisplayColor, ownAt, rc.Color, state.ParseColorStamp(rc.UpdatedAt))
}

func inheritWorkerDisplayColors(rows []SessionRow) {
	parentColors := make(map[string]string, len(rows))
	for _, row := range rows {
		if row.SessionType != "worker" && row.DisplayColor != "" {
			parentColors[row.ID] = row.DisplayColor
		}
	}
	for i := range rows {
		if rows[i].SessionType != "worker" {
			continue
		}
		rows[i].DisplayColor = parentColors[rows[i].ParentID]
	}
}

// InheritWorkerClasses derives each worker's class from its master row.
func InheritWorkerClasses(rows []SessionRow) {
	parentClasses := make(map[string]string, len(rows))
	for _, row := range rows {
		if row.SessionType == "master" {
			parentClasses[row.ID] = row.Class
		}
	}
	for i := range rows {
		if rows[i].SessionType == "worker" {
			rows[i].Class = parentClasses[rows[i].ParentID]
		}
	}
}

func buildSessionIndex(ctx context.Context, router *tmuxroute.Router) sessionIndex {
	index := sessionIndex{
		liveSessions: make(map[string]struct{}),
		servers:      make(map[string]tmuxroute.ServerInventory),
	}
	if router == nil {
		return index
	}
	inv := router.Inventory(ctx)
	for _, server := range inv.Servers {
		index.servers[server.Label] = server
	}
	for _, row := range inv.Rows {
		index.liveSessions[row.Label+"\x00"+row.ID] = struct{}{}
	}
	return index
}

func (i sessionIndex) hasSession(label, sessionID string) bool {
	_, ok := i.liveSessions[label+"\x00"+sessionID]
	return ok
}

func buildCurrentSessionDetail(current SessionInfo, manifestByID map[string]state.Manifest) CurrentSessionDetail {
	if current.ID == "" {
		return CurrentSessionDetail{}
	}

	manifest := current.Manifest
	if manifest.SessionID == "" {
		if m, ok := manifestByID[current.ID]; ok {
			manifest = m
		}
	}

	detail := CurrentSessionDetail{Title: current.Title, SessionType: current.SessionType}
	if manifest.SessionID != "" {
		if detail.Title == "" {
			detail.Title = manifest.Title
		}
		if detail.SessionType == "" {
			detail.SessionType = manifest.SessionRole()
		}
	}
	return detail
}

// lessRepoSection orders project sections by the user's project order, with the
// ungrouped section (empty identity) always last.
func lessRepoSection(order state.ProjectOrder, aID, aName, bID, bName string) bool {
	aUngrouped := aID == ""
	bUngrouped := bID == ""
	switch {
	case aUngrouped:
		return false
	case bUngrouped:
		return true
	}
	return order.Less(aID, aName, bID, bName)
}

func resolveManifestAgent(manifest state.Manifest, role agent.Role) agent.Agent {
	for _, spec := range manifest.Agents {
		if spec.Role == string(role) {
			return lookupAgent(spec.Name)
		}
	}
	return nil
}

func lookupAgent(name string) agent.Agent {
	if name == "" {
		return nil
	}
	if builtinAgentRegistry != nil {
		if resolved, err := builtinAgentRegistry.Get(name); err == nil {
			return resolved
		}
	}
	return nil
}
