//go:build linux || darwin

package state

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"time"
)

// UsageLimitsFile is the basename of the plan usage readings under the state
// root: {"accounts": {"claude": {"five_hour": {...}, "weekly": {...}}}}.
const UsageLimitsFile = "usage-limits.json"

// UsageAccountClaude names the one account a reading is stored under. Every
// Claude session is taken to share it.
const UsageAccountClaude = "claude"

const (
	// usageResetJitter is how far apart two reset times of one window may be
	// and still name the same window.
	usageResetJitter = time.Minute
	// usageHeldMaxAge is the age past which a held reading gives way to a new
	// one of the same window, lower percent included.
	usageHeldMaxAge = 15 * time.Minute
	// usageRefreshEvery bounds the writes that only move observed_at.
	usageRefreshEvery = time.Minute
	// usageLockWait bounds the wait for another writer, so a reading never
	// holds up the status line that carries it.
	usageLockWait = 200 * time.Millisecond

	usageLimitsMaxBytes = 1 << 16
)

// UsageWindow is the latest reading of one quota window.
type UsageWindow struct {
	UsedPercent int       `json:"used_percent"`
	ResetsAt    time.Time `json:"resets_at"`
	ObservedAt  time.Time `json:"observed_at"`
}

// UsageAccount is one account's windows. A window no reading has carried is nil.
type UsageAccount struct {
	FiveHour *UsageWindow `json:"five_hour,omitempty"`
	Weekly   *UsageWindow `json:"weekly,omitempty"`
}

// UsageSample is one window as a harness reported it: the percent used (0-100)
// and the Unix second it resets.
type UsageSample struct {
	UsedPercent float64
	ResetsAt    int64
}

// UsageReading is what one report carried. A window it lacked is nil.
type UsageReading struct {
	FiveHour *UsageSample
	Weekly   *UsageSample
}

type usageLimitsFile struct {
	Accounts map[string]UsageAccount `json:"accounts"`
}

// LoadUsageLimits reads the stored readings by account. A missing file is no
// readings.
func LoadUsageLimits(root string) (map[string]UsageAccount, error) {
	f, err := os.Open(filepath.Join(root, UsageLimitsFile))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("read usage limits: %w", err)
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, usageLimitsMaxBytes))
	if err != nil {
		return nil, fmt.Errorf("read usage limits: %w", err)
	}
	var file usageLimitsFile
	if err := json.Unmarshal(data, &file); err != nil {
		return nil, fmt.Errorf("parse usage limits: %w", err)
	}
	return file.Accounts, nil
}

// RecordUsage merges a reading taken at now into the account's stored one and
// writes the file only if that changed it. Several sessions report one account,
// and an idle one can repeat old numbers, so each window merges by
// mergeUsageWindow. A damaged file is replaced: it holds nothing a later
// reading does not.
func RecordUsage(root, account string, reading UsageReading, now time.Time) error {
	return updateUsageAccount(root, account, func(held UsageAccount) (UsageAccount, bool) {
		return mergeUsageAccount(held, reading, now)
	})
}

// RenewUsage marks a reading a session reported earlier as seen again at now,
// for a harness that reports its figures only when they change. A window is
// renewed only while the stored one still holds the same figures, at most once
// every usageRefreshEvery: nothing is added, changed or brought back.
func RenewUsage(root, account string, reading UsageReading, now time.Time) error {
	return updateUsageAccount(root, account, func(held UsageAccount) (UsageAccount, bool) {
		fiveHour, fiveHourRenewed := renewUsageWindow(held.FiveHour, reading.FiveHour, now)
		weekly, weeklyRenewed := renewUsageWindow(held.Weekly, reading.Weekly, now)
		return UsageAccount{FiveHour: fiveHour, Weekly: weekly}, fiveHourRenewed || weeklyRenewed
	})
}

// ReplaceUsage stores a reading taken from the account itself at now. It is
// current, unlike what a session repeats, so each window it carries replaces the
// held one, a lower percent or an earlier reset included. A window it lacks, or
// one without a reset time, leaves the held one.
func ReplaceUsage(root, account string, reading UsageReading, now time.Time) error {
	return updateUsageAccount(root, account, func(held UsageAccount) (UsageAccount, bool) {
		fiveHour, weekly := reading.FiveHour.window(now), reading.Weekly.window(now)
		if fiveHour != nil {
			held.FiveHour = fiveHour
		}
		if weekly != nil {
			held.Weekly = weekly
		}
		return held, fiveHour != nil || weekly != nil
	})
}

// updateUsageAccount applies change to the account's stored reading and writes
// the file if change reports that it changed something.
func updateUsageAccount(root, account string, change func(UsageAccount) (UsageAccount, bool)) error {
	// Most reports change nothing; those take no lock.
	held, _ := LoadUsageLimits(root)
	if _, changed := change(held[account]); !changed {
		return nil
	}
	if err := EnsurePrivateStateRoot(root); err != nil {
		return fmt.Errorf("create state root: %w", err)
	}
	path := filepath.Join(root, UsageLimitsFile)
	ctx, cancel := context.WithTimeout(context.Background(), usageLockWait)
	defer cancel()
	return withFileLockContext(ctx, path+".lock", func() error {
		accounts, _ := LoadUsageLimits(root)
		next, changed := change(accounts[account])
		if !changed {
			return nil
		}
		if accounts == nil {
			accounts = map[string]UsageAccount{}
		}
		accounts[account] = next
		data, err := json.MarshalIndent(usageLimitsFile{Accounts: accounts}, "", "  ")
		if err != nil {
			return fmt.Errorf("marshal usage limits: %w", err)
		}
		return writeFileAtomically(path, append(data, '\n'))
	})
}

func mergeUsageAccount(held UsageAccount, reading UsageReading, now time.Time) (UsageAccount, bool) {
	fiveHour, fiveHourChanged := mergeUsageWindow(held.FiveHour, reading.FiveHour, now)
	weekly, weeklyChanged := mergeUsageWindow(held.Weekly, reading.Weekly, now)
	return UsageAccount{FiveHour: fiveHour, Weekly: weekly}, fiveHourChanged || weeklyChanged
}

// mergeUsageWindow keeps a window's held reading or takes the new one:
//   - a later reset is a new window and wins; an earlier one is old news;
//   - within one window the higher percent wins, and a lower one does not
//     count as seeing the held reading again;
//   - a held reading over usageHeldMaxAge old gives way to any new one.
func mergeUsageWindow(held *UsageWindow, sample *UsageSample, now time.Time) (*UsageWindow, bool) {
	next := sample.window(now)
	if next == nil {
		return held, false
	}
	if held == nil {
		return next, true
	}
	switch later := next.ResetsAt.Sub(held.ResetsAt); {
	case later > usageResetJitter:
		return next, true
	case later < -usageResetJitter:
		return held, false
	}
	age := now.Sub(held.ObservedAt)
	switch {
	case age > usageHeldMaxAge || next.UsedPercent > held.UsedPercent:
		return next, true
	}
	return renewUsageWindow(held, sample, now)
}

// renewUsageWindow moves a held window's observed_at to now when the sample
// repeats its figures.
func renewUsageWindow(held *UsageWindow, sample *UsageSample, now time.Time) (*UsageWindow, bool) {
	next := sample.window(now)
	if held == nil || next == nil || next.UsedPercent != held.UsedPercent ||
		next.ResetsAt.Sub(held.ResetsAt).Abs() > usageResetJitter || now.Sub(held.ObservedAt) < usageRefreshEvery {
		return held, false
	}
	renewed := *held
	renewed.ObservedAt = now.UTC()
	return &renewed, true
}

// window is the sample as a reading taken at now, or nil without a reset time.
func (s *UsageSample) window(now time.Time) *UsageWindow {
	if s == nil || s.ResetsAt <= 0 {
		return nil
	}
	return &UsageWindow{
		UsedPercent: int(math.Round(min(max(s.UsedPercent, 0), 100))),
		ResetsAt:    time.Unix(s.ResetsAt, 0).UTC(),
		ObservedAt:  now.UTC(),
	}
}
