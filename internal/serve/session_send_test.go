//go:build linux || darwin

package serve

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"

	"github.com/alexivison/questmaster/internal/message"
)

type fakeSessionSender struct {
	sent  message.Sent
	err   error
	calls []string
}

func (f *fakeSessionSender) SendUser(_ context.Context, id, text string) (message.Sent, error) {
	f.calls = append(f.calls, id+"|"+text)
	return f.sent, f.err
}

func sessionSendRequest(data string) Request {
	return Request{ID: json.RawMessage(`"session-send"`), Method: "session.send", Data: json.RawMessage(data)}
}

func TestSessionSendReplyNamesWhatHappened(t *testing.T) {
	cases := []struct {
		name string
		sent message.Sent
		want string
	}{
		{"accepted", message.Sent{Delivery: message.DeliveryAccepted}, `{"session_id":"qm-demo","delivery":"accepted"}`},
		{"submitted", message.Sent{Delivery: message.DeliverySubmitted}, `{"session_id":"qm-demo","delivery":"submitted"}`},
		{"submitted but not confirmed", message.Sent{Delivery: message.DeliverySubmitted, Reason: "the screen could not be read"},
			`{"session_id":"qm-demo","delivery":"submitted","reason":"the screen could not be read"}`},
		{"typed but not sent", message.Sent{Reason: message.TypedNotSent}, `{"session_id":"qm-demo","delivery":"","reason":"` + message.TypedNotSent + `"}`},
		{"held with the screen's reason", message.Sent{Reason: "no input box is on the screen, so a dialog may be up"},
			`{"session_id":"qm-demo","delivery":"","reason":"no input box is on the screen, so a dialog may be up"}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			sender := &fakeSessionSender{sent: tc.sent}
			srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil), SessionSender: sender}
			resp := srv.HandleRequest(t.Context(), sessionSendRequest(`{"session_id":"qm-demo","text":"hello"}`))
			if resp.OK == nil || !*resp.OK {
				t.Fatalf("session.send: %s", resp.Error)
			}
			got, _ := json.Marshal(resp.Data)
			if string(got) != tc.want {
				t.Fatalf("reply = %s, want %s", got, tc.want)
			}
			if len(sender.calls) != 1 || sender.calls[0] != "qm-demo|hello" {
				t.Fatalf("sender calls = %q, want one with the text unchanged", sender.calls)
			}
		})
	}
}

func TestSessionSendRefusals(t *testing.T) {
	cases := []struct {
		name     string
		req      Request
		sendErr  error
		wantCode string
		wantErr  string
	}{
		{"unknown session", sessionSendRequest(`{"session_id":"qm-nobody","text":"hi"}`), nil, "session_not_found", "qm-nobody"},
		{"no data", Request{Method: "session.send"}, nil, "", "session_id is required"},
		{"no session", sessionSendRequest(`{"text":"hi"}`), nil, "", "session_id is required"},
		{"empty text", sessionSendRequest(`{"session_id":"qm-demo","text":""}`), nil, "", "text is required"},
		{"blank text", sessionSendRequest(`{"session_id":"qm-demo","text":" \n\t"}`), nil, "", "text is required"},
		{"text too long", sessionSendRequest(`{"session_id":"qm-demo","text":"` + strings.Repeat("猫", sessionSendMaxRunes+1) + `"}`), nil, "", "longer than"},
		{"send failed", sessionSendRequest(`{"session_id":"qm-demo","text":"hi"}`), errors.New("worker session \"qm-demo\" is not running"), "", "is not running"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			env := seedServeFixture(t)
			sender := &fakeSessionSender{err: tc.sendErr}
			srv := &Server{Snapshotter: testSnapshotter(env.store, env.tmuxClient, nil), SessionSender: sender}
			resp := srv.HandleRequest(t.Context(), tc.req)
			if resp.OK == nil || *resp.OK || resp.ErrorCode != tc.wantCode || !strings.Contains(resp.Error, tc.wantErr) {
				t.Fatalf("reply = ok %v code %q error %q, want an error with code %q containing %q", resp.OK, resp.ErrorCode, resp.Error, tc.wantCode, tc.wantErr)
			}
			if tc.sendErr == nil && len(sender.calls) != 0 {
				t.Fatalf("sender called for a refused request: %q", sender.calls)
			}
		})
	}
}
