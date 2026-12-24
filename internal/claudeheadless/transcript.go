//go:build linux || darwin

package claudeheadless

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Bounds on reading a conversation's transcript to find a user turn: how much of
// the file is read, and the longest line held to decode it.
const (
	maxTranscriptScanBytes = 32 << 20
	maxTranscriptLineBytes = 2 << 20
)

// carryOnPrompt is the first prompt of a TUI that a jump started in the middle of
// a turn: the switch interrupted the work, and the TUI would otherwise sit at
// "Interrupted" until somebody typed. It says what happened and what to do, in the
// worker's own terms and with no sender tag, so it does not read as a message
// from the master. Messages that were queued behind the interrupted turn are in
// the conversation as interrupted user turns (qm send writes to Claude's own
// socket, so the launcher never holds their text and cannot repeat it).
const carryOnPrompt = "Your last turn was interrupted because this session switched to an interactive terminal. " +
	"Continue the task you were working on, and also answer any messages that arrived while you were working: " +
	"they appear above in your conversation as interrupted user turns."

// configDir is where Claude keeps its conversations: CLAUDE_CONFIG_DIR, else
// ~/.claude, read from the child's environment (nil means the launcher's own).
func configDir(env []string) string {
	if env == nil {
		env = os.Environ()
	}
	for i := len(env) - 1; i >= 0; i-- {
		if v, ok := strings.CutPrefix(env[i], "CLAUDE_CONFIG_DIR="); ok && v != "" {
			return v
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return filepath.Join(home, ".claude")
}

// findTranscript is TranscriptIn under the config directory of the child's
// environment.
func findTranscript(env []string, id string) string {
	return TranscriptIn(configDir(env), id)
}

// TranscriptIn returns the transcript of conversation id under Claude's config
// directory dir, <dir>/projects/<project>/<id>.jsonl, or "" when there is none.
// Claude names the project directory after the working directory by a rule that
// has changed before, and a conversation ID is unique, so the ID is looked for in
// every one.
func TranscriptIn(dir, id string) string {
	if dir == "" || id == "" {
		return ""
	}
	matches, err := filepath.Glob(filepath.Join(dir, "projects", "*", id+".jsonl"))
	if err != nil || len(matches) == 0 {
		return ""
	}
	return matches[0]
}

// transcriptMark is where a conversation's transcript stood before this launcher
// ran Claude in it, so a prompt is looked for only in what the launch wrote: a
// resumed conversation may already hold the same words.
type transcriptMark struct {
	path string
	size int64
}

// markTranscript records the size of conversation id's transcript as it is now.
func markTranscript(env []string, id string) transcriptMark {
	path := findTranscript(env, id)
	if path == "" {
		return transcriptMark{}
	}
	info, err := os.Stat(path)
	if err != nil {
		return transcriptMark{}
	}
	return transcriptMark{path: path, size: info.Size()}
}

// promptRecorded reports whether the conversation's transcript holds a user turn
// whose text is prompt, written since mark. Claude writes the first user turn only
// once it starts on it: a jump that lands while the session is still starting
// leaves the prompt in a queue-operation entry and an "[Request interrupted by
// user]" turn in its place, and a TUI that resumes that conversation has no
// assignment. A transcript that cannot be found or read says the prompt is not
// there, so the TUI is given it again: a repeated assignment costs less than a
// lost one.
func promptRecorded(env []string, id, prompt string, mark transcriptMark) bool {
	path := findTranscript(env, id)
	if path == "" {
		return false
	}
	file, err := os.Open(path)
	if err != nil {
		return false
	}
	defer file.Close()
	if path == mark.path && mark.size > 0 {
		if info, err := file.Stat(); err == nil && info.Size() >= mark.size {
			if _, err := file.Seek(mark.size, io.SeekStart); err != nil {
				return false
			}
		}
	}
	want := strings.TrimSpace(prompt)
	br := bufio.NewReaderSize(io.LimitReader(file, maxTranscriptScanBytes), readBuffer)
	for {
		line, err := readBoundedLine(br, maxTranscriptLineBytes)
		if len(line) > 0 && bytes.Contains(line, []byte(`"type":"user"`)) && userTurnText(line) == want {
			return true
		}
		if err != nil {
			return false
		}
	}
}

// userTurnText is the trimmed text of a transcript line that is a user turn: the
// message's content is a string, or a list of blocks whose text is joined. Any
// other line gives "".
func userTurnText(line []byte) string {
	var entry struct {
		Type    string `json:"type"`
		Message struct {
			Role    string          `json:"role"`
			Content json.RawMessage `json:"content"`
		} `json:"message"`
	}
	if err := json.Unmarshal(line, &entry); err != nil || entry.Type != "user" || entry.Message.Role != "user" {
		return ""
	}
	var text string
	if err := json.Unmarshal(entry.Message.Content, &text); err == nil {
		return strings.TrimSpace(text)
	}
	var blocks []struct {
		Type string `json:"type"`
		Text string `json:"text"`
	}
	if err := json.Unmarshal(entry.Message.Content, &blocks); err != nil {
		return ""
	}
	var b strings.Builder
	for _, block := range blocks {
		if block.Type == "text" {
			b.WriteString(block.Text)
		}
	}
	return strings.TrimSpace(b.String())
}

// readBoundedLine returns the next line, or nil for one longer than limit, which
// is read through without being held.
func readBoundedLine(br *bufio.Reader, limit int) ([]byte, error) {
	var line []byte
	over := false
	for {
		frag, err := br.ReadSlice('\n')
		if !over {
			if len(line)+len(frag) > limit {
				over, line = true, nil
			} else {
				line = append(line, frag...)
			}
		}
		if errors.Is(err, bufio.ErrBufferFull) {
			continue
		}
		if over {
			return nil, err
		}
		return line, err
	}
}
