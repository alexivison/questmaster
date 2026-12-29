package prstatus

import (
	"context"
	"errors"
	"slices"
	"testing"
	"time"
)

func TestJobHealthFollowsPolls(t *testing.T) {
	t.Parallel()
	j, store, now, live := jobFixture(t)
	jobWatch(t, store, "qm-live", "owner/repo#1")
	if got := j.Health(); len(got) != 0 {
		t.Fatalf("health before a poll = %+v", got)
	}
	step := func() {
		t.Helper()
		if err := j.step(context.Background()); err != nil {
			t.Fatal(err)
		}
	}
	expect := func(when string, want ...HostHealth) {
		t.Helper()
		if got := j.Health(); !slices.Equal(got, want) {
			t.Fatalf("health %s = %+v, want %+v", when, got, want)
		}
	}
	calls := []string{}
	// An old PR with nothing new, so the poll needs no detail request.
	jobGH(t, j, &calls, map[string]string{"github.com": "OPEN"}, map[string]time.Time{"github.com": now.Add(-time.Hour)})
	working := j.RunGH
	step()
	good := now.Unix()
	expect("after a good poll", HostHealth{Host: "github.com", LastSuccessUnix: good})

	const message = "tls: failed to verify certificate"
	j.RunGH = func(context.Context, string, string) ([]byte, []byte, error) {
		return nil, []byte(message), errors.New("exit status 1")
	}
	*now = now.Add(2 * time.Minute)
	step()
	got := j.Health()
	if len(got) != 1 || got[0].Error != message || got[0].LastSuccessUnix != good || got[0].RetryUnix <= now.Unix() {
		t.Fatalf("health after a failed poll = %+v, want the error, the earlier success and a later retry", got)
	}
	failed := got[0]
	step() // inside the backoff nothing is fetched, and the failure stays
	expect("inside the backoff", failed)

	j.RunGH = working
	*now = now.Add(10 * time.Minute)
	step()
	expect("after recovery", HostHealth{Host: "github.com", LastSuccessUnix: now.Unix()})

	(*live)["qm-live"] = false
	j.TmuxRouter.Invalidate()
	step()
	expect("with no live watch")
}
