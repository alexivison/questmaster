//go:build linux || darwin

package state

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRecordUsageMergesOneWindow(t *testing.T) {
	t.Parallel()

	start := time.Date(2030, 1, 7, 12, 0, 0, 0, time.UTC)
	reset := start.Add(3 * time.Hour).Unix()
	held := UsageSample{UsedPercent: 40, ResetsAt: reset}

	tests := []struct {
		name        string
		after       time.Duration
		next        UsageSample
		wantPercent int
		wantReset   int64
		wantSeen    time.Duration
	}{
		{"higher percent wins", time.Second, UsageSample{41, reset}, 41, reset, time.Second},
		{"lower percent is ignored", 2 * time.Minute, UsageSample{39, reset}, 40, reset, 0},
		{"lower percent replaces a reading over 15 minutes old", 16 * time.Minute, UsageSample{39, reset}, 39, reset, 16 * time.Minute},
		{"equal percent refreshes after a minute", time.Minute, UsageSample{40, reset}, 40, reset, time.Minute},
		{"equal percent within a minute writes nothing", 59 * time.Second, UsageSample{40, reset}, 40, reset, 0},
		{"reset jitter is the same window", time.Second, UsageSample{39, reset + 60}, 40, reset, 0},
		{"later reset is a new window", time.Second, UsageSample{2, reset + 61}, 2, reset + 61, time.Second},
		{"earlier reset is ignored", time.Hour, UsageSample{90, reset - 61}, 40, reset, 0},
		{"missing reset is ignored", time.Hour, UsageSample{90, 0}, 40, reset, 0},
		{"percent is clamped", time.Second, UsageSample{130, reset}, 100, reset, time.Second},
		{"percent is rounded", time.Second, UsageSample{28.999999999999996 + 20, reset}, 49, reset, time.Second},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			first := UsageReading{FiveHour: &held}
			if err := RecordUsage(root, UsageAccountClaude, first, start); err != nil {
				t.Fatal(err)
			}
			next := tt.next
			if err := RecordUsage(root, UsageAccountClaude, UsageReading{FiveHour: &next}, start.Add(tt.after)); err != nil {
				t.Fatal(err)
			}
			accounts, err := LoadUsageLimits(root)
			if err != nil {
				t.Fatal(err)
			}
			got := accounts[UsageAccountClaude].FiveHour
			if got == nil || got.UsedPercent != tt.wantPercent || got.ResetsAt.Unix() != tt.wantReset || !got.ObservedAt.Equal(start.Add(tt.wantSeen)) {
				t.Fatalf("got %+v, want percent %d reset %d observed %s", got, tt.wantPercent, tt.wantReset, start.Add(tt.wantSeen))
			}
		})
	}
}

func TestRecordUsageKeepsTheWindowAReportLacks(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	now := time.Date(2030, 1, 7, 12, 0, 0, 0, time.UTC)
	weekly := &UsageSample{UsedPercent: 16, ResetsAt: now.Add(72 * time.Hour).Unix()}
	if err := RecordUsage(root, UsageAccountClaude, UsageReading{Weekly: weekly}, now); err != nil {
		t.Fatal(err)
	}
	fiveHour := &UsageSample{UsedPercent: 1, ResetsAt: now.Add(time.Hour).Unix()}
	if err := RecordUsage(root, UsageAccountClaude, UsageReading{FiveHour: fiveHour}, now); err != nil {
		t.Fatal(err)
	}
	accounts, err := LoadUsageLimits(root)
	if err != nil {
		t.Fatal(err)
	}
	account := accounts[UsageAccountClaude]
	if account.FiveHour == nil || account.FiveHour.UsedPercent != 1 || account.Weekly == nil || account.Weekly.UsedPercent != 16 {
		t.Fatalf("account = %+v", account)
	}
}

func TestRecordUsageWritesNothingWithoutAWindowAndReplacesADamagedFile(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	path := filepath.Join(root, UsageLimitsFile)
	now := time.Date(2030, 1, 7, 12, 0, 0, 0, time.UTC)
	if err := RecordUsage(root, UsageAccountClaude, UsageReading{}, now); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatalf("empty reading wrote a file: %v", err)
	}
	if err := os.WriteFile(path, []byte("{broken"), 0o600); err != nil {
		t.Fatal(err)
	}
	sample := &UsageSample{UsedPercent: 5, ResetsAt: now.Add(time.Hour).Unix()}
	if err := RecordUsage(root, UsageAccountClaude, UsageReading{FiveHour: sample}, now); err != nil {
		t.Fatal(err)
	}
	accounts, err := LoadUsageLimits(root)
	if err != nil || accounts[UsageAccountClaude].FiveHour == nil {
		t.Fatalf("accounts = %v, err = %v", accounts, err)
	}
}

func TestRenewUsageOnlyRepeatsTheStoredFigures(t *testing.T) {
	t.Parallel()

	start := time.Date(2030, 1, 7, 12, 0, 0, 0, time.UTC)
	reset := start.Add(3 * time.Hour).Unix()
	held := UsageSample{UsedPercent: 40, ResetsAt: reset}

	tests := []struct {
		name  string
		after time.Duration
		again UsageSample
		want  time.Duration
	}{
		{"same figures", time.Minute, UsageSample{40, reset}, time.Minute},
		{"same figures long after", time.Hour, UsageSample{40, reset + 60}, time.Hour},
		{"within a minute", 59 * time.Second, UsageSample{40, reset}, 0},
		{"the stored percent moved on", time.Hour, UsageSample{39, reset}, 0},
		{"another window", time.Hour, UsageSample{40, reset + 61}, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			if err := RecordUsage(root, UsageAccountClaude, UsageReading{FiveHour: &held}, start); err != nil {
				t.Fatal(err)
			}
			again := tt.again
			if err := RenewUsage(root, UsageAccountClaude, UsageReading{FiveHour: &again, Weekly: &again}, start.Add(tt.after)); err != nil {
				t.Fatal(err)
			}
			accounts, err := LoadUsageLimits(root)
			if err != nil {
				t.Fatal(err)
			}
			account := accounts[UsageAccountClaude]
			got := account.FiveHour
			if got.UsedPercent != 40 || got.ResetsAt.Unix() != reset || !got.ObservedAt.Equal(start.Add(tt.want)) || account.Weekly != nil {
				t.Fatalf("account = %+v %+v, want the held figures observed %s", got, account.Weekly, start.Add(tt.want))
			}
		})
	}
}

func TestRenewUsageStoresNothingNew(t *testing.T) {
	t.Parallel()

	root := t.TempDir()
	sample := &UsageSample{UsedPercent: 5, ResetsAt: 4102444800}
	if err := RenewUsage(root, UsageAccountClaude, UsageReading{FiveHour: sample}, time.Now()); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(root, UsageLimitsFile)); !os.IsNotExist(err) {
		t.Fatalf("renewing wrote a file: %v", err)
	}
}

func TestReplaceUsageTakesTheAccountsFigures(t *testing.T) {
	t.Parallel()

	start := time.Date(2030, 1, 7, 12, 0, 0, 0, time.UTC)
	fiveReset, weekReset := start.Add(3*time.Hour).Unix(), start.Add(72*time.Hour).Unix()
	root := t.TempDir()
	held := UsageReading{FiveHour: &UsageSample{40, fiveReset}, Weekly: &UsageSample{60, weekReset}}
	if err := RecordUsage(root, UsageAccountClaude, held, start); err != nil {
		t.Fatal(err)
	}

	// A lower percent and an earlier reset replace a reading seen a second ago.
	later := start.Add(time.Second)
	if err := ReplaceUsage(root, UsageAccountClaude, UsageReading{FiveHour: &UsageSample{12, fiveReset - 3600}}, later); err != nil {
		t.Fatal(err)
	}
	// A window without a reset time leaves the held one.
	if err := ReplaceUsage(root, UsageAccountClaude, UsageReading{Weekly: &UsageSample{3, 0}}, later.Add(time.Second)); err != nil {
		t.Fatal(err)
	}
	accounts, err := LoadUsageLimits(root)
	if err != nil {
		t.Fatal(err)
	}
	five, week := accounts[UsageAccountClaude].FiveHour, accounts[UsageAccountClaude].Weekly
	if five == nil || five.UsedPercent != 12 || five.ResetsAt.Unix() != fiveReset-3600 || !five.ObservedAt.Equal(later) {
		t.Fatalf("5-hour = %+v", five)
	}
	if week == nil || week.UsedPercent != 60 || !week.ObservedAt.Equal(start) {
		t.Fatalf("weekly = %+v, want the held one", week)
	}
}
