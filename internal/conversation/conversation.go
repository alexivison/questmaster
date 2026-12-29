// Package conversation decides which prompts an agent receives are the user's own
// words. The Battle Report's chat shows a master's conversation with the user: what the
// user typed in its TUI or sent from the app, and the agent's final reply of each turn.
// Questmaster also types into an agent as a user turn (worker reports and alerts, peer
// messages, PR alerts, pointers to message files), and a harness injects some prompts of
// its own; none of those are the user's.
//
// Classify is the one place that tells them apart. Each generator's package tests
// assert its output classifies as Automated, so a new format cannot slip past unnoticed.
package conversation

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// Kind is what a prompt is.
type Kind int

const (
	// Automated is a prompt Questmaster or the harness wrote: not shown.
	Automated Kind = iota
	// User is the user's own text, as typed or sent.
	User
	// UserFile is the user's text kept in a file the prompt points at (UserPointer);
	// Classification.Path names it and ReadPointerFile reads it.
	UserFile
)

// Classification is the result of Classify.
type Classification struct {
	Kind Kind
	// Path is the message file of a UserFile prompt.
	Path string
}

// tagged matches the routing and alert tags Questmaster puts at the head of text it types
// into an agent: [FROM:id], [MASTER:id], [WORKER:id], [WORKER BLOCKED:id],
// [WORKER INACTIVE:id], [WORKER SILENT:id], [WORKER STOPPED:id], [PR owner/repo#N]
// and [PR activity].
var tagged = regexp.MustCompile(`^\[(?:FROM|MASTER|WORKER|PR)\b[^\]\n]*\]`)

// automatedPrefixes start the pointers a relay file's message is replaced with when it is
// too long to type (peer messages, worker reports, a master's instructions), and the prompt
// a TUI gets when a jump to it cut a turn short.
var automatedPrefixes = []string{
	"Your last turn was interrupted because this session switched to an interactive terminal. ",
	"Message available at ",
	"Worker report available at ",
	"Read and follow the instructions in ",
}

// userPointer matches UserPointer's text: the user's own long or multi-line message, kept
// in a relay file when it is typed into a Codex or Pi TUI.
var userPointer = regexp.MustCompile(`^My message is in (/.+?)\. Read it and act on it\.$`)

// relayFilePattern is the base name of a relay file (message.writeRelayFile).
const relayFilePattern = "qm-relay-*.md"

// maxPointerFileBytes bounds a message file read. The app caps a send at 32,000 runes.
const maxPointerFileBytes = 256 << 10

// UserPointer is what is typed in place of the user's message when it is too long or has
// line breaks: it points at the file that holds the message.
func UserPointer(path string) string {
	return "My message is in " + path + ". Read it and act on it."
}

// IsTaskNotification reports whether Claude fired the prompt for a finished background
// task, not for anything the user typed.
func IsTaskNotification(prompt string) bool {
	return strings.HasPrefix(strings.TrimSpace(prompt), "<task-notification>")
}

// IsCrossSessionMessage reports whether Claude fired the prompt for a message another
// session sent (Questmaster's `send`, a worker report, an alert): Claude Code wraps its text
// in a <cross-session-message from-name="…"> tag, whatever the sender. It is never what the
// user typed, with or without a Questmaster tag inside.
func IsCrossSessionMessage(prompt string) bool {
	rest, ok := strings.CutPrefix(strings.TrimSpace(prompt), "<cross-session-message")
	return ok && (rest == "" || rest[0] == ' ' || rest[0] == '>')
}

// Classify says whether prompt, a user turn an agent received, is the user's. A paste
// wrapper (UnwrapPaste) is looked through, so a Questmaster tag inside one still reads as
// automated; a cross-session message is automated whatever it holds.
func Classify(prompt string) Classification {
	if IsCrossSessionMessage(prompt) {
		return Classification{Kind: Automated}
	}
	text := strings.TrimSpace(UnwrapPaste(prompt))
	if text == "" || IsTaskNotification(text) || tagged.MatchString(text) {
		return Classification{Kind: Automated}
	}
	for _, prefix := range automatedPrefixes {
		if strings.HasPrefix(text, prefix) {
			return Classification{Kind: Automated}
		}
	}
	if m := userPointer.FindStringSubmatch(text); m != nil {
		if ok, _ := filepath.Match(relayFilePattern, filepath.Base(m[1])); ok && filepath.IsAbs(m[1]) {
			return Classification{Kind: UserFile, Path: m[1]}
		}
		return Classification{Kind: Automated}
	}
	if strings.HasPrefix(text, "My message is in ") && strings.HasSuffix(text, "Read it and act on it.") {
		return Classification{Kind: Automated} // a pointer to a file that cannot be read
	}
	return Classification{Kind: User}
}

// ReadPointerFile reads the message a UserFile prompt points at. It reads only a regular
// file (never a link) named like a relay file, and at most maxPointerFileBytes of it.
func ReadPointerFile(path string) (string, error) {
	if ok, _ := filepath.Match(relayFilePattern, filepath.Base(path)); !ok || !filepath.IsAbs(path) {
		return "", fmt.Errorf("not a message file: %q", path)
	}
	info, err := os.Lstat(path)
	if err != nil {
		return "", err
	}
	if !info.Mode().IsRegular() {
		return "", errors.New("message file is not a regular file")
	}
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxPointerFileBytes))
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(data)), nil
}
