//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"errors"
	"testing"
	"testing/synctest"
	"time"

	"github.com/alexivison/questmaster/internal/state"
)

func usageRefreshRequest() Request {
	return Request{ID: json.RawMessage(`"usage-refresh"`), Method: "usage.refresh"}
}

func TestUsageRefreshStoresWhatClaudeReports(t *testing.T) {
	env := seedServeFixture(t)
	reset := time.Now().Add(time.Hour).Unix()
	held := state.UsageReading{
		FiveHour: &state.UsageSample{UsedPercent: 80, ResetsAt: reset},
		Weekly:   &state.UsageSample{UsedPercent: 50, ResetsAt: reset},
	}
	if err := state.RecordUsage(env.store.Root(), state.UsageAccountClaude, held, time.Now()); err != nil {
		t.Fatal(err)
	}
	var readErr error
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil)}
	srv.ReadUsage = func(_ context.Context, root string) (state.UsageReading, error) {
		if root != env.store.Root() {
			t.Fatalf("root = %q", root)
		}
		return state.UsageReading{FiveHour: &state.UsageSample{UsedPercent: 12, ResetsAt: reset}}, readErr
	}
	percents := func() (int, int) {
		accounts, err := state.LoadUsageLimits(env.store.Root())
		if err != nil {
			t.Fatal(err)
		}
		account := accounts[state.UsageAccountClaude]
		return account.FiveHour.UsedPercent, account.Weekly.UsedPercent
	}

	readErr = errors.New("claude did not answer in 15s")
	resp := srv.HandleRequest(t.Context(), usageRefreshRequest())
	if resp.OK == nil || *resp.OK || resp.Error != readErr.Error() {
		t.Fatalf("failed read = %+v", resp)
	}
	if five, week := percents(); five != 80 || week != 50 {
		t.Fatalf("after a failed read: %d, %d", five, week)
	}

	readErr = nil
	resp = srv.HandleRequest(t.Context(), usageRefreshRequest())
	got, _ := json.Marshal(resp.Data)
	if resp.OK == nil || !*resp.OK || string(got) != `{"account":"claude"}` {
		t.Fatalf("usage.refresh = %s, %s", got, resp.Error)
	}
	if five, week := percents(); five != 12 || week != 50 {
		t.Fatalf("after the read: %d, %d", five, week)
	}
}

func TestUsageRefreshRunsOneReadAtATime(t *testing.T) {
	env := seedServeFixture(t)
	snapshotter := testSnapshotter(env.store, env.tmuxClient, nil)
	synctest.Test(t, func(t *testing.T) {
		release := make(chan struct{})
		reads := 0
		srv := &Server{Snapshotter: snapshotter}
		srv.ReadUsage = func(context.Context, string) (state.UsageReading, error) {
			reads++
			<-release
			return state.UsageReading{}, errors.New("claude could not read the usage")
		}
		errs := make(chan error, 3)
		for range 3 {
			go func() {
				_, err := srv.mutateUsageRefresh(context.Background())
				errs <- err
			}()
		}
		synctest.Wait()
		if reads != 1 {
			t.Fatalf("reads = %d while one runs", reads)
		}
		close(release)
		for range 3 {
			if err := <-errs; err == nil || err.Error() != "claude could not read the usage" {
				t.Fatalf("error = %v, want the one read's", err)
			}
		}
		// The next request reads again.
		if _, err := srv.mutateUsageRefresh(context.Background()); err == nil || reads != 2 {
			t.Fatalf("reads = %d, error %v", reads, err)
		}
	})
}
