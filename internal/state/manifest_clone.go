package state

import "encoding/json"

// Clone returns a copy of the manifest whose slices, Display and maps are its
// own: appending to or editing them never changes the original.
//
// The raw JSON values in Extra and Display.Extra are the exception: they are
// shared with the original, read-only, each capped at its length so an append
// reallocates. Replace a value (SetExtra, or assign a new RawMessage to the key);
// never write into its bytes in place.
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

// cloneRawMap copies the map but not the values: each value keeps pointing at
// the source bytes, capped at its length.
func cloneRawMap(src map[string]json.RawMessage) map[string]json.RawMessage {
	if src == nil {
		return nil
	}
	dst := make(map[string]json.RawMessage, len(src))
	for k, v := range src {
		dst[k] = v[:len(v):len(v)]
	}
	return dst
}
