//go:build linux || darwin

package state

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestReadPruneSettings(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name    string
		content *string // nil: no file
		want    PruneSettings
		wantErr bool
	}{
		{name: "missing file", want: PruneSettings{Enabled: true, Days: 30}},
		{name: "empty object", content: ptr(`{}`), want: PruneSettings{Enabled: true, Days: 30}},
		{name: "missing days", content: ptr(`{"enabled": false}`), want: PruneSettings{Enabled: false, Days: 30}},
		{name: "missing enabled", content: ptr(`{"days": 3}`), want: PruneSettings{Enabled: true, Days: 3}},
		{name: "both", content: ptr(`{"enabled": false, "days": 90}`), want: PruneSettings{Enabled: false, Days: 90}},
		{name: "not json", content: ptr(`{`), want: PruneSettings{Enabled: true, Days: 30}, wantErr: true},
		{name: "zero days", content: ptr(`{"enabled": false, "days": 0}`), want: PruneSettings{Enabled: true, Days: 30}, wantErr: true},
		{name: "negative days", content: ptr(`{"days": -2}`), want: PruneSettings{Enabled: true, Days: 30}, wantErr: true},
		{name: "oversized", content: ptr(`{"x": "` + strings.Repeat("a", pruneSettingsLimit) + `"}`), want: PruneSettings{Enabled: true, Days: 30}, wantErr: true},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			root := t.TempDir()
			if tt.content != nil {
				if err := os.WriteFile(filepath.Join(root, PruneSettingsFile), []byte(*tt.content), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			got, err := ReadPruneSettings(root)
			if (err != nil) != tt.wantErr || got != tt.want {
				t.Fatalf("ReadPruneSettings = %+v, %v; want %+v, error %v", got, err, tt.want, tt.wantErr)
			}
		})
	}
}

func TestUpdatePruneSettings(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	got, err := UpdatePruneSettings(root, func(s *PruneSettings) { s.Days = 5 })
	if err != nil || got != (PruneSettings{Enabled: true, Days: 5}) {
		t.Fatalf("first update = %+v, %v", got, err)
	}
	got, err = UpdatePruneSettings(root, func(s *PruneSettings) { s.Enabled = false })
	if err != nil || got != (PruneSettings{Enabled: false, Days: 5}) {
		t.Fatalf("second update = %+v, %v", got, err)
	}
	if read, err := ReadPruneSettings(root); err != nil || read != got {
		t.Fatalf("read back = %+v, %v; want %+v", read, err, got)
	}
	if _, err := UpdatePruneSettings(root, func(s *PruneSettings) { s.Days = 0 }); err == nil {
		t.Fatal("days 0 was accepted")
	}
}

func TestUpdatePruneSettingsKeepsAnUnparsableFile(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	path := filepath.Join(root, PruneSettingsFile)
	if err := os.WriteFile(path, []byte(`{"enabled": fals`), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := UpdatePruneSettings(root, func(s *PruneSettings) { s.Days = 5 }); err == nil {
		t.Fatal("update replaced an unparsable file")
	}
	if data, _ := os.ReadFile(path); string(data) != `{"enabled": fals` {
		t.Fatalf("file changed: %q", data)
	}
}
