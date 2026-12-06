package state

import "encoding/json"

// Clone returns a copy of the manifest that shares no mutable memory with it:
// editing the copy's slices, Display, or Extra map (and the bytes of its raw
// values) never changes the original.
func (m Manifest) Clone() Manifest {
	c := m
	c.Agents = cloneSlice(m.Agents) // AgentManifest holds only values
	c.Workers = cloneSlice(m.Workers)
	if m.Display != nil {
		d := *m.Display
		d.Extra = cloneRawMap(m.Display.Extra)
		c.Display = &d
	}
	c.Extra = cloneRawMap(m.Extra)
	return c
}

func cloneSlice[T any](s []T) []T {
	if s == nil {
		return nil
	}
	return append(make([]T, 0, len(s)), s...)
}

// cloneRawMap copies a map of raw JSON values. The values share one backing
// array, each capped at its own length so an append cannot reach a neighbour.
func cloneRawMap(src map[string]json.RawMessage) map[string]json.RawMessage {
	if src == nil {
		return nil
	}
	total := 0
	for _, v := range src {
		total += len(v)
	}
	buf := make([]byte, 0, total)
	dst := make(map[string]json.RawMessage, len(src))
	for k, v := range src {
		if v == nil {
			dst[k] = nil
			continue
		}
		start := len(buf)
		buf = append(buf, v...)
		dst[k] = buf[start:len(buf):len(buf)]
	}
	return dst
}
