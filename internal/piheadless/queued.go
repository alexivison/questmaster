//go:build linux || darwin

package piheadless

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

const (
	// queuedCardsFile is where the Questmaster extension lists the cards it accepted
	// that have not started a turn yet. Pi's clear_queue reports only the text its
	// RPC steer and follow_up calls queued, not a card the extension sent with
	// sendMessage, so the extension keeps its own list for a jump to carry on.
	queuedCardsFile = "pi-queued.json"
	// maxQueuedCardsBytes bounds the file read; the extension holds its list to
	// 1 MiB of text.
	maxQueuedCardsBytes = 2 << 20
)

func queuedCardsPath(dir string) string { return filepath.Join(dir, queuedCardsFile) }

// readQueuedCards returns the text of the cards the extension still held when its
// file was last written, oldest first. A missing file is no cards. The file is the
// extension's: it must be a private regular file owned by this user.
func readQueuedCards(dir string) ([]string, error) {
	fd, err := syscall.Open(queuedCardsPath(dir), syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	file := os.NewFile(uintptr(fd), queuedCardsFile)
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0o077 != 0 || info.Size() > maxQueuedCardsBytes {
		return nil, fmt.Errorf("%s is not a private regular file of at most %d bytes", queuedCardsFile, maxQueuedCardsBytes)
	}
	if stat, ok := info.Sys().(*syscall.Stat_t); ok && int(stat.Uid) != os.Getuid() {
		return nil, fmt.Errorf("%s is not owned by this user", queuedCardsFile)
	}
	data, err := io.ReadAll(io.LimitReader(file, maxQueuedCardsBytes))
	if err != nil {
		return nil, err
	}
	var queued struct {
		Messages []string `json:"messages"`
	}
	if err := json.Unmarshal(data, &queued); err != nil {
		return nil, err
	}
	var texts []string
	for _, text := range queued.Messages {
		if text = strings.TrimSpace(text); text != "" {
			texts = append(texts, text)
		}
	}
	return texts, nil
}

// mergeQueued returns what clear_queue reported followed by the extension's cards
// it did not report, so a message is carried once even if Pi tracked it too. Texts
// match when equal after trimming; each reported text accounts for one card.
func mergeQueued(reported, cards []string) []string {
	unmatched := map[string]int{}
	for _, text := range reported {
		unmatched[text]++
	}
	merged := append([]string(nil), reported...)
	for _, card := range cards {
		if unmatched[card] > 0 {
			unmatched[card]--
			continue
		}
		merged = append(merged, card)
	}
	return merged
}
