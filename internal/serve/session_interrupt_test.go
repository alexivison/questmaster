//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/interrupt"
)

type fakeSessionInterrupter struct {
	results []interrupt.Result
	err     error
	calls   []string
}

func (f *fakeSessionInterrupter) Interrupt(_ context.Context, id string, includeWorkers bool) ([]interrupt.Result, error) {
	f.calls = append(f.calls, fmt.Sprintf("%s|%t", id, includeWorkers))
	return f.results, f.err
}

func sessionInterruptRequest(data string) Request {
	return Request{ID: json.RawMessage(`"session-interrupt"`), Method: "session.interrupt", Data: json.RawMessage(data)}
}

func TestSessionInterruptReply(t *testing.T) {
	env := seedServeFixture(t)
	fake := &fakeSessionInterrupter{results: []interrupt.Result{
		{SessionID: "qm-demo", Outcome: "interrupted"},
		{SessionID: "qm-other", Outcome: "refused", Reason: "It is waiting on a question."},
	}}
	srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil), SessionInterrupter: fake}
	resp := srv.HandleRequest(t.Context(), sessionInterruptRequest(`{"session_id":"qm-demo","include_workers":true}`))
	if resp.OK == nil || !*resp.OK {
		t.Fatalf("session.interrupt: %s", resp.Error)
	}
	got, _ := json.Marshal(resp.Data)
	want := `{"session_id":"qm-demo","results":[{"session_id":"qm-demo","outcome":"interrupted"},` +
		`{"session_id":"qm-other","outcome":"refused","reason":"It is waiting on a question."}]}`
	if string(got) != want {
		t.Fatalf("reply = %s, want %s", got, want)
	}
	if len(fake.calls) != 1 || fake.calls[0] != "qm-demo|true" {
		t.Fatalf("calls = %q, want include_workers passed on", fake.calls)
	}
}

func TestSessionInterruptRefusals(t *testing.T) {
	cases := []struct {
		name     string
		data     string
		err      error
		wantCode string
		wantErr  string
	}{
		{"no session", `{}`, nil, "", "session_id is required"},
		{"unknown session", `{"session_id":"qm-nobody"}`, fmt.Errorf("read: %w", fs.ErrNotExist), "session_not_found", "qm-nobody"},
		{"shell", `{"session_id":"qm-demo"}`, errors.New("it runs no agent"), "", "it runs no agent"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil), SessionInterrupter: &fakeSessionInterrupter{err: tc.err}}
			resp := srv.HandleRequest(t.Context(), sessionInterruptRequest(tc.data))
			if resp.OK == nil || *resp.OK || resp.ErrorCode != tc.wantCode || !strings.Contains(resp.Error, tc.wantErr) {
				t.Fatalf("reply = ok %v code %q error %q, want code %q containing %q", resp.OK, resp.ErrorCode, resp.Error, tc.wantCode, tc.wantErr)
			}
		})
	}
}
