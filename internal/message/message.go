//go:build linux || darwin

// Package message provides relay, broadcast, read, report-back, and worker enumeration.
package message

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"sort"
	"strings"
	"time"

	"github.com/alexivison/questmaster/internal/agent"
	"github.com/alexivison/questmaster/internal/conversation"
	"github.com/alexivison/questmaster/internal/sessionactivity"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/alexivison/questmaster/internal/tuiscreen"
	"github.com/alexivison/questmaster/internal/workerfeed"
	"github.com/charmbracelet/x/ansi"
)

// LargeMessageThreshold is the character count above which messages use file indirection.
const LargeMessageThreshold = 200

const agentRole = "agent"

// Service provides messaging operations between questmaster sessions.
type Service struct {
	store    *state.Store
	router   *tmuxroute.Router
	routeErr error
	dial     func(context.Context, string, string) (net.Conn, error)
	// inboxWait bounds a send's wait for a headless worker still starting; zero
	// is the agent package's default. Tests shorten it.
	inboxWait time.Duration
	// gitStatus reads a worker's checkout for its report's worktree line; nil runs git.
	gitStatus gitStatusFunc
}

// NewService creates a messaging service.
func NewService(store *state.Store, client *tmux.Client) *Service {
	router, err := tmuxroute.NewProduction(store, client)
	return &Service{store: store, router: router, routeErr: err}
}

// NewServiceWithRouter uses explicit server clients, including private test sockets.
func NewServiceWithRouter(store *state.Store, router *tmuxroute.Router) *Service {
	return &Service{store: store, router: router}
}

func (s *Service) recipient(id string) (state.Manifest, tmuxroute.Handle, error) {
	if s.routeErr != nil {
		return state.Manifest{}, tmuxroute.Handle{}, s.routeErr
	}
	m, err := s.store.Read(id)
	if err != nil {
		return state.Manifest{}, tmuxroute.Handle{}, fmt.Errorf("read recipient manifest: %w", err)
	}
	handle, err := s.router.Route(m)
	return m, handle, err
}

// WorkerInfo holds status information for a worker session.
type WorkerInfo struct {
	SessionID string `json:"session_id"`
	Status    string `json:"status"`
	Title     string `json:"title"`
	// Compacting is set while the worker compacts its context, as in a tracker row.
	Compacting *state.Compacting `json:"compacting,omitempty"`
	// The worker's mode, model and effort, as in a tracker row.
	state.AgentRuntime
}

// Relay sends an unattributed external message to a session's agent pane.
func (s *Service) Relay(ctx context.Context, workerID, message string) (Sent, error) {
	if !state.IsValidSessionID(workerID) {
		return Sent{}, fmt.Errorf("invalid worker id: %q", workerID)
	}
	m, handle, err := s.recipient(workerID)
	if err != nil {
		return Sent{}, fmt.Errorf("read worker manifest: %w", err)
	}
	if err := validateRecipient(m, workerID); err != nil {
		return Sent{}, err
	}
	client := handle.Client()
	if err := client.EnsureSessionRunning(ctx, workerID, "worker"); err != nil {
		return Sent{}, err
	}

	target, err := client.ResolveRole(ctx, workerID, agentRole, tmux.WindowWorkspace)
	if err != nil {
		return Sent{}, fmt.Errorf("resolve agent pane in %q: %w", workerID, err)
	}

	const prefix = "[FROM:external] "
	return s.deliver(ctx, m, handle, target, prefix+message, peerPointer, prefix)
}

// Sent is how a direct send went: its delivery label, and a reason where the label
// alone would mislead. For a submitted send that is why the look at the input box after
// Enter could not confirm it. For SendUser's empty label it is why the send was held
// (nothing typed), or TypedNotSent.
type Sent struct {
	Delivery Delivery
	Reason   string
}

// TypedNotSent is SendUser's reason for a tmux.ErrTypedNotSent.
const TypedNotSent = "the text is typed in the input box, but Enter did not send it; press Enter there, since sending it again would add a second copy"

// SendUser sends the user's own words to a session's agent, master or worker, as
// typed: with no sender tag. The native message carries a flag instead
// (agent.InboxMessage.FromUser), which a headless worker's open question takes as the
// user's answer, as it takes [FROM:external] from a shell. The native socket takes it
// first. A keystroke fallback types only after the screen check passes, for every
// harness; when it fails, nothing is typed and the reply is held with the check's reason.
func (s *Service) SendUser(ctx context.Context, id, text string) (Sent, error) {
	if !state.IsValidSessionID(id) {
		return Sent{}, fmt.Errorf("invalid session id: %q", id)
	}
	if strings.TrimSpace(text) == "" {
		return Sent{}, errors.New("message text is empty")
	}
	// Trailing blank space means nothing to the agent, and a Claude TUI pasted text that ends in a newline keeps
	// the Enter that follows as another line instead of submitting, so the send would sit typed in the box.
	text = strings.TrimRight(text, " \t\r\n")
	m, handle, err := s.recipient(id)
	if err != nil {
		return Sent{}, fmt.Errorf("read session manifest: %w", err)
	}
	if err := validateRecipient(m, id); err != nil {
		return Sent{}, err
	}
	client := handle.Client()
	if err := client.EnsureSessionRunning(ctx, id, m.AgentSessionType()); err != nil {
		return Sent{}, err
	}
	target, err := client.ResolveRole(ctx, id, agentRole, tmux.WindowWorkspace)
	if err != nil {
		return Sent{}, fmt.Errorf("resolve agent pane in %q: %w", id, err)
	}
	sent, err := s.deliverWith(ctx, m, handle, target, text, userPointer, "", true)
	var held *HeldError
	switch {
	case errors.As(err, &held):
		return Sent{Reason: held.Reason}, nil
	case errors.Is(err, tmux.ErrTypedNotSent):
		return Sent{Reason: TypedNotSent}, nil
	}
	return sent, err
}

// RelayFrom sends a message to a worker's agent pane with sender provenance.
func (s *Service) RelayFrom(ctx context.Context, senderID, targetID, message string) (Sent, error) {
	if !state.IsValidSessionID(senderID) {
		return Sent{}, fmt.Errorf("invalid sender id: %q", senderID)
	}
	if !state.IsValidSessionID(targetID) {
		return Sent{}, fmt.Errorf("invalid worker id: %q", targetID)
	}
	recipient, handle, err := s.recipient(targetID)
	if err != nil {
		return Sent{}, fmt.Errorf("read worker manifest: %w", err)
	}
	if err := validateRecipient(recipient, targetID); err != nil {
		return Sent{}, err
	}
	client := handle.Client()
	sender, _ := s.store.Read(senderID)
	if err := s.requireSenderFree(sender); err != nil {
		return Sent{}, err
	}
	if err := client.EnsureSessionRunning(ctx, targetID, "worker"); err != nil {
		return Sent{}, err
	}

	target, err := client.ResolveRole(ctx, targetID, agentRole, tmux.WindowWorkspace)
	if err != nil {
		return Sent{}, fmt.Errorf("resolve agent pane in %q: %w", targetID, err)
	}

	prefix := recipientPrefix(senderID, sender, recipient)
	pointer := peerPointer
	if strings.HasPrefix(prefix, "[MASTER:") {
		pointer = relayPointer
	}
	sent, err := s.deliver(ctx, recipient, handle, target, prefix+message, pointer, prefix)
	if err != nil {
		return Sent{}, err
	}
	if sent.Delivery != "" { // a held message reached nobody, so the Worker Log does not show it
		s.recordInstructions(senderID, targetID, sender, recipient, message)
	}
	return sent, nil
}

func (s *Service) nativeDeliver(ctx context.Context, client *tmux.Client, m state.Manifest, target, text string, beforeSend func() error) error {
	return s.nativeDeliverAs(ctx, client, m, target, text, beforeSend, false)
}

// nativeDeliverAs is nativeDeliver; fromUser marks text as the user's own words, sent
// with no sender tag (agent.InboxMessage.FromUser).
func (s *Service) nativeDeliverAs(ctx context.Context, client *tmux.Client, m state.Manifest, target, text string, beforeSend func() error, fromUser bool) error {
	return agent.SpecOf(m.AgentName()).Runtime.Send(ctx, agent.InboxMessage{
		Manifest: m,
		FromUser: fromUser,
		PaneIdentity: func(ctx context.Context) (int, string, error) {
			return client.PaneIdentity(ctx, target)
		},
		Text:        text,
		BeforeSend:  beforeSend,
		DialContext: s.dial,
		InboxWait:   s.inboxWait,
	})
}

// deliver tries the native socket, then tmux send-keys. A native success means the
// socket accepted the frame; a send-keys success means the text and Enter were typed.
func (s *Service) deliver(ctx context.Context, m state.Manifest, handle tmuxroute.Handle, target, message string, pointer func(string) string, pointerPrefix string) (Sent, error) {
	return s.deliverWith(ctx, m, handle, target, message, pointer, pointerPrefix, false)
}

// deliverWith is deliver, where fromUser is a send of the user's own words (SendUser):
// the native message carries the user flag, and a keystroke fallback reads the screen
// for every harness, not only Claude, and returns a refusal as a *HeldError.
func (s *Service) deliverWith(ctx context.Context, m state.Manifest, handle tmuxroute.Handle, target, message string, pointer func(string) string, pointerPrefix string, fromUser bool) (Sent, error) {
	return s.withDeliveryLock(ctx, m, func(current state.Manifest) (Sent, error) {
		return s.deliverToPane(ctx, current, handle, target, message, pointer, pointerPrefix, fromUser)
	})
}

// withDeliveryLock runs send while no handoff holds the session or cuts over
// and no switch from headless to TUI is under way for it. send gets the manifest as it is
// once the locks are held: a message that waited out a switch must see the mode
// the switch left, not the one the caller read before waiting.
func (s *Service) withDeliveryLock(ctx context.Context, m state.Manifest, send func(current state.Manifest) (Sent, error)) (Sent, error) {
	var delivered Sent
	err := s.store.WithHandoffLock(ctx, m.HandoffMasterID(), false, func() error {
		if err := s.store.RequireNoHandoffFor(m.HandoffMasterID(), m.SessionID); err != nil {
			return err
		}
		return s.store.WithDeliveryLock(ctx, m.SessionID, func() error {
			current, err := s.store.Read(m.SessionID)
			if err != nil {
				return err
			}
			if current.AgentLaunchID != m.AgentLaunchID {
				return state.ErrHandoffInProgress
			}
			delivered, err = send(current)
			return err
		})
	})
	return delivered, err
}

func (s *Service) deliverToPane(ctx context.Context, m state.Manifest, handle tmuxroute.Handle, target, message string, pointer func(string) string, pointerPrefix string, fromUser bool) (Sent, error) {
	if !typedAsUser(m, fromUser) {
		if err := s.nativeDeliverAs(ctx, handle.Client(), m, target, message, nil, fromUser); err == nil {
			return Sent{Delivery: DeliveryAccepted}, nil
		} else if !errors.Is(err, agent.ErrInboxUnavailable) {
			return Sent{}, err
		}
	}
	client := handle.Client()
	lockDir := state.SendLockDirForServer(s.store.Root(), handle.SendLockNamespace())
	var result tmux.SendResult
	if typedAsUser(m, fromUser) {
		// The user's words reach a Claude TUI as a bracketed paste, so the transcript shows them.
		text := pasteSafe(message)
		result = client.PasteWithPaneCheck(ctx, lockDir, target, text, paneCheck(client, m, fromUser, nil), readBox(m, text))
	} else {
		msg, indirected, perr := prepareMessageWith(message, pointer)
		if perr != nil {
			return Sent{}, perr
		}
		if indirected {
			msg = pointerPrefix + msg
		}
		result = client.SendWithPaneCheck(ctx, lockDir, target, msg, paneCheck(client, m, fromUser, nil), readBox(m, msg))
	}
	var refusal paneRefusal
	if fromUser && errors.As(result.Err, &refusal) {
		return Sent{}, &HeldError{Reason: string(refusal)}
	}
	return keystrokeDelivery(result)
}

// typedAsUser reports whether a send goes by keystrokes with no native attempt: the
// user's words to a Claude TUI (a master, or a worker jumped to its TUI). Claude Code
// frames anything that arrives on its socket as another session's message, so only
// typing reads as the user. A headless Claude worker has no screen and keeps the socket.
func typedAsUser(m state.Manifest, fromUser bool) bool {
	return fromUser && m.AgentName() == "claude" && m.AgentMode() != state.ModeHeadless
}

// pasteSafe drops the control characters a bracketed paste must not carry: an escape
// in the text could end the paste early and run the rest as keystrokes. Newlines and
// tabs stay; a carriage return goes, so CRLF text arrives with plain newlines.
func pasteSafe(text string) string {
	return strings.Map(func(r rune) rune {
		if (r < 0x20 && r != '\n' && r != '\t') || r == 0x7f {
			return -1
		}
		return r
	}, text)
}

// errPaneNotAtPrompt means a keystroke fallback found its pane not at its input
// box, so it typed nothing. keystrokeDelivery reports it as a held delivery.
var errPaneNotAtPrompt = errors.New("pane is not at its prompt")

// paneRefusal is errPaneNotAtPrompt with the screen check's reason.
type paneRefusal string

func (r paneRefusal) Error() string        { return errPaneNotAtPrompt.Error() + ": " + string(r) }
func (r paneRefusal) Is(target error) bool { return target == errPaneNotAtPrompt }

// HeldError says a direct send typed nothing, and why: the pane's screen was not
// the idle, empty input box of its harness.
type HeldError struct{ Reason string }

func (e *HeldError) Error() string { return "held: " + e.Reason }

// keystrokeCheck is the readiness check a keystroke fallback runs under the pane's
// send lock, once the pane is resolved, just before it types. A Claude pane is typed
// into only at its idle input box: a dialog, such as the workspace-trust prompt, would
// take the Enter as its answer, and Questmaster never answers one. Other harnesses are
// typed into as before. commit, when set, is the caller's own check and runs after this one.
func keystrokeCheck(client *tmux.Client, m state.Manifest, commit func() error) func(context.Context, string) error {
	return paneCheck(client, m, false, commit)
}

// paneCheck is keystrokeCheck; every reads the screen of any harness's pane, which a
// direct send from the user does (tuiscreen.Refusal names the harness's idle box, and
// refuses one it does not know).
func paneCheck(client *tmux.Client, m state.Manifest, every bool, commit func() error) func(context.Context, string) error {
	harness := m.AgentName()
	return func(ctx context.Context, pane string) error {
		if every || harness == "claude" {
			screen, err := client.CaptureScreen(ctx, pane)
			if err != nil {
				return err
			}
			refusal := tuiscreen.Refusal
			if every {
				refusal = tuiscreen.UserRefusal
			}
			if reason := refusal(harness, screen); reason != "" {
				return paneRefusal(reason)
			}
		}
		if commit != nil {
			return commit()
		}
		return nil
	}
}

// readBox reads the input box of m's harness for text after Enter, so a send can tell
// that the text left it.
func readBox(m state.Manifest, text string) tmux.ReadBox {
	return func(screen string) tuiscreen.Box { return tuiscreen.InputBox(m.AgentName(), screen, text) }
}

// keystrokeDelivery is what a keystroke send came to: submitted once its text and
// Enter are typed, held (nothing typed) when the pane was not at its prompt, and an
// error otherwise, tmux.ErrTypedNotSent among them.
func keystrokeDelivery(result tmux.SendResult) (Sent, error) {
	switch {
	case errors.Is(result.Err, errPaneNotAtPrompt):
		return Sent{}, nil
	case result.Err != nil:
		return Sent{}, result.Err
	}
	return Sent{Delivery: DeliverySubmitted, Reason: result.Unconfirmed}, nil
}

// Delivery says how far a message got. Neither label says the agent read it.
// The zero value means the message was held and nothing was sent. A held alert is
// tried again on the job's next pass; a held direct send is not queued, so its sender
// sends it again.
type Delivery string

const (
	// DeliveryAccepted means a native socket took the frame. Claude's socket sends no
	// reply, so a native send can show no more than this.
	DeliveryAccepted Delivery = "accepted"
	// DeliverySubmitted means tmux send-keys typed the text and Enter into the pane. A
	// send that then sees the text still in the input box is a tmux.ErrTypedNotSent.
	// "received" is reserved for a harness-observed receipt; no path produces it yet.
	DeliverySubmitted Delivery = "submitted"
)

// BroadcastResult distinguishes "no registered workers" from "registered but none reachable."
type BroadcastResult struct {
	Registered int      // total workers in manifest
	Accepted   int      // workers whose native socket accepted the message
	Submitted  int      // workers whose pane got the message through tmux send-keys
	Held       []string // workers whose pane was not at its prompt, so nothing was typed into it
	NotSent    []string // workers with the text typed in their input box and not sent
	// Unconfirmed are the submitted workers whose screen did not show that the text went.
	Unconfirmed []string
}

// BroadcastFrom sends a message with sender provenance to all workers of a master session.
func (s *Service) BroadcastFrom(ctx context.Context, senderID, masterID, message string) (BroadcastResult, error) {
	m, err := s.store.Read(masterID)
	if err != nil {
		return BroadcastResult{}, fmt.Errorf("get workers: %w", err)
	}
	if err := rejectPlainSession(m, masterID); err != nil {
		return BroadcastResult{}, err
	}
	workers := m.Workers
	if len(workers) == 0 {
		return BroadcastResult{}, nil
	}

	sender, _ := s.store.Read(senderID)
	if err := s.requireSenderFree(sender); err != nil {
		return BroadcastResult{}, err
	}
	return s.broadcastTo(ctx, workers, senderID, sender, message)
}

// broadcastTo delivers a logical message to every live worker,
// aggregating per-worker failures. Dead workers (no tmux session) are a
// legitimate state and skipped silently. Live workers whose agent pane cannot
// be resolved, whose send fails, or whose liveness check hits a transport error
// are surfaced via the returned error so a zero- or partial-delivery broadcast is
// never silent — matching the error-returning behavior of Relay.
func (s *Service) broadcastTo(ctx context.Context, workers []string, senderID string, sender state.Manifest, message string) (BroadcastResult, error) {
	result := BroadcastResult{Registered: len(workers)}
	var errs []error
	for _, wid := range workers {
		recipient, handle, err := s.recipient(wid)
		if err != nil {
			errs = append(errs, fmt.Errorf("route worker %s: %w", wid, err))
			continue
		}
		client := handle.Client()
		alive, err := client.HasSession(ctx, wid)
		if err != nil {
			errs = append(errs, fmt.Errorf("check worker %s: %w", wid, err))
			continue // deliver to remaining workers
		}
		if !alive {
			continue // dead worker — legitimate skip, not a failure
		}
		if err := validateRecipient(recipient, wid); err != nil {
			errs = append(errs, err)
			continue
		}
		target, err := client.ResolveRole(ctx, wid, agentRole, tmux.WindowWorkspace)
		if err != nil {
			errs = append(errs, fmt.Errorf("resolve agent pane in %q: %w", wid, err))
			continue
		}
		prefix := recipientPrefix(senderID, sender, recipient)
		pointer := peerPointer
		if strings.HasPrefix(prefix, "[MASTER:") {
			pointer = relayPointer
		}
		sent, err := s.deliver(ctx, recipient, handle, target, prefix+message, pointer, prefix)
		if errors.Is(err, tmux.ErrTypedNotSent) {
			result.NotSent = append(result.NotSent, wid)
			continue
		}
		if err != nil {
			errs = append(errs, fmt.Errorf("send to %q: %w", wid, err))
			continue
		}
		if sent.Delivery != "" { // a held message reached nobody, so the Worker Log does not show it
			s.recordInstructions(senderID, wid, sender, recipient, message)
		}
		switch sent.Delivery {
		case DeliveryAccepted:
			result.Accepted++
		case DeliverySubmitted:
			result.Submitted++
			if sent.Reason != "" {
				result.Unconfirmed = append(result.Unconfirmed, wid)
			}
		case "":
			result.Held = append(result.Held, wid)
		}
	}
	return result, errors.Join(errs...)
}

// Read returns what a session's agent has done lately. A plain terminal session
// has no agent, so its pane is captured, which needs it to be running. An agent
// session never is: a headless harness has no pane to read, and every harness
// records its activity for the tracker and the Worker Log. A worker reads as its
// worker feed, which is on disk, so a stopped worker reads too: that is when a
// master most wants to know why it stopped.
func (s *Service) Read(ctx context.Context, workerID string, lines int) (string, error) {
	return s.read(ctx, workerID, lines, true)
}

// ReadWithoutThinking is Read leaving out the worker's thinking entries.
func (s *Service) ReadWithoutThinking(ctx context.Context, workerID string, lines int) (string, error) {
	return s.read(ctx, workerID, lines, false)
}

func (s *Service) read(ctx context.Context, workerID string, lines int, thinking bool) (string, error) {
	m, handle, err := s.recipient(workerID)
	if err != nil {
		return "", err
	}
	client := handle.Client()
	if len(m.Agents) == 0 {
		if err := client.EnsureSessionRunning(ctx, workerID, "worker"); err != nil {
			return "", err
		}
		// A plain terminal has one pane; =id: names it whatever its indexes.
		raw, err := client.Capture(ctx, tmux.SessionTarget(workerID), lines)
		if err != nil {
			return "", err
		}
		return strings.Join(cleanRawPaneLines(raw, lines), "\n"), nil
	}
	if lines <= 0 {
		lines = defaultReadLines
	}
	return s.readRecordedActivity(m, lines, thinking), nil
}

// defaultReadLines is how much Read returns when the caller names no count.
const defaultReadLines = 50

// readRecordedActivity prefers the harness's own recent lines (Pi), then the
// worker feed, then the latest activity snippet. The harness's lines carry no mode
// switches or thinking, so the worker's newest of those follow them. The feed
// includes thinking entries unless thinking is false.
func (s *Service) readRecordedActivity(m state.Manifest, lines int, thinking bool) string {
	recent, activity := readHookActivity(m.SessionID, m.AgentName())
	if len(recent) > 0 {
		out := strings.Join(tailLines(recent, lines), "\n")
		if extras := s.recentSideEntries(m, thinking); extras != "" {
			out += "\n\n" + extras
		}
		return out
	}
	if parent := m.ExtraString("parent_session"); parent != "" {
		read := workerfeed.ReadHistory
		if !thinking {
			read = workerfeed.ReadHistoryWithoutThinking
		}
		page, err := read(s.store.Root(), parent, m.SessionID, "", lines)
		if err == nil && len(page.Entries) > 0 {
			return workerfeed.RenderText(page.Entries, false)
		}
	}
	if activity != "" {
		return strings.Join(tailLines(strings.Split(activity, "\n"), lines), "\n")
	}
	return "(no recorded activity)"
}

// What a read appends to a harness's own lines is bounded: the worker's newest mode
// entries, its newest guard blocks and, unless thinking is left out, its newest
// thinking entries.
const (
	maxReadModeEntries     = 5
	maxReadGuardEntries    = 5
	maxReadThinkingEntries = 5
	maxReadCompactEntries  = 5
)

// recentSideEntries renders the worker's newest mode switches, its newest guard
// blocks, its newest compactions and, when thinking is asked for, its newest thinking entries, in time order,
// each under its time. It is "" when there are none or the session is not a worker.
func (s *Service) recentSideEntries(m state.Manifest, thinking bool) string {
	parent := m.ExtraString("parent_session")
	if parent == "" {
		return ""
	}
	// Modes are looked for among the visible entries, so a long run of thinking cannot push one out of the page.
	entries := s.newestOfKind(parent, m.SessionID, workerfeed.KindMode, maxReadModeEntries, workerfeed.ReadHistoryWithoutThinking)
	// Pi's own lines show a blocked call as a failed one, so the block itself comes from the feed.
	entries = append(entries, s.newestOfKind(parent, m.SessionID, workerfeed.KindGuard, maxReadGuardEntries, workerfeed.ReadHistoryWithoutThinking)...)
	entries = append(entries, s.newestOfKind(parent, m.SessionID, workerfeed.KindCompact, maxReadCompactEntries, workerfeed.ReadHistoryWithoutThinking)...)
	if thinking {
		entries = append(entries, s.newestOfKind(parent, m.SessionID, workerfeed.KindThinking, maxReadThinkingEntries, workerfeed.ReadHistory)...)
	}
	if len(entries) == 0 {
		return ""
	}
	sort.SliceStable(entries, func(i, j int) bool { return entries[i].Timestamp.Before(entries[j].Timestamp) })
	return workerfeed.RenderText(entries, false)
}

// newestOfKind returns the newest max entries of kind among the worker's newest page.
func (s *Service) newestOfKind(parent, workerID, kind string, max int, read func(root, masterID, workerID, before string, limit int) (workerfeed.HistoryPage, error)) []workerfeed.Entry {
	page, err := read(s.store.Root(), parent, workerID, "", workerfeed.MaxLimit)
	if err != nil {
		return nil
	}
	var matched []workerfeed.Entry
	for _, entry := range page.Entries {
		if entry.Kind == kind {
			matched = append(matched, entry)
		}
	}
	return tailEntries(matched, max)
}

func tailEntries(entries []workerfeed.Entry, max int) []workerfeed.Entry {
	if len(entries) > max {
		return entries[len(entries)-max:]
	}
	return entries
}

// requireSenderFree refuses a message from a session a pending handoff holds.
// The recipient's own check covers a full handoff; a worker-only one holds just
// its members, so their messages to a free master or peer need this one. A
// sender with no manifest is external and never held.
func (s *Service) requireSenderFree(sender state.Manifest) error {
	if sender.SessionID == "" {
		return nil
	}
	return s.store.RequireNoHandoffFor(sender.HandoffMasterID(), sender.SessionID)
}

// Report sends a report-back message from a worker to its master's agent pane.
func (s *Service) Report(ctx context.Context, sessionID, message string) (Sent, error) {
	m, err := s.store.Read(sessionID)
	if err != nil {
		return Sent{}, fmt.Errorf("read manifest: %w", err)
	}

	parent := m.ExtraString("parent_session")
	if parent == "" {
		return Sent{}, fmt.Errorf("session %q has no parent_session — not a worker", sessionID)
	}
	if err := s.requireSenderFree(m); err != nil {
		return Sent{}, err
	}
	parentManifest, handle, err := s.recipient(parent)
	if err != nil {
		return Sent{}, fmt.Errorf("read parent manifest: %w", err)
	}
	if err := validateRecipient(parentManifest, parent); err != nil {
		return Sent{}, err
	}

	client := handle.Client()
	if err := client.EnsureSessionRunning(ctx, parent, "master"); err != nil {
		return Sent{}, err
	}

	target, err := client.ResolveRole(ctx, parent, agentRole, tmux.WindowWorkspace)
	if err != nil {
		return Sent{}, fmt.Errorf("resolve agent pane in master %q: %w", parent, err)
	}

	prefix := senderPrefix(sessionID)
	pointer := peerPointer
	text := message
	if m.AgentSessionType() != "master" {
		prefix = "[WORKER:" + sessionID + "] "
		pointer = func(path string) string { return reportPointer(path, message) }
		if tag := worktreeTag(ctx, m.Cwd, s.gitStatusFunc()); tag != "" {
			text += "\n" + tag
		}
	}
	sent, err := s.deliver(ctx, parentManifest, handle, target, prefix+text, pointer, prefix)
	if err != nil {
		return Sent{}, err
	}
	if sent.Delivery != "" { // a held report reached nobody, so the Worker Log does not show it
		_ = workerfeed.RecordChatEntryAt(s.store.Root(), sessionID, "report", message, time.Now().UTC())
	}
	return sent, nil
}

func (s *Service) gitStatusFunc() gitStatusFunc {
	if s.gitStatus != nil {
		return s.gitStatus
	}
	return gitStatus
}

func (s *Service) recordInstructions(senderID, workerID string, sender, recipient state.Manifest, text string) {
	if sender.AgentSessionType() != "master" || recipient.AgentSessionType() != "worker" || recipient.ExtraString("parent_session") != senderID {
		return
	}
	_ = workerfeed.RecordChatEntryAt(s.store.Root(), workerID, "instructions", text, time.Now().UTC())
}

// Workers returns status information for all workers of a master session.
func (s *Service) Workers(ctx context.Context, masterID string) ([]WorkerInfo, error) {
	workerIDs, err := s.store.GetWorkers(masterID)
	if err != nil {
		return nil, fmt.Errorf("get workers: %w", err)
	}

	seen := make(map[string]bool, len(workerIDs))
	var ghostHandles []tmuxroute.Handle
	var ghostHandlesErr error
	ghostHandlesLoaded := false
	workers := make([]WorkerInfo, 0, len(workerIDs))
	observations := make([]sessionactivity.Observation, 0, len(workerIDs))
	liveness := make(map[string]bool, len(workerIDs))
	for _, wid := range workerIDs {
		if seen[wid] {
			continue
		}
		seen[wid] = true
		info := WorkerInfo{SessionID: wid}

		m, handle, readErr := s.recipient(wid)
		var alive bool
		var err error
		if m.SessionID != "" && m.NeedsTmuxBackfill() {
			readErr = nil // An unrouted historical worker is stopped, not a ghost.
		} else if readErr == nil {
			alive, err = handle.Client().HasSession(ctx, wid)
		} else if errors.Is(readErr, os.ErrNotExist) {
			if !ghostHandlesLoaded {
				ghostHandles, ghostHandlesErr = s.router.RecordedHandles()
				ghostHandlesLoaded = true
			}
			err = ghostHandlesErr
			if err == nil {
				for _, candidate := range ghostHandles {
					var found bool
					found, err = candidate.Client().HasSession(ctx, wid)
					if err != nil || found {
						alive = found
						break
					}
				}
			}
		} else {
			err = readErr
		}
		if err != nil {
			info.Status = "error"
		} else {
			liveness[wid] = alive
			observations = append(observations, sessionactivity.Observation{
				Key:       wid,
				SessionID: wid,
				Agent:     m.AgentName(),
				Enabled:   alive,
			})
		}

		if readErr == nil {
			info.Title = m.Title
			info.AgentRuntime = m.AgentRuntime()
		}

		// Auto-prune ghost entries: no tmux session and no manifest.
		if err == nil && !alive && readErr != nil {
			_ = s.store.RemoveWorker(masterID, wid)
			continue
		}

		workers = append(workers, info)
	}

	results := sessionactivity.Evaluate(observations)
	for i := range workers {
		if workers[i].Status == "error" {
			continue
		}
		result := results[workers[i].SessionID]
		workers[i].Status = sessionactivity.Label(result.State, liveness[workers[i].SessionID])
		workers[i].Compacting = result.Compacting()
	}

	return workers, nil
}

// needsFileIndirection returns true if the message exceeds the tmux send-keys
// reliability threshold or contains newlines.
func needsFileIndirection(msg string) bool {
	return len(msg) > LargeMessageThreshold || strings.Contains(msg, "\n")
}

// writeRelayFile writes message content to a temp file for large-message indirection.
// Returns the temp file path.
func writeRelayFile(content string) (string, error) {
	f, err := os.CreateTemp("", "qm-relay-*.md")
	if err != nil {
		return "", fmt.Errorf("create relay file: %w", err)
	}
	defer f.Close()

	if _, err := fmt.Fprintf(f, "%s\n", content); err != nil {
		os.Remove(f.Name())
		return "", fmt.Errorf("write relay file: %w", err)
	}
	return f.Name(), nil
}

// relayPointer returns the pointer message for a relay file sent
// master→worker. It is imperative because the receiver is expected
// to open the file and act on its contents.
func relayPointer(path string) string {
	return "Read and follow the instructions in " + path + ". Act on them now, then report back with results."
}

// userPointer points at a long message the user wrote, in the user's voice: the pointer
// is typed as the message would have been, and says to act on it, which peerPointer does not.
func userPointer(path string) string {
	return conversation.UserPointer(path)
}

func peerPointer(path string) string {
	return "Message available at " + path + ". Read it if relevant."
}

func senderPrefix(senderID string) string {
	return "[FROM:" + senderID + "] "
}

func recipientPrefix(senderID string, sender, recipient state.Manifest) string {
	if sender.AgentSessionType() == "master" && recipient.AgentSessionType() == "worker" && recipient.ExtraString("parent_session") == senderID {
		return "[MASTER:" + senderID + "] "
	}
	return senderPrefix(senderID)
}

// maxPointerFirstLine caps the report's first line shown in its pointer, in runes.
const maxPointerFirstLine = 160

// reportPointer returns the pointer message for a relay file sent
// worker→master. It is a readout, not an instruction: the master
// reads the report when convenient and decides next steps. It carries the report's
// first line, so the master sees its status without opening the file.
func reportPointer(path, report string) string {
	pointer := "Worker report available at " + path + ". Read it to see the results."
	if line := firstLine(report, maxPointerFirstLine); line != "" {
		pointer += " First line: " + line
	}
	return pointer
}

// firstLine is the first non-blank line of text with control characters dropped,
// runs of spaces collapsed and at most max runes.
func firstLine(text string, max int) string {
	for _, line := range strings.Split(text, "\n") {
		line = strings.Join(strings.Fields(cleanLine(line)), " ")
		if line == "" {
			continue
		}
		if r := []rune(line); len(r) > max {
			line = string(r[:max-1]) + "…"
		}
		return line
	}
	return ""
}

// prepareMessageWith writes large tmux messages to temp files. The receiver
// may read them after a long tool run, so the OS cleans them up on reboot.
func prepareMessageWith(msg string, pointer func(string) string) (string, bool, error) {
	if !needsFileIndirection(msg) {
		return msg, false, nil
	}
	path, err := writeRelayFile(msg)
	if err != nil {
		return "", false, err
	}
	return pointer(path), true, nil
}

func validateRecipient(m state.Manifest, sessionID string) error {
	if err := rejectPlainSession(m, sessionID); err != nil {
		return err
	}
	if name := m.AgentName(); !agent.IsBuiltin(name) {
		return fmt.Errorf("session %s uses unsupported agent %q", sessionID, name)
	}
	return nil
}

func rejectPlainSession(m state.Manifest, sessionID string) error {
	if len(m.Agents) == 0 {
		return fmt.Errorf("session %s has no agent (plain terminal session)", sessionID)
	}
	return nil
}

// readHookActivity returns the agent pane's recent lines and its latest activity
// snippet as the hooks recorded them.
func readHookActivity(sessionID, agentName string) (recent []string, activity string) {
	ss, err := state.LoadSessionState(sessionID)
	if err != nil || ss == nil || ss.Version != state.SchemaVersion {
		return nil, ""
	}
	pane, ok := ss.Panes[agentRole]
	if !ok || (pane.Agent != "" && pane.Agent != agentName) {
		return nil, ""
	}
	return pane.Recent, strings.TrimSpace(pane.Activity)
}

func cleanRawPaneLines(raw string, max int) []string {
	cleaned := make([]string, 0)
	for _, line := range strings.Split(raw, "\n") {
		clean := strings.TrimSpace(ansi.Strip(line))
		if clean == "" {
			continue
		}
		cleaned = append(cleaned, clean)
	}
	return tailLines(cleaned, max)
}

func tailLines(lines []string, max int) []string {
	if max > 0 && len(lines) > max {
		return lines[len(lines)-max:]
	}
	return lines
}
