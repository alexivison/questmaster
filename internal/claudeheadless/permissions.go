//go:build linux || darwin

package claudeheadless

import (
	"bytes"
	"encoding/json"
)

// Permission requests. With --permission-prompt-tool stdio, Claude writes
//
//	{"type":"control_request","request_id":"R","request":{"subtype":"can_use_tool",
//	 "tool_name":"...","input":{...},"tool_use_id":"..."}}
//
// before a tool that needs a person, and waits for the launcher's
//
//	{"type":"control_response","response":{"subtype":"success","request_id":"R",
//	 "response":{"behavior":"allow"}}}
//
// (checked against claude 2.1.334). Allow with no updatedInput runs the tool with
// its own input, as a worker running with --permission-mode bypassPermissions
// would anyway, so every request is allowed without being held. AskUserQuestion
// never arrives: headlessFlags disallows it, because a worker asks its master
// through questmaster send, and there is nobody to read the dialog.

const toolAskUserQuestion = "AskUserQuestion"

type controlRequest struct {
	RequestID string `json:"request_id"`
}

// handleRequest allows the tool a permission request names.
func (r *run) handleRequest(line []byte) {
	var req controlRequest
	if err := json.Unmarshal(bytes.TrimSpace(line), &req); err != nil || req.RequestID == "" {
		r.logf("decode permission request: %v", err)
		return
	}
	r.allow(req.RequestID)
}

// handleOversizeRequest allows a request too large to read: only its ID is
// taken from the head.
func (r *run) handleOversizeRequest(head []byte) {
	id := jsonString(head, `"request_id":"`)
	if id == "" {
		r.logf("permission request over %d bytes has no readable request_id", maxRequestBytes)
		return
	}
	r.allow(id)
}

// jsonString returns the string value following key in raw JSON, up to its
// closing quote; "" when absent or escaped.
func jsonString(data []byte, key string) string {
	i := bytes.Index(data, []byte(key))
	if i < 0 {
		return ""
	}
	rest := data[i+len(key):]
	end := bytes.IndexByte(rest, '"')
	if end < 0 || bytes.IndexByte(rest[:end], '\\') >= 0 {
		return ""
	}
	return string(rest[:end])
}

// allow writes the decision that lets the request's tool run. It runs on its
// own goroutine: this is called from the reader, and a blocked stdin write there
// would stop the reading that lets Claude finish its own stdout write.
func (r *run) allow(requestID string) {
	line, err := json.Marshal(map[string]any{
		"type": "control_response",
		"response": map[string]any{
			"subtype": "success", "request_id": requestID,
			"response": map[string]any{"behavior": "allow"},
		},
	})
	if err != nil {
		r.logf("encode permission response: %v", err)
		return
	}
	go func() {
		if err := r.send(append(line, '\n')); err != nil {
			r.logf("answer permission request %s: %v", requestID, err)
		}
	}()
}
