package state

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestHealthScore(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 1, 2, 12, 0, 0, 0, time.UTC)
	size := func(tokens, window int64) SessionSize {
		return SessionSize{Requests: 3, ContextTokens: tokens, ContextWindow: window, ObservedAt: now}
	}
	// compacted is a conversation that compactions summarised: sized of them with
	// a recorded total, the rest with no size.
	compacted := func(count, sized uint64, summarised int64, s SessionSize) ConversationHealth {
		return ConversationHealth{Size: s, Compactions: count, SizedCompactions: sized, SummarisedTokens: summarised}
	}
	for _, tc := range []struct {
		name       string
		conv       ConversationHealth
		settings   HealthSettings // zero means the defaults, L 250K and K 4
		wantScore  float64
		wantNone   bool
		wantBudget int64
		wantSpent  int64
		wantReason string
	}{
		{name: "fresh conversation", conv: ConversationHealth{Size: size(40_000, 0)}, wantScore: 0.96, wantBudget: 1_000_000, wantSpent: 40_000, wantReason: "0.1 of 4 contexts spent, context 40K of 250K"},
		{name: "150K of a 300K limit and four contexts", conv: ConversationHealth{Size: size(150_000, 0)}, settings: HealthSettings{ContextLimitTokens: 300_000, BudgetContexts: 4}, wantScore: 0.88, wantBudget: 1_200_000, wantSpent: 150_000, wantReason: "0.5 of 4 contexts spent, context 150K of 300K"},
		{name: "context near the limit says compact soon", conv: ConversationHealth{Size: size(200_000, 0)}, wantScore: 0.8, wantBudget: 1_000_000, wantSpent: 200_000, wantReason: "compact soon: context 200K of 250K"},
		{name: "context past the limit says compact now", conv: ConversationHealth{Size: size(260_000, 0)}, wantScore: 0.74, wantBudget: 1_000_000, wantSpent: 260_000, wantReason: "compact now: context 260K of 250K"},
		{name: "a compaction does not refill the bar", conv: compacted(1, 1, 250_000, size(30_000, 0)), wantScore: 0.72, wantBudget: 1_000_000, wantSpent: 280_000, wantReason: "1.1 of 4 contexts spent, context 30K of 250K"},
		{name: "a compaction with no size counts as one limit", conv: compacted(2, 1, 100_000, size(50_000, 0)), wantScore: 0.6, wantBudget: 1_000_000, wantSpent: 400_000, wantReason: "1.6 of 4 contexts spent, context 50K of 250K"},
		{name: "records from before sizes count every compaction at the limit", conv: compacted(18, 0, 0, SessionSize{}), wantScore: 0, wantBudget: 1_000_000, wantSpent: 4_500_000, wantReason: "hand off: 18 of 4 contexts spent"},
		{name: "a record with no context figure after a compaction", conv: compacted(1, 1, 200_000, SessionSize{}), wantScore: 0.8, wantBudget: 1_000_000, wantSpent: 200_000, wantReason: "0.8 of 4 contexts spent"},
		{name: "budget nearly spent says hand off soon", conv: compacted(3, 3, 750_000, size(160_000, 0)), wantScore: 0.09, wantBudget: 1_000_000, wantSpent: 910_000, wantReason: "hand off soon: 3.6 of 4 contexts spent"},
		{name: "hand off outranks compact", conv: compacted(3, 3, 700_000, size(260_000, 0)), wantScore: 0.04, wantBudget: 1_000_000, wantSpent: 960_000, wantReason: "hand off soon: 3.8 of 4 contexts spent"},
		{name: "budget exactly spent", conv: compacted(1, 1, 100_000, size(100_000, 0)), settings: HealthSettings{ContextLimitTokens: 100_000, BudgetContexts: 2}, wantScore: 0, wantBudget: 200_000, wantSpent: 200_000, wantReason: "hand off: 2 of 2 contexts spent"},
		{name: "one context budget", conv: ConversationHealth{Size: size(90_000, 0)}, settings: HealthSettings{ContextLimitTokens: 100_000, BudgetContexts: 1}, wantScore: 0.1, wantBudget: 100_000, wantSpent: 90_000, wantReason: "hand off soon: 0.9 of 1 context spent"},
		{name: "ten context budget", conv: ConversationHealth{Size: size(100_000, 0)}, settings: HealthSettings{ContextLimitTokens: 250_000, BudgetContexts: 10}, wantScore: 0.96, wantBudget: 2_500_000, wantSpent: 100_000, wantReason: "0.4 of 10 contexts spent, context 100K of 250K"},
		{name: "a window caps the limit", conv: ConversationHealth{Size: size(90_000, 200_000)}, wantScore: 0.81, wantBudget: 480_000, wantSpent: 90_000, wantReason: "0.7 of 4 contexts spent, context 90K of 120K"},
		{name: "a window caps the estimate of an unsized compaction", conv: compacted(1, 0, 0, size(20_000, 200_000)), wantScore: 0.71, wantBudget: 480_000, wantSpent: 140_000, wantReason: "1.1 of 4 contexts spent, context 20K of 120K"},
		{name: "a big window does not raise the limit", conv: ConversationHealth{Size: size(90_000, 1_000_000)}, wantScore: 0.91, wantBudget: 1_000_000, wantSpent: 90_000, wantReason: "0.3 of 4 contexts spent, context 90K of 250K"},
		{name: "Pi estimate and window", conv: ConversationHealth{ContextUsage: ContextUsage{Tokens: 60_000, Window: 200_000, ObservedAt: now}}, wantScore: 0.88, wantBudget: 480_000, wantSpent: 60_000, wantReason: "0.5 of 4 contexts spent, context 60K of 120K"},
		{name: "invalid settings use the defaults", conv: ConversationHealth{Size: size(100_000, 0)}, settings: HealthSettings{ContextLimitTokens: -1, BudgetContexts: 11}, wantScore: 0.9, wantBudget: 1_000_000, wantSpent: 100_000, wantReason: "0.4 of 4 contexts spent, context 100K of 250K"},
		{name: "the first request costs nothing", conv: ConversationHealth{StartTokens: 60_000, Size: size(60_000, 0)}, wantScore: 1, wantBudget: 1_000_000, wantSpent: 60_000, wantReason: "0.2 of 4 contexts spent, context 60K of 250K"},
		{name: "health is measured from the start", conv: ConversationHealth{StartTokens: 60_000, Size: size(154_000, 0)}, wantScore: 0.9, wantBudget: 1_000_000, wantSpent: 154_000, wantReason: "0.6 of 4 contexts spent, context 154K of 250K"},
		{name: "a start leaves the end of the budget where it was", conv: ConversationHealth{StartTokens: 60_000, Compactions: 4, SizedCompactions: 4, SummarisedTokens: 940_000, Size: size(60_000, 0)}, wantScore: 0, wantBudget: 1_000_000, wantSpent: 1_000_000, wantReason: "hand off: 4 of 4 contexts spent"},
		{name: "a huge start is capped at a share of the limit", conv: ConversationHealth{StartTokens: 240_000, Size: size(240_000, 0)}, wantScore: 0.84, wantBudget: 1_000_000, wantSpent: 240_000, wantReason: "compact soon: context 240K of 250K"},
		{name: "a window caps the start too", conv: ConversationHealth{StartTokens: 90_000, Size: size(90_000, 200_000)}, wantScore: 0.9, wantBudget: 480_000, wantSpent: 90_000, wantReason: "0.7 of 4 contexts spent, context 90K of 120K"},
		{name: "nothing measured", conv: ConversationHealth{}, wantNone: true},
		{name: "requests but no context yet", conv: ConversationHealth{Size: SessionSize{Requests: 1}}, wantNone: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "conv", ConversationHealth: tc.conv}}
			health := SessionHealthFromState("claude", "created", ss, HealthScoring{Now: now, Settings: tc.settings})
			if tc.wantNone {
				if health.Score != nil || health.ScoreReason != "" || health.BudgetTokens != 0 || health.SpentTokens != 0 {
					t.Fatalf("health = %+v, want no score", health)
				}
				return
			}
			if health.Score == nil || *health.Score != tc.wantScore || health.BudgetTokens != tc.wantBudget ||
				health.SpentTokens != tc.wantSpent || health.ScoreReason != tc.wantReason {
				got := -1.0
				if health.Score != nil {
					got = *health.Score
				}
				t.Fatalf("score %v budget %d spent %d reason %q, want %v %d %d %q",
					got, health.BudgetTokens, health.SpentTokens, health.ScoreReason, tc.wantScore, tc.wantBudget, tc.wantSpent, tc.wantReason)
			}
		})
	}
}

func TestHealthScoreNeverRisesOnCompaction(t *testing.T) {
	t.Parallel()
	scoreOf := func(c ConversationHealth) float64 {
		ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "c", ConversationHealth: c}}
		return *SessionHealthFromState("claude", "", ss, HealthScoring{}).Score
	}
	for _, start := range []int64{0, 60_000} {
		c := ConversationHealth{StartTokens: start, Size: SessionSize{Requests: 1, ContextTokens: 240_000}}
		before := scoreOf(c)
		c.NoteCompaction(240_000)
		c.Size.ContextTokens = 20_000 // the summary the next request reports
		if after := scoreOf(c); after > before {
			t.Fatalf("start %d: score rose from %v to %v on a compaction", start, before, after)
		}
	}
}

func TestNoteStart(t *testing.T) {
	t.Parallel()
	var c ConversationHealth
	for _, step := range []struct{ tokens, want int64 }{{0, 0}, {60_000, 60_000}, {90_000, 60_000}, {50_000, 50_000}} {
		c.NoteStart(step.tokens)
		if c.StartTokens != step.want {
			t.Fatalf("start after %d = %d, want %d", step.tokens, c.StartTokens, step.want)
		}
	}
	compacted := ConversationHealth{Compactions: 1}
	compacted.NoteStart(60_000)
	if compacted.StartTokens != 0 {
		t.Fatalf("start = %d after a compaction, want none", compacted.StartTokens)
	}
}

func TestNoteCompaction(t *testing.T) {
	t.Parallel()
	var c ConversationHealth
	c.NoteCompaction(200_000)
	c.NoteCompaction(0)
	c.NoteCompaction(-5)
	c.NoteCompaction(50_000)
	if c.Compactions != 4 || c.SizedCompactions != 2 || c.SummarisedTokens != 250_000 {
		t.Fatalf("compactions %d sized %d summarised %d, want 4 2 250000", c.Compactions, c.SizedCompactions, c.SummarisedTokens)
	}
}

func TestHealthScoreOmittedForOtherConversation(t *testing.T) {
	t.Parallel()
	ss := &SessionState{Health: ConversationState{Agent: "codex", ID: "c", ConversationHealth: ConversationHealth{Compactions: 2}}}
	if health := SessionHealthFromState("claude", "", ss, HealthScoring{}); health.Score != nil {
		t.Fatalf("score = %v for another harness's conversation", *health.Score)
	}
}

func TestCacheCold(t *testing.T) {
	t.Parallel()
	now := time.Date(2026, 1, 2, 12, 0, 0, 0, time.UTC)
	for _, tc := range []struct {
		name   string
		age    time.Duration
		tokens int64
		want   bool
	}{
		{"exactly an hour old", time.Hour, 150_000, false},
		{"just over an hour old", time.Hour + time.Nanosecond, 150_000, true},
		{"exactly 100K", 2 * time.Hour, 100_000, true},
		{"just under 100K", 2 * time.Hour, 99_999, false},
		{"fresh and large", time.Minute, 400_000, false},
		{"no context after compaction", 2 * time.Hour, 0, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "c", ConversationHealth: ConversationHealth{
				Size: SessionSize{Requests: 1, ContextTokens: tc.tokens, ObservedAt: now.Add(-tc.age)},
			}}}
			if got := SessionHealthFromState("claude", "", ss, HealthScoring{Now: now}).CacheCold; got != tc.want {
				t.Fatalf("cache_cold = %v, want %v", got, tc.want)
			}
		})
	}
}

func TestReadHealthSettings(t *testing.T) {
	t.Parallel()
	write := func(content string) string {
		root := t.TempDir()
		if content != "" {
			if err := os.WriteFile(filepath.Join(root, HealthSettingsFile), []byte(content), 0o600); err != nil {
				t.Fatal(err)
			}
		}
		return root
	}
	defaults := HealthSettings{ContextLimitTokens: DefaultContextLimitTokens, BudgetContexts: DefaultBudgetContexts}
	for name, tc := range map[string]struct {
		content string
		want    HealthSettings
	}{
		"missing file":      {"", defaults},
		"both":              {`{"context_limit_tokens": 400000, "budget_contexts": 6}`, HealthSettings{400_000, 6}},
		"limit only":        {`{"context_limit_tokens": 400000}`, HealthSettings{400_000, DefaultBudgetContexts}},
		"budget only":       {`{"budget_contexts": 2}`, HealthSettings{DefaultContextLimitTokens, 2}},
		"zero limit":        {`{"context_limit_tokens": 0}`, defaults},
		"negative limit":    {`{"context_limit_tokens": -5}`, defaults},
		"budget too small":  {`{"budget_contexts": 0}`, defaults},
		"budget too large":  {`{"budget_contexts": 11, "context_limit_tokens": 300000}`, HealthSettings{300_000, DefaultBudgetContexts}},
		"fractional budget": {`{"budget_contexts": 2.5}`, defaults},
		"malformed":         {`{"context_limit_tokens": `, defaults},
		"wrong type":        {`{"context_limit_tokens": "big", "budget_contexts": "4"}`, defaults},
		"other key set":     {`{"other": 1}`, defaults},
	} {
		if got := ReadHealthSettings(write(tc.content)); got != tc.want {
			t.Errorf("%s: settings = %+v, want %+v", name, got, tc.want)
		}
	}
}

func TestWriteHealthSettings(t *testing.T) {
	t.Parallel()
	root := filepath.Join(t.TempDir(), "state")
	limit, budget := int64(175_000), 6
	if got, err := WriteHealthSettings(root, &limit, nil); err != nil || got != (HealthSettings{175_000, DefaultBudgetContexts}) {
		t.Fatalf("limit alone = %+v, %v", got, err)
	}
	if got, err := WriteHealthSettings(root, nil, &budget); err != nil || got != (HealthSettings{175_000, 6}) {
		t.Fatalf("budget alone kept the limit? %+v, %v", got, err)
	}
	limit = 300_000
	if got, err := WriteHealthSettings(root, &limit, nil); err != nil || got != (HealthSettings{300_000, 6}) {
		t.Fatalf("limit alone kept the budget? %+v, %v", got, err)
	}
	keep := ReadHealthSettings(root)
	zero, one, eleven := int64(0), 1, 11
	negative := int64(-1)
	for name, call := range map[string]func() error{
		"nothing":         func() error { _, err := WriteHealthSettings(root, nil, nil); return err },
		"zero limit":      func() error { _, err := WriteHealthSettings(root, &zero, nil); return err },
		"negative limit":  func() error { _, err := WriteHealthSettings(root, &negative, nil); return err },
		"budget too high": func() error { _, err := WriteHealthSettings(root, nil, &eleven); return err },
		"good limit with a bad budget": func() error {
			good := int64(100_000)
			_, err := WriteHealthSettings(root, &good, &[]int{0}[0])
			return err
		},
	} {
		if err := call(); err == nil {
			t.Errorf("%s: write succeeded, want a refusal", name)
		}
	}
	if got := ReadHealthSettings(root); got != keep {
		t.Fatalf("a refused write changed the settings to %+v", got)
	}
	if _, err := WriteHealthSettings(root, nil, &one); err != nil {
		t.Fatalf("budget 1 refused: %v", err)
	}
}

func TestSessionHealthEqual(t *testing.T) {
	t.Parallel()
	a, b := 0.5, 0.5
	base := SessionHealth{CreatedAt: "x"}
	withScore := func(p *float64) SessionHealth { h := base; h.Score = p; return h }
	if !withScore(&a).Equal(withScore(&b)) || !withScore(nil).Equal(withScore(nil)) {
		t.Fatal("equal values compared unequal")
	}
	b = 0.4
	if withScore(&a).Equal(withScore(&b)) || withScore(&a).Equal(withScore(nil)) || withScore(nil).Equal(withScore(&a)) {
		t.Fatal("different scores compared equal")
	}
	other := withScore(&a)
	other.CacheCold = true
	if withScore(&a).Equal(other) {
		t.Fatal("cache_cold difference ignored")
	}
}
