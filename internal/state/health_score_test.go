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
	withBaseline := func(conv ConversationHealth, baseline int64) ConversationHealth {
		conv.BaselineTokens = baseline
		return conv
	}
	for _, tc := range []struct {
		name       string
		conv       ConversationHealth
		limit      int64 // 0 means the default
		wantScore  float64
		wantNone   bool
		wantLimit  int64
		wantReason string
	}{
		{name: "fresh conversation is full", conv: withBaseline(ConversationHealth{Size: size(40_000, 0)}, 40_000), wantScore: 1, wantLimit: 250_000, wantReason: "context 40K of 250K"},
		{name: "unknown baseline counts from 25K", conv: ConversationHealth{Size: size(40_000, 0)}, wantScore: 0.93, wantLimit: 250_000, wantReason: "context 40K of 250K"},
		{name: "180K from a 30K start", conv: withBaseline(ConversationHealth{Size: size(180_000, 0)}, 30_000), wantScore: 0.32, wantLimit: 250_000, wantReason: "context 180K of 250K"},
		{name: "60K with one compaction", conv: withBaseline(ConversationHealth{Size: size(60_000, 0), Compactions: 1}, 20_000), wantScore: 0.78, wantLimit: 250_000, wantReason: "context 60K of 250K"},
		{name: "120K with three compactions", conv: withBaseline(ConversationHealth{Size: size(120_000, 0), Compactions: 3}, 20_000), wantScore: 0.42, wantLimit: 250_000, wantReason: "context 120K of 250K"},
		{name: "compaction penalty is capped at three", conv: withBaseline(ConversationHealth{Size: size(10_000, 0), Compactions: 9}, 10_000), wantScore: 0.85, wantLimit: 250_000, wantReason: "9 compactions"},
		{name: "past the limit clamps to zero", conv: ConversationHealth{Size: size(260_000, 0)}, wantScore: 0, wantLimit: 250_000, wantReason: "context 260K of 250K"},
		{name: "a window caps the limit", conv: ConversationHealth{Size: size(90_000, 200_000)}, wantScore: 0.32, wantLimit: 120_000, wantReason: "context 90K of 120K"},
		{name: "a big window does not raise the limit", conv: ConversationHealth{Size: size(90_000, 1_000_000)}, wantScore: 0.71, wantLimit: 250_000, wantReason: "context 90K of 250K"},
		{name: "a window above the setting keeps the setting", conv: ConversationHealth{Size: size(90_000, 1_000_000)}, limit: 100_000, wantScore: 0.13, wantLimit: 100_000, wantReason: "context 90K of 100K"},
		{name: "Pi estimate and window", conv: ConversationHealth{ContextUsage: ContextUsage{Tokens: 60_000, Window: 200_000, ObservedAt: now}}, wantScore: 0.63, wantLimit: 120_000, wantReason: "context 60K of 120K"},
		{name: "compactions without a context figure", conv: ConversationHealth{Compactions: 1}, wantScore: 0.95, wantLimit: 250_000, wantReason: "1 compaction"},
		{name: "context equals penalty is a context reason", conv: ConversationHealth{Size: size(36_250, 0), Compactions: 1}, wantScore: 0.9, wantLimit: 250_000, wantReason: "context 36K of 250K"},
		{name: "context below the baseline counts as none", conv: withBaseline(ConversationHealth{Size: size(20_000, 0)}, 25_000), wantScore: 1, wantLimit: 250_000, wantReason: "context 20K of 250K"},
		{name: "limit at the baseline, context under it", conv: withBaseline(ConversationHealth{Size: size(10_000, 0)}, 25_000), limit: 20_000, wantScore: 1, wantLimit: 20_000, wantReason: "context 10K of 20K"},
		{name: "limit at the baseline, context over it", conv: withBaseline(ConversationHealth{Size: size(30_000, 0)}, 25_000), limit: 20_000, wantScore: 0, wantLimit: 20_000, wantReason: "context 30K of 20K"},
		{name: "nothing measured", conv: ConversationHealth{}, wantNone: true},
		{name: "requests but no context yet", conv: ConversationHealth{Size: SessionSize{Requests: 1}}, wantNone: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			scoring := HealthScoring{Now: now, Limit: tc.limit}
			if scoring.Limit == 0 {
				scoring.Limit = DefaultContextLimitTokens
			}
			ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "conv", ConversationHealth: tc.conv}}
			health := SessionHealthFromState("claude", "created", ss, scoring)
			if tc.wantNone {
				if health.Score != nil || health.ScoreReason != "" || health.BudgetTokens != 0 {
					t.Fatalf("health = %+v, want no score", health)
				}
				return
			}
			if health.Score == nil || *health.Score != tc.wantScore || health.BudgetTokens != tc.wantLimit || health.ScoreReason != tc.wantReason {
				got := -1.0
				if health.Score != nil {
					got = *health.Score
				}
				t.Fatalf("score %v limit %d reason %q, want %v %d %q", got, health.BudgetTokens, health.ScoreReason, tc.wantScore, tc.wantLimit, tc.wantReason)
			}
		})
	}
}

func TestHealthScoreUsesConfiguredLimit(t *testing.T) {
	t.Parallel()
	ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "c", ConversationHealth: ConversationHealth{
		Size: SessionSize{Requests: 1, ContextTokens: 62_500}, BaselineTokens: 25_000,
	}}}
	health := SessionHealthFromState("claude", "", ss, HealthScoring{Limit: 100_000})
	if health.Score == nil || *health.Score != 0.5 || health.BudgetTokens != 100_000 {
		t.Fatalf("health = %+v", health)
	}
	// An unset limit falls back to the default.
	health = SessionHealthFromState("claude", "", ss, HealthScoring{})
	if health.BudgetTokens != DefaultContextLimitTokens {
		t.Fatalf("limit = %d, want the default", health.BudgetTokens)
	}
}

func TestNoteContextKeepsTheSmallestSize(t *testing.T) {
	t.Parallel()
	var c ConversationHealth
	for _, tokens := range []int64{0, -5, 40_000, 55_000, 30_000, 0, 35_000} {
		c.NoteContext(tokens)
	}
	if c.BaselineTokens != 30_000 {
		t.Fatalf("baseline = %d, want 30000", c.BaselineTokens)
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

func TestReadContextLimit(t *testing.T) {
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
	for name, tc := range map[string]struct {
		content string
		want    int64
	}{
		"missing file":  {"", DefaultContextLimitTokens},
		"configured":    {`{"context_limit_tokens": 400000}`, 400_000},
		"zero":          {`{"context_limit_tokens": 0}`, DefaultContextLimitTokens},
		"negative":      {`{"context_limit_tokens": -5}`, DefaultContextLimitTokens},
		"malformed":     {`{"context_limit_tokens": `, DefaultContextLimitTokens},
		"wrong type":    {`{"context_limit_tokens": "big"}`, DefaultContextLimitTokens},
		"other key set": {`{"other": 1}`, DefaultContextLimitTokens},
	} {
		if got := ReadContextLimit(write(tc.content)); got != tc.want {
			t.Errorf("%s: limit = %d, want %d", name, got, tc.want)
		}
	}
}

func TestWriteContextLimit(t *testing.T) {
	t.Parallel()
	root := filepath.Join(t.TempDir(), "state")
	if err := WriteContextLimit(root, 175_000); err != nil {
		t.Fatal(err)
	}
	if got := ReadContextLimit(root); got != 175_000 {
		t.Fatalf("limit = %d after a write of 175000", got)
	}
	for _, bad := range []int64{0, -1} {
		if err := WriteContextLimit(root, bad); err == nil {
			t.Errorf("WriteContextLimit(%d) succeeded, want a refusal", bad)
		}
	}
	if got := ReadContextLimit(root); got != 175_000 {
		t.Fatalf("a refused write changed the limit to %d", got)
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
