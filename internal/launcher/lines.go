//go:build linux || darwin

package launcher

import (
	"bufio"
	"bytes"
	"errors"
)

// ReadBoundedLine returns the next line, or nil for one longer than limit, which
// is read through without being held.
func ReadBoundedLine(br *bufio.Reader, limit int) ([]byte, error) {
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

// JSONString returns the string value following key in raw JSON, up to its
// closing quote; "" when absent or escaped.
func JSONString(data []byte, key string) string {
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
