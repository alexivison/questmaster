//go:build linux || darwin

package state

import (
	"encoding/json"
	"maps"
	"testing"
)

// The manifest is the on-disk record of every session, so these tests pin the
// bytes written for it. A manifest without Extra is written in struct order, one
// with Extra with its keys sorted.

func TestManifest_MarshalJSON_TypedFieldBytes(t *testing.T) {
	t.Parallel()

	agent := AgentManifest{
		Name: "claude", Role: "agent", CLI: "/bin/claude", ResumeID: "r1", Window: 1,
		Model: "m", ReasoningEffort: "low", Chrome: true, Mode: ModeHeadless,
		ActualModel: "am", ActualReasoningEffort: "high", ActualModelName: "AM",
	}
	const agentJSON = `{"name":"claude","role":"agent","cli":"/bin/claude","resume_id":"r1","window":1,"model":"m","reasoning_effort":"low","chrome":true,"mode":"headless","actual_model":"am","actual_reasoning_effort":"high","actual_model_name":"AM"}`
	display := &DisplayMetadata{Color: "red", Class: "bard", ColorChangedAt: "t3"}
	const displayJSON = `{"class":"bard","color":"red","color_changed_at":"t3"}`

	tests := []struct {
		name string
		m    Manifest
		// want is written without Extra, wantExtra with one unknown key added.
		want      string
		wantExtra string
	}{
		{
			name:      "nothing set",
			m:         Manifest{},
			want:      `{"session_id":""}`,
			wantExtra: `{"session_id":"","zz":1}`,
		},
		{
			name:      "session_id",
			m:         Manifest{SessionID: "qm-1"},
			want:      `{"session_id":"qm-1"}`,
			wantExtra: `{"session_id":"qm-1","zz":1}`,
		},
		{
			name:      "tmux_server",
			m:         Manifest{TmuxServer: "questmaster"},
			want:      `{"session_id":"","tmux_server":"questmaster"}`,
			wantExtra: `{"session_id":"","tmux_server":"questmaster","zz":1}`,
		},
		{
			name:      "created_at",
			m:         Manifest{CreatedAt: "t1"},
			want:      `{"session_id":"","created_at":"t1"}`,
			wantExtra: `{"created_at":"t1","session_id":"","zz":1}`,
		},
		{
			name:      "updated_at",
			m:         Manifest{UpdatedAt: "t2"},
			want:      `{"session_id":"","updated_at":"t2"}`,
			wantExtra: `{"session_id":"","updated_at":"t2","zz":1}`,
		},
		{
			name:      "title",
			m:         Manifest{Title: "a <b> & c"},
			want:      `{"session_id":"","title":"a \u003cb\u003e \u0026 c"}`,
			wantExtra: `{"session_id":"","title":"a \u003cb\u003e \u0026 c","zz":1}`,
		},
		{
			name:      "cwd",
			m:         Manifest{Cwd: "/tmp/w"},
			want:      `{"session_id":"","cwd":"/tmp/w"}`,
			wantExtra: `{"cwd":"/tmp/w","session_id":"","zz":1}`,
		},
		{
			name:      "window_name",
			m:         Manifest{WindowName: "w"},
			want:      `{"session_id":"","window_name":"w"}`,
			wantExtra: `{"session_id":"","window_name":"w","zz":1}`,
		},
		{
			name:      "agents empty",
			m:         Manifest{Agents: []AgentManifest{}},
			want:      `{"session_id":""}`,
			wantExtra: `{"session_id":"","zz":1}`,
		},
		{
			name:      "agents zero entry",
			m:         Manifest{Agents: []AgentManifest{{}}},
			want:      `{"session_id":"","agents":[{"name":"","role":"","cli":"","window":0}]}`,
			wantExtra: `{"agents":[{"name":"","role":"","cli":"","window":0}],"session_id":"","zz":1}`,
		},
		{
			name:      "agents",
			m:         Manifest{Agents: []AgentManifest{agent}},
			want:      `{"session_id":"","agents":[` + agentJSON + `]}`,
			wantExtra: `{"agents":[` + agentJSON + `],"session_id":"","zz":1}`,
		},
		{
			name:      "agent_path",
			m:         Manifest{AgentPath: "/bin"},
			want:      `{"session_id":"","agent_path":"/bin"}`,
			wantExtra: `{"agent_path":"/bin","session_id":"","zz":1}`,
		},
		{
			name:      "agent_launch_id",
			m:         Manifest{AgentLaunchID: "l1"},
			want:      `{"session_id":"","agent_launch_id":"l1"}`,
			wantExtra: `{"agent_launch_id":"l1","session_id":"","zz":1}`,
		},
		{
			name:      "session_type",
			m:         Manifest{SessionType: "master"},
			want:      `{"session_id":"","session_type":"master"}`,
			wantExtra: `{"session_id":"","session_type":"master","zz":1}`,
		},
		{
			name:      "workers empty",
			m:         Manifest{Workers: []string{}},
			want:      `{"session_id":""}`,
			wantExtra: `{"session_id":"","zz":1}`,
		},
		{
			name:      "workers",
			m:         Manifest{Workers: []string{"qm-2", "qm-3"}},
			want:      `{"session_id":"","workers":["qm-2","qm-3"]}`,
			wantExtra: `{"session_id":"","workers":["qm-2","qm-3"],"zz":1}`,
		},
		{
			// The one place the two forms differ: only the sorted one drops it.
			name:      "display zero",
			m:         Manifest{Display: &DisplayMetadata{}},
			want:      `{"session_id":"","display":{}}`,
			wantExtra: `{"session_id":"","zz":1}`,
		},
		{
			name:      "display zero with an empty Extra",
			m:         Manifest{Display: &DisplayMetadata{Extra: map[string]json.RawMessage{}}},
			want:      `{"session_id":"","display":{}}`,
			wantExtra: `{"session_id":"","zz":1}`,
		},
		{
			name:      "display",
			m:         Manifest{Display: display},
			want:      `{"session_id":"","display":` + displayJSON + `}`,
			wantExtra: `{"display":` + displayJSON + `,"session_id":"","zz":1}`,
		},
		{
			name:      "display with only unknown keys",
			m:         Manifest{Display: &DisplayMetadata{Extra: map[string]json.RawMessage{"badge": json.RawMessage(`"x"`)}}},
			want:      `{"session_id":"","display":{"badge":"x"}}`,
			wantExtra: `{"display":{"badge":"x"},"session_id":"","zz":1}`,
		},
		{
			name:      "runtime_dir",
			m:         Manifest{RuntimeDir: "/tmp/r"},
			want:      `{"session_id":"","runtime_dir":"/tmp/r"}`,
			wantExtra: `{"runtime_dir":"/tmp/r","session_id":"","zz":1}`,
		},
		{
			name: "everything set",
			m: Manifest{
				SessionID: "qm-1", TmuxServer: "questmaster", CreatedAt: "t1", UpdatedAt: "t2",
				Title: "T", Cwd: "/tmp/w", WindowName: "w", Agents: []AgentManifest{agent, agent},
				AgentPath: "/bin", AgentLaunchID: "l1", SessionType: "master",
				Workers: []string{"qm-2"}, Display: display, RuntimeDir: "/tmp/r",
			},
			want:      `{"session_id":"qm-1","tmux_server":"questmaster","created_at":"t1","updated_at":"t2","title":"T","cwd":"/tmp/w","window_name":"w","agents":[` + agentJSON + `,` + agentJSON + `],"agent_path":"/bin","agent_launch_id":"l1","session_type":"master","workers":["qm-2"],"display":` + displayJSON + `,"runtime_dir":"/tmp/r"}`,
			wantExtra: `{"agent_launch_id":"l1","agent_path":"/bin","agents":[` + agentJSON + `,` + agentJSON + `],"created_at":"t1","cwd":"/tmp/w","display":` + displayJSON + `,"runtime_dir":"/tmp/r","session_id":"qm-1","session_type":"master","title":"T","tmux_server":"questmaster","updated_at":"t2","window_name":"w","workers":["qm-2"],"zz":1}`,
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			assertMarshals(t, tc.m, tc.want)

			m := tc.m
			m.Extra = maps.Clone(tc.m.Extra)
			if m.Extra == nil {
				m.Extra = map[string]json.RawMessage{}
			}
			assertMarshals(t, m, tc.want) // an empty Extra changes nothing
			m.Extra["zz"] = json.RawMessage(`1`)
			assertMarshals(t, m, tc.wantExtra)
		})
	}
}

func TestManifest_MarshalJSON_ExtraBytes(t *testing.T) {
	t.Parallel()

	tests := []struct {
		name  string
		m     Manifest
		extra map[string]string
		want  string
	}{
		{
			name:  "unknown keys sort among the typed ones",
			m:     Manifest{SessionID: "qm-1", Title: "T"},
			extra: map[string]string{"a": `true`, "parent_session": `"qm-0"`, "z": `{"b":2,"a":[1, 2]}`, "html": `"<&>"`},
			want:  `{"a":true,"html":"\u003c\u0026\u003e","parent_session":"qm-0","session_id":"qm-1","title":"T","z":{"b":2,"a":[1,2]}}`,
		},
		{
			name:  "a nil value is null",
			m:     Manifest{SessionID: "qm-1"},
			extra: map[string]string{"gone": ""},
			want:  `{"gone":null,"session_id":"qm-1"}`,
		},
		{
			name:  "a set typed field wins",
			m:     Manifest{SessionID: "qm-1", Title: "typed", Workers: []string{"qm-2"}, Display: &DisplayMetadata{Color: "red"}},
			extra: map[string]string{"session_id": `"x"`, "title": `"x"`, "workers": `"x"`, "display": `"x"`},
			want:  `{"display":{"color":"red"},"session_id":"qm-1","title":"typed","workers":["qm-2"]}`,
		},
		{
			name:  "an unset typed field is filled",
			m:     Manifest{Workers: []string{}},
			extra: map[string]string{"session_id": `"x"`, "title": `"x"`, "workers": `"x"`, "display": `"x"`},
			want:  `{"display":"x","session_id":"","title":"x","workers":"x"}`,
		},
		{
			name:  "a zero display is filled",
			m:     Manifest{SessionID: "qm-1", Display: &DisplayMetadata{}},
			extra: map[string]string{"display": `"x"`},
			want:  `{"display":"x","session_id":"qm-1"}`,
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			m := tc.m
			m.Extra = make(map[string]json.RawMessage, len(tc.extra))
			for key, value := range tc.extra {
				if value == "" {
					m.Extra[key] = nil
					continue
				}
				m.Extra[key] = json.RawMessage(value)
			}
			assertMarshals(t, m, tc.want)
		})
	}
}

// A manifest is read from and written to disk indented, unknown keys included.
func TestManifest_RoundTripBytesWithUnknownKeys(t *testing.T) {
	t.Parallel()

	input := `{
  "title": "T",
  "session_id": "qm-1",
  "nested": {
    "b": [1, 2],
    "a": null
  },
  "display": {"weight": 2, "color": "red"},
  "empty": null,
  "agents": [{"window": 1, "name": "claude", "role": "agent", "cli": "c", "later": true}],
  "parent_session": "qm-0"
}`
	want := `{
  "agents": [
    {
      "name": "claude",
      "role": "agent",
      "cli": "c",
      "window": 1
    }
  ],
  "display": {
    "color": "red",
    "weight": 2
  },
  "empty": null,
  "nested": {
    "b": [
      1,
      2
    ],
    "a": null
  },
  "parent_session": "qm-0",
  "session_id": "qm-1",
  "title": "T"
}`

	var m Manifest
	if err := json.Unmarshal([]byte(input), &m); err != nil {
		t.Fatalf("Unmarshal: %v", err)
	}
	got, err := json.MarshalIndent(m, "", "  ")
	if err != nil {
		t.Fatalf("Marshal: %v", err)
	}
	if string(got) != want {
		t.Fatalf("marshal mismatch:\n got: %s\nwant: %s", got, want)
	}
}

func assertMarshals(t *testing.T, m Manifest, want string) {
	t.Helper()
	got, err := json.Marshal(m)
	if err != nil {
		t.Fatalf("Marshal: %v", err)
	}
	if string(got) != want {
		t.Fatalf("marshal mismatch:\n got: %s\nwant: %s", got, want)
	}
}
