//go:build linux || darwin

package claudeheadless

import (
	"reflect"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/state"
)

// The line a headless claude 2.1.357 wrote, with invented numbers and the
// fields the launcher ignores cut down.
const rateLimitLine = `{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","rateLimitType":"five_hour","unifiedWindows":{"five_hour":{"utilization":0.25,"resetsAt":4102444800,"status":"allowed"},"seven_day":{"utilization":0.5,"resetsAt":4102448400,"status":"allowed"}}},"session_id":"s"}`

func TestRateLimitEventIsRecorded(t *testing.T) {
	t.Parallel()

	for name, tc := range map[string]struct {
		line string
		want []state.UsageReading
	}{
		"both windows": {rateLimitLine, []state.UsageReading{{
			FiveHour: &state.UsageSample{UsedPercent: 25, ResetsAt: 4102444800},
			Weekly:   &state.UsageSample{UsedPercent: 50, ResetsAt: 4102448400},
		}}},
		"no windows":            {`{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}`, []state.UsageReading{{}}},
		"window without a time": {`{"type":"rate_limit_event","rate_limit_info":{"unifiedWindows":{"five_hour":{"utilization":0.5}}}}`, []state.UsageReading{{}}},
		"another shape":         {`{"type":"rate_limit_event","rate_limit_info":"later"}`, nil},
	} {
		r, _ := newEventRun(t)
		var got []state.UsageReading
		r.opts.RecordUsage = func(reading state.UsageReading) error {
			got = append(got, reading)
			return nil
		}
		r.readEvents(strings.NewReader(tc.line + "\n"))
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("%s: recorded %+v, want %+v", name, got, tc.want)
		}
	}
}

func TestASuccessfulTurnRenewsTheLastReportedQuota(t *testing.T) {
	t.Parallel()

	last := state.UsageReading{
		FiveHour: &state.UsageSample{UsedPercent: 25, ResetsAt: 4102444800},
		Weekly:   &state.UsageSample{UsedPercent: 50, ResetsAt: 4102448400},
	}
	noWindows := `{"type":"rate_limit_event","rate_limit_info":{"status":"allowed"}}`
	for name, tc := range map[string]struct {
		lines []string
		want  []state.UsageReading
	}{
		"each turn after a report": {[]string{rateLimitLine, resultSuccess, noWindows, resultSuccess}, []state.UsageReading{last, last}},
		"a failed turn":            {[]string{rateLimitLine, resultAPIError}, nil},
		"nothing reported yet":     {[]string{resultSuccess, noWindows, resultSuccess}, nil},
	} {
		r, rec := newEventRun(t)
		r.opts.RecordUsage = func(state.UsageReading) error { return nil }
		var renewed []state.UsageReading
		r.opts.RenewUsage = func(reading state.UsageReading) error {
			renewed = append(renewed, reading)
			return nil
		}
		for _, line := range tc.lines {
			r.readEvents(strings.NewReader(strings.TrimSpace(line) + "\n"))
		}
		if !reflect.DeepEqual(renewed, tc.want) {
			t.Errorf("%s: renewed %d readings, want %d", name, len(renewed), len(tc.want))
		}
		if name == "a failed turn" {
			<-rec.wake // the failure is recorded off the reader
		}
	}
}
