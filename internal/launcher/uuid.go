//go:build linux || darwin

package launcher

import (
	"crypto/rand"
	"encoding/hex"
)

// NewUUID makes a random version-4 UUID, the form Claude and Pi give their own
// sessions. It cannot fail: crypto/rand crashes the process instead.
func NewUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = b[6]&0x0f | 0x40 // version 4
	b[8] = b[8]&0x3f | 0x80 // RFC 4122 variant
	h := hex.EncodeToString(b[:])
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]
}
