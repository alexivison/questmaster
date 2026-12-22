//go:build linux || darwin

package message

import (
	"slices"
	"strings"
	"sync"
)

// fakeBox is the input box of a fake agent pane: it holds what a send typed or pasted
// until an Enter submits it.
type fakeBox struct {
	mu        sync.Mutex
	typed     string
	submitted []string
	// swallow is how many Enters do nothing; negative swallows them all.
	swallow int
	// after, when set, replaces the screen once a send has pressed Enter.
	after  string
	enters int
}

// see takes the tmux commands that type into the box.
func (b *fakeBox) see(args []string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if args[0] != "send-keys" {
		return
	}
	if i := slices.Index(args, "-l"); i >= 0 {
		b.typed += args[len(args)-1]
		return
	}
	if args[len(args)-1] != "Enter" {
		return
	}
	b.enters++
	if b.swallow != 0 {
		b.swallow--
		return
	}
	if b.typed != "" {
		b.submitted = append(b.submitted, b.typed)
	}
	b.typed = ""
}

// paste is see for a text loaded into a tmux buffer.
func (b *fakeBox) paste(text string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.typed += text
}

// draw returns idle, the screen of a harness at its empty input box, with the box
// holding what is typed.
func (b *fakeBox) draw(idle string) string {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.after != "" && b.enters > 0 {
		return b.after
	}
	if b.typed == "" {
		return idle
	}
	text := strings.ReplaceAll(b.typed, "\n", "\n  ")
	for _, empty := range []string{"❯ \n", "› \n"} {
		if strings.Contains(idle, empty) {
			return strings.Replace(idle, empty, strings.TrimSuffix(empty, "\n")+text+"\n", 1)
		}
	}
	return strings.Replace(idle, promptRule+"\n\n"+promptRule, promptRule+"\n"+text+"\n"+promptRule, 1)
}
