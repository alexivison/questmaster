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
	scoring := HealthScoring{Now: now, Budget: DefaultContextBudgetTokens}
	size := func(tokens, window int64) SessionSize {
		return SessionSize{Requests: 3, ContextTokens: tokens, ContextWindow: window, ObservedAt: now}
	}
	for _, tc := range []struct {
		name       string
		conv       ConversationHealth
		wantScore  float64
		wantNone   bool
		wantBudget int64
		wantReason string
	}{
		{name: "fresh 40K", conv: ConversationHealth{Size: size(40_000, 0)}, wantScore: 0.84, wantBudget: 250_000, wantReason: "context 40K of 250K"},
		{name: "180K", conv: ConversationHealth{Size: size(180_000, 0)}, wantScore: 0.28, wantBudget: 250_000, wantReason: "context 180K of 250K"},
		{name: "60K with one compaction", conv: ConversationHealth{Size: size(60_000, 0), Compactions: 1}, wantScore: 0.61, wantBudget: 250_000, wantReason: "context 60K of 250K"},
		{name: "120K with three compactions", conv: ConversationHealth{Size: size(120_000, 0), Compactions: 3}, wantScore: 0.07, wantBudget: 250_000, wantReason: "context 120K of 250K"},
		{name: "compaction penalty is capped", conv: ConversationHealth{Size: size(10_000, 0), Compactions: 9}, wantScore: 0.51, wantBudget: 250_000, wantReason: "9 compactions"},
		{name: "260K clamps to zero", conv: ConversationHealth{Size: size(260_000, 0)}, wantScore: 0, wantBudget: 250_000, wantReason: "context 260K of 250K"},
		{name: "window sets the budget", conv: ConversationHealth{Size: size(90_000, 475_000)}, wantScore: 0.68, wantBudget: 285_000, wantReason: "context 90K of 285K"},
		{name: "Pi estimate and window", conv: ConversationHealth{ContextUsage: ContextUsage{Tokens: 60_000, Window: 200_000, ObservedAt: now}}, wantScore: 0.5, wantBudget: 120_000, wantReason: "context 60K of 120K"},
		{name: "compactions without a context figure", conv: ConversationHealth{Compactions: 1}, wantScore: 0.85, wantBudget: 250_000, wantReason: "1 compaction"},
		{name: "context equals penalty is a context reason", conv: ConversationHealth{Size: size(37_500, 0), Compactions: 1}, wantScore: 0.7, wantBudget: 250_000, wantReason: "context 38K of 250K"},
		{name: "nothing measured", conv: ConversationHealth{}, wantNone: true},
		{name: "requests but no context yet", conv: ConversationHealth{Size: SessionSize{Requests: 1}}, wantNone: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "conv", ConversationHealth: tc.conv}}
			health := SessionHealthFromState("claude", "created", ss, scoring)
			if tc.wantNone {
				if health.Score != nil || health.ScoreReason != "" || health.BudgetTokens != 0 {
					t.Fatalf("health = %+v, want no score", health)
				}
				return
			}
			if health.Score == nil || *health.Score != tc.wantScore || health.BudgetTokens != tc.wantBudget || health.ScoreReason != tc.wantReason {
				got := -1.0
				if health.Score != nil {
					got = *health.Score
				}
				t.Fatalf("score %v budget %d reason %q, want %v %d %q", got, health.BudgetTokens, health.ScoreReason, tc.wantScore, tc.wantBudget, tc.wantReason)
			}
		})
	}
}

func TestHealthScoreUsesConfiguredBudget(t *testing.T) {
	t.Parallel()
	ss := &SessionState{Health: ConversationState{Agent: "claude", ID: "c", ConversationHealth: ConversationHealth{
		Size: SessionSize{Requests: 1, ContextTokens: 50_000},
	}}}
	health := SessionHealthFromState("claude", "", ss, HealthScoring{Budget: 100_000})
	if health.Score == nil || *health.Score != 0.5 || health.BudgetTokens != 100_000 {
		t.Fatalf("health = %+v", health)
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

func TestReadContextBudget(t *testing.T) {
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
		"missing file":  {"", DefaultContextBudgetTokens},
		"configured":    {`{"context_budget_tokens": 400000}`, 400_000},
		"zero":          {`{"context_budget_tokens": 0}`, DefaultContextBudgetTokens},
		"negative":      {`{"context_budget_tokens": -5}`, DefaultContextBudgetTokens},
		"malformed":     {`{"context_budget_tokens": `, DefaultContextBudgetTokens},
		"wrong type":    {`{"context_budget_tokens": "big"}`, DefaultContextBudgetTokens},
		"other key set": {`{"other": 1}`, DefaultContextBudgetTokens},
	} {
		if got := ReadContextBudget(write(tc.content)); got != tc.want {
			t.Errorf("%s: budget = %d, want %d", name, got, tc.want)
		}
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
