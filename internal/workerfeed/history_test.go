//go:build linux || darwin

package workerfeed

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

// fullHistory is every entry ReadHistory can page through for workerID, oldest
// first, read the slow way: every line of every log forward, decoded and filtered.
// It does not use the backward reader or the window, so a disagreement points at
// one of them.
func fullHistory(t *testing.T, root, masterID, workerID string, includeThinking bool) []Entry {
	t.Helper()
	workers, err := workersForMaster(root, masterID, workerID)
	if err != nil {
		t.Fatal(err)
	}
	var candidates []Entry
	for _, w := range workers {
		logs := []string{state.SessionStateLogPath(root, w.id), state.SessionStateLogPath(root, w.id) + ".1"}
		if includeThinking {
			thinking := state.SessionThinkingLogPath(root, w.id)
			logs = append(logs, thinking, thinking+".1")
		}
		for _, path := range logs {
			data, err := os.ReadFile(path)
			if errors.Is(err, os.ErrNotExist) {
				continue
			}
			if err != nil {
				t.Fatal(err)
			}
			info, err := os.Stat(path)
			if err != nil {
				t.Fatal(err)
			}
			offset := 0
			for _, raw := range bytes.SplitAfter(data, []byte("\n")) {
				start := offset
				offset += len(raw)
				line := bytes.TrimSuffix(raw, []byte("\n"))
				if len(line) > maxHistoryLineSize {
					continue
				}
				var event state.StateEvent
				if json.Unmarshal(line, &event) != nil {
					continue
				}
				for _, entry := range deriveWorkerEvent(w, fileIdentity(info), int64(start), event) {
					if includeThinking || entry.Kind != KindThinking {
						candidates = append(candidates, entry)
					}
				}
			}
		}
	}
	sortEntries(candidates)
	return candidates
}

// referencePage is the page for before and limit, cut from the entries fullHistory
// returned.
func referencePage(t *testing.T, all []Entry, masterID, workerID, before string, limit int) HistoryPage {
	t.Helper()
	constraint, err := parseBefore(before)
	if err != nil {
		t.Fatal(err)
	}
	limit = normalizeLimit(limit)
	var candidates []Entry
	for _, entry := range all {
		if constraint.includes(entry.position) {
			candidates = append(candidates, entry)
		}
	}
	page := HistoryPage{MasterID: masterID, WorkerID: workerID, Entries: []Entry{}}
	if len(candidates) > limit {
		page.NextBefore = encodePosition(candidates[len(candidates)-limit].position)
		candidates = candidates[len(candidates)-limit:]
	}
	page.Entries = candidates
	return page
}

func historyPage(t *testing.T, root, workerID, before string, limit int, includeThinking bool) HistoryPage {
	t.Helper()
	read := ReadHistory
	if !includeThinking {
		read = ReadHistoryWithoutThinking
	}
	page, err := read(root, "qm-master", workerID, before, limit)
	if err != nil {
		t.Fatal(err)
	}
	return page
}

// checkHistoryPages walks the pages from before by next_before and checks each one
// against the reference page cut from all.
func checkHistoryPages(t *testing.T, root string, all []Entry, workerID, before string, limit int, includeThinking bool) {
	t.Helper()
	for range 1000 {
		want := referencePage(t, all, "qm-master", workerID, before, limit)
		got := historyPage(t, root, workerID, before, limit, includeThinking)
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("worker %q before %q limit %d thinking %v:\n got %+v\nwant %+v", workerID, before, limit, includeThinking, got, want)
		}
		if got.NextBefore == "" {
			return
		}
		before = got.NextBefore
	}
	t.Fatal("paging did not end")
}

// writeRandomHistory fills the logs of a master and three workers from seed. Most
// lines are events the recorder writes. Others are not: timestamps out of order,
// chat_timestamp values on both sides of the line's own ts, escapes in text, keys
// spelled oddly, duplicate and folded ts keys, garbage, and a partial last line. It
// returns the timestamps it used, so callers can page from one of them.
func writeRandomHistory(t *testing.T, root string, seed int64) []time.Time {
	t.Helper()
	rng := rand.New(rand.NewSource(seed))
	workers := []string{"qm-w1", "qm-w2", "qm-w3"}
	createMasterAndWorkers(t, root, "qm-master", workers...)
	base := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	var stamps []time.Time
	for _, id := range workers {
		for i := range 40 {
			at := base.Add(time.Duration(i)*5*time.Second + time.Duration(rng.Intn(31)-15)*time.Second)
			if rng.Intn(6) == 0 {
				at = at.Truncate(10 * time.Second)
			}
			stamps = append(stamps, at)
			recordHistoryEvent(t, rng, state.SessionStateLogPath(root, id), state.SessionThinkingLogPath(root, id), randomHistoryEvent(rng, at))
		}
	}
	for i := range 20 {
		at := base.Add(-time.Hour + time.Duration(i)*time.Minute)
		recordHistoryEvent(t, rng, state.SessionStateLogPath(root, "qm-w2")+".1", state.SessionThinkingLogPath(root, "qm-w2")+".1", randomHistoryEvent(rng, at))
		recordHistoryEvent(t, rng, state.SessionStateLogPath(root, "qm-w1")+".1", state.SessionThinkingLogPath(root, "qm-w1")+".1", randomHistoryEvent(rng, at))
	}
	appendRawLine(t, state.SessionStateLogPath(root, "qm-w3"), []byte(`{"ts":"2026-12-01T09:59:00Z","agent":"cla`))
	return stamps
}

// recordHistoryEvent writes ev the way the recorder splits it: thinking entries go to
// thinkingPath and the rest to statePath. One event in four is written whole to
// statePath instead, so its thinking entries meet the kind filter there.
func recordHistoryEvent(t *testing.T, rng *rand.Rand, statePath, thinkingPath string, ev state.StateEvent) {
	t.Helper()
	write := func(path string, e state.StateEvent) {
		line := mustMarshalEvent(e)
		if rng.Intn(4) == 0 {
			line = rawHistoryLine(t, rng, e)
		}
		appendRawLine(t, path, line)
	}
	if rng.Intn(4) == 0 {
		write(statePath, ev)
		return
	}
	visible, thinking := splitHistoryEvent(ev)
	if visible != nil {
		write(statePath, *visible)
	}
	if thinking != nil {
		write(thinkingPath, *thinking)
	}
}

// splitHistoryEvent divides the chat entries of ev as the recorder does: the thinking
// entries apart, the rest kept. A part with no entries is nil.
func splitHistoryEvent(ev state.StateEvent) (visible, thinking *state.StateEvent) {
	raw, _ := ev.Fields["chat_entries"].([]interface{})
	var keep, apart []interface{}
	for _, item := range raw {
		if entry, ok := item.(map[string]interface{}); ok && entry["chat_kind"] == state.ChatKindThinking {
			apart = append(apart, item)
		} else {
			keep = append(keep, item)
		}
	}
	if len(keep) > 0 {
		visible = &state.StateEvent{Ts: ev.Ts, Activity: ev.Activity, Fields: map[string]interface{}{"chat_entries": keep}}
	}
	if len(apart) > 0 {
		thinking = &state.StateEvent{Ts: ev.Ts, Fields: map[string]interface{}{"chat_entries": apart}}
	}
	return visible, thinking
}

// randomHistoryEvent is one state event at at, with one to three chat entries of
// mixed kinds, texts and chat timestamps.
func randomHistoryEvent(rng *rand.Rand, at time.Time) state.StateEvent {
	kinds := []string{"message", "action", "say", "report", "status", "mode", "guard", KindThinking}
	texts := []string{"plain words", "line one\nline two", "a <tag> & \"quoted\"", "日本語のテキスト", "   ", "", "go test ./..."}
	var entries []interface{}
	for n := 1 + rng.Intn(3); n > 0; n-- {
		kind := kinds[rng.Intn(len(kinds))]
		entry := map[string]interface{}{"chat_kind": kind, "chat_text": texts[rng.Intn(len(texts))]}
		if rng.Intn(40) == 0 {
			entry["chat_text"] = strings.Repeat("long text ", 300)
		}
		switch kind {
		case KindMode:
			entry["chat_reason"] = ReasonJump
		case KindGuard:
			entry["chat_reason"] = "rule"
			entry["chat_grant"] = "grant-1"
		}
		switch rng.Intn(10) {
		case 0, 1, 2:
			entry["chat_timestamp"] = at.Add(time.Duration(rng.Intn(61)-30) * time.Second).Format(time.RFC3339Nano)
		case 3:
			entry["chat_timestamp"] = "not a time"
		case 4:
			entry["chat_timestamp"] = "0001-01-01T00:00:00Z"
		}
		entries = append(entries, entry)
	}
	return state.StateEvent{Ts: at, Activity: "Read a file", Fields: map[string]interface{}{"chat_entries": entries}}
}

// rawHistoryLine is ev as a state line, changed into a form the recorder never
// writes for about half the draws; rng picks which.
func rawHistoryLine(t *testing.T, rng *rand.Rand, ev state.StateEvent) []byte {
	t.Helper()
	text := string(bytes.TrimSuffix(mustMarshalEvent(ev), []byte("\n")))
	later := ev.Ts.Add(time.Hour).Format(time.RFC3339Nano)
	switch rng.Intn(12) {
	case 0: // ts is not the first key
		data, err := json.Marshal(map[string]interface{}{"ts": ev.Ts, "agent": "claude", "fields": ev.Fields})
		if err != nil {
			t.Fatal(err)
		}
		text = string(data)
	case 1: // a second ts key, which decoding keeps
		text = strings.TrimSuffix(text, "}") + `,"ts":"` + later + `"}`
	case 2: // a case-folded ts key
		text = strings.TrimSuffix(text, "}") + `,"TS":"` + later + `"}`
	case 3: // the chat_timestamp key spelled with an escape
		text = strings.ReplaceAll(text, `"chat_timestamp"`, `"chat\u005ftimestamp"`)
	case 4: // the ts key spelled with an escape
		text = strings.Replace(text, `"ts"`, `"\u0074s"`, 1)
	case 5: // a truncated line
		text = `{"ts":"` + ev.Ts.Format(time.RFC3339Nano) + `","kind":`
	case 6: // an empty line
		text = ""
	}
	return []byte(text + "\n")
}

func appendRawLine(t *testing.T, path string, line []byte) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	file, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if _, err := file.Write(line); err != nil {
		t.Fatal(err)
	}
}

// TestReadHistoryMatchesFullScanReference checks ReadHistory and
// ReadHistoryWithoutThinking against the reference for seeded histories, page by
// page, from the newest page and from timestamps inside the history.
func TestReadHistoryMatchesFullScanReference(t *testing.T) {
	t.Parallel()
	for seed := int64(1); seed <= 6; seed++ {
		t.Run(fmt.Sprintf("seed%d", seed), func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			stamps := writeRandomHistory(t, root, seed)
			picks := []time.Time{stamps[len(stamps)/4], stamps[len(stamps)/2], stamps[3*len(stamps)/4]}
			for _, workerID := range []string{"", "qm-w2"} {
				for _, includeThinking := range []bool{true, false} {
					all := fullHistory(t, root, "qm-master", workerID, includeThinking)
					for _, limit := range []int{2, 7, 50} {
						checkHistoryPages(t, root, all, workerID, "", limit, includeThinking)
					}
					for _, at := range picks {
						checkHistoryPages(t, root, all, workerID, at.Format(time.RFC3339Nano), 3, includeThinking)
					}
				}
			}
		})
	}
}

// TestReadHistoryDecodesLinesOutsideTheRecorderForm puts a late entry on a line
// whose own ts is older than the entries that fill the window. The late entry must
// reach the page, so the line cannot have been skipped unread.
func TestReadHistoryDecodesLinesOutsideTheRecorderForm(t *testing.T) {
	t.Parallel()
	base := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	older := base.Add(time.Second).Format(time.RFC3339Nano)
	late := base.Add(2 * time.Hour).Format(time.RFC3339Nano)
	say := `{"chat_kind":"say","chat_text":"late"`
	for _, tc := range []struct{ name, line string }{
		{"recorder form, late chat_timestamp", `{"ts":"` + older + `","fields":{"chat_entries":[` + say + `,"chat_timestamp":"` + late + `"}]}}`},
		{"duplicate ts", `{"ts":"` + older + `","fields":{"chat_entries":[` + say + `}]},"ts":"` + late + `"}`},
		{"folded ts", `{"ts":"` + older + `","fields":{"chat_entries":[` + say + `}]},"TS":"` + late + `"}`},
		{"escaped chat_timestamp key", `{"ts":"` + older + `","fields":{"chat_entries":[` + say + `,"chat\u005ftimestamp":"` + late + `"}]}}`},
		{"escaped ts key", `{"\u0074s":"` + late + `","fields":{"chat_entries":[` + say + `}]}}`},
		{"ts not first", `{"agent":"claude","fields":{"chat_entries":[` + say + `}]},"ts":"` + late + `"}`},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			createMasterAndWorkers(t, root, "qm-master", "qm-w1")
			appendEvent(t, root, "qm-w1", chatEvent("message", "early", base))
			appendRawLine(t, state.SessionStateLogPath(root, "qm-w1"), []byte(tc.line+"\n"))
			for i := range 5 {
				appendEvent(t, root, "qm-w1", chatEvent("message", fmt.Sprintf("mid-%d", i), base.Add(time.Duration(10+i)*time.Second)))
			}
			page, err := ReadHistory(root, "qm-master", "qm-w1", "", 1)
			if err != nil || len(page.Entries) != 1 || page.Entries[0].Text != "late" {
				t.Fatalf("newest page = %+v, err %v; want the late entry", page.Entries, err)
			}
			if want := referencePage(t, fullHistory(t, root, "qm-master", "qm-w1", true), "qm-master", "qm-w1", "", 1); !reflect.DeepEqual(page, want) {
				t.Fatalf("page = %+v, want %+v", page, want)
			}
		})
	}
}

// TestHistoryWindowKeepsNewestInAnyOrder checks the window against a sort, for every
// limit, with timestamps that tie and entries added in shuffled order.
func TestHistoryWindowKeepsNewestInAnyOrder(t *testing.T) {
	t.Parallel()
	base := time.Unix(100, 0)
	var all []Entry
	for i := range 40 {
		at := base.Add(time.Duration(i%7) * time.Second)
		all = append(all, Entry{Text: fmt.Sprint(i), Timestamp: at, position: entryPosition{timestamp: at, workerID: "qm-w1", fileID: "f", offset: int64(i % 5), index: i}})
	}
	rng := rand.New(rand.NewSource(3))
	for limit := 1; limit <= 12; limit++ {
		order := append([]Entry(nil), all...)
		rng.Shuffle(len(order), func(i, j int) { order[i], order[j] = order[j], order[i] })
		window := historyWindow{limit: limit}
		for _, entry := range order {
			window.add(entry)
		}
		want := append([]Entry(nil), all...)
		sortEntries(want)
		want = want[len(want)-limit:]
		if !reflect.DeepEqual(window.entries, want) {
			t.Fatalf("limit %d: window holds %v, want %v", limit, windowTexts(window.entries), windowTexts(want))
		}
		oldest := want[0].position.timestamp
		if !window.cannotReach(oldest.Add(-time.Nanosecond)) || window.cannotReach(oldest) {
			t.Fatalf("limit %d: cannotReach is wrong at the oldest kept entry", limit)
		}
	}
}

func windowTexts(entries []Entry) []string {
	texts := make([]string, 0, len(entries))
	for _, entry := range entries {
		texts = append(texts, entry.Text)
	}
	return texts
}

// TestLineBoundsReadsOnlyTheRecorderForm checks which lines get bounds and what the
// bounds are. Every other line must report ok false, so that it is decoded.
func TestLineBoundsReadsOnlyTheRecorderForm(t *testing.T) {
	t.Parallel()
	at := time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)
	early := at.Add(-time.Hour)
	late := at.Add(time.Hour)
	stamp := func(v time.Time) string { return v.Format(time.RFC3339Nano) }
	for _, tc := range []struct {
		name   string
		line   string
		ok     bool
		lo, hi time.Time
	}{
		{"recorder form", `{"ts":"` + stamp(at) + `","agent":"claude","action":"Read"}`, true, at, at},
		{"chat timestamps on both sides", `{"ts":"` + stamp(at) + `","fields":{"chat_entries":[{"chat_kind":"say","chat_timestamp":"` + stamp(early) + `"},{"chat_kind":"say","chat_timestamp":"` + stamp(late) + `"}]}}`, true, early, late},
		{"escapes in text", `{"ts":"` + stamp(at) + `","fields":{"chat_entries":[{"chat_kind":"say","chat_text":"a\nb \u003c"}]}}`, true, at, at},
		{"duplicate ts", `{"ts":"` + stamp(at) + `","ts":"` + stamp(late) + `"}`, false, time.Time{}, time.Time{}},
		{"folded ts", `{"ts":"` + stamp(at) + `","Ts":"` + stamp(late) + `"}`, false, time.Time{}, time.Time{}},
		{"escaped chat key", `{"ts":"` + stamp(at) + `","fields":{"chat_entries":[{"chat\u005ftimestamp":"` + stamp(late) + `"}]}}`, false, time.Time{}, time.Time{}},
		{"text names the key", `{"ts":"` + stamp(at) + `","fields":{"chat_entries":[{"chat_kind":"say","chat_text":"chat_timestamp: x"}]}}`, false, time.Time{}, time.Time{}},
		{"unparsable chat timestamp", `{"ts":"` + stamp(at) + `","fields":{"chat_entries":[{"chat_timestamp":"soon"}]}}`, false, time.Time{}, time.Time{}},
		{"escaped ts value", `{"ts":"2026-12-01T09:00:00\u005a"}`, false, time.Time{}, time.Time{}},
		{"ts not first", `{"agent":"claude","ts":"` + stamp(at) + `"}`, false, time.Time{}, time.Time{}},
	} {
		lo, hi, ok := lineBounds([]byte(tc.line))
		if ok != tc.ok {
			t.Errorf("%s: ok = %v, want %v", tc.name, ok, tc.ok)
			continue
		}
		if ok && (!lo.Equal(tc.lo) || !hi.Equal(tc.hi)) {
			t.Errorf("%s: bounds = %v..%v, want %v..%v", tc.name, lo, hi, tc.lo, tc.hi)
		}
	}
}
