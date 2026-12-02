//go:build linux || darwin

package piheadless

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestReadQueuedCards(t *testing.T) {
	t.Parallel()
	write := func(t *testing.T, dir, content string, mode os.FileMode) {
		t.Helper()
		if err := os.WriteFile(queuedCardsPath(dir), []byte(content), mode); err != nil {
			t.Fatal(err)
		}
	}
	tests := []struct {
		name    string
		setup   func(t *testing.T, dir string)
		want    []string
		wantErr bool
	}{
		{name: "no file is no cards", setup: func(*testing.T, string) {}},
		{
			name:  "cards in order, trimmed, blanks dropped",
			setup: func(t *testing.T, dir string) { write(t, dir, `{"messages":[" one ","","\n","two"]}`, 0o600) },
			want:  []string{"one", "two"},
		},
		{
			name:  "no messages key",
			setup: func(t *testing.T, dir string) { write(t, dir, `{}`, 0o600) },
		},
		{
			name:    "invalid JSON",
			setup:   func(t *testing.T, dir string) { write(t, dir, `{"messages":`, 0o600) },
			wantErr: true,
		},
		{
			name:    "not private",
			setup:   func(t *testing.T, dir string) { write(t, dir, `{"messages":["a"]}`, 0o644) },
			wantErr: true,
		},
		{
			name: "over the size bound",
			setup: func(t *testing.T, dir string) {
				write(t, dir, `{"messages":["`+strings.Repeat("a", maxQueuedCardsBytes)+`"]}`, 0o600)
			},
			wantErr: true,
		},
		{
			name: "a symlink is not followed",
			setup: func(t *testing.T, dir string) {
				target := filepath.Join(t.TempDir(), "elsewhere.json")
				if err := os.WriteFile(target, []byte(`{"messages":["a"]}`), 0o600); err != nil {
					t.Fatal(err)
				}
				if err := os.Symlink(target, queuedCardsPath(dir)); err != nil {
					t.Fatal(err)
				}
			},
			wantErr: true,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			tt.setup(t, dir)
			got, err := readQueuedCards(dir)
			if (err != nil) != tt.wantErr {
				t.Fatalf("err = %v, wantErr %v", err, tt.wantErr)
			}
			if !reflect.DeepEqual(got, tt.want) {
				t.Errorf("cards = %q, want %q", got, tt.want)
			}
		})
	}
}

func TestMergeQueued(t *testing.T) {
	t.Parallel()
	tests := []struct {
		name     string
		reported []string
		cards    []string
		want     []string
	}{
		{name: "nothing"},
		{name: "reported only", reported: []string{"a", "b"}, want: []string{"a", "b"}},
		{name: "cards only", cards: []string{"a", "b"}, want: []string{"a", "b"}},
		{name: "reported first, then cards", reported: []string{"a"}, cards: []string{"b"}, want: []string{"a", "b"}},
		{name: "a card Pi reported goes once", reported: []string{"a", "b"}, cards: []string{"b", "c"}, want: []string{"a", "b", "c"}},
		{name: "each reported text accounts for one card", reported: []string{"a"}, cards: []string{"a", "a"}, want: []string{"a", "a"}},
		{name: "two reports account for two cards", reported: []string{"a", "a"}, cards: []string{"a", "a", "a"}, want: []string{"a", "a", "a"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := mergeQueued(tt.reported, tt.cards); !reflect.DeepEqual(got, tt.want) {
				t.Errorf("mergeQueued(%q, %q) = %q, want %q", tt.reported, tt.cards, got, tt.want)
			}
		})
	}
}
