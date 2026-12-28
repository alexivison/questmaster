package pendingprompt

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"slices"
	"strings"
)

// Claude and the Pi extension read their JSON keys exactly, while encoding/json
// matches them without regard to case and keeps the last of a repeated key. So
// that a prompt shows what the harness will act on, what it shows is read here:
// keys exactly, and nothing from JSON whose keys could be read two ways.

// maxDepth bounds the nesting of a prompt's input, which indenting and decoding
// multiply.
const maxDepth = 64

var (
	errAmbiguous = errors.New("keys can be read two ways")
	errTooDeep   = errors.New("nested too deeply")
	errForm      = errors.New("unexpected form")
)

type object map[string]any

// decodeObject decodes a JSON object, refusing a repeated key at any depth.
func decodeObject(data []byte) (object, error) {
	d := json.NewDecoder(bytes.NewReader(data))
	v, err := decodeValue(d, 0)
	if err != nil {
		return nil, err
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, fmt.Errorf("%w: trailing data", errForm)
	}
	o, ok := v.(object)
	if !ok {
		return nil, fmt.Errorf("%w: not an object", errForm)
	}
	return o, nil
}

func decodeValue(d *json.Decoder, depth int) (any, error) {
	token, err := d.Token()
	if err != nil {
		return nil, err
	}
	delim, ok := token.(json.Delim)
	if !ok {
		return token, nil
	}
	if depth == maxDepth {
		return nil, errTooDeep
	}
	var v any
	if delim == '[' {
		list := []any{}
		for d.More() {
			item, err := decodeValue(d, depth+1)
			if err != nil {
				return nil, err
			}
			list = append(list, item)
		}
		v = list
	} else {
		o := object{}
		for d.More() {
			key, err := d.Token()
			if err != nil {
				return nil, err
			}
			name, ok := key.(string)
			if !ok {
				return nil, errForm
			}
			if _, seen := o[name]; seen {
				return nil, errAmbiguous
			}
			if o[name], err = decodeValue(d, depth+1); err != nil {
				return nil, err
			}
		}
		v = o
	}
	if _, err := d.Token(); err != nil {
		return nil, err
	}
	return v, nil
}

// field reads the key name of o as a T. A missing or null key is T's zero.
func field[T any](o object, name string) (T, error) {
	var zero T
	for key := range o {
		if key != name && strings.EqualFold(key, name) {
			return zero, errAmbiguous
		}
	}
	if o[name] == nil {
		return zero, nil
	}
	v, ok := o[name].(T)
	if !ok {
		return zero, fmt.Errorf("%w: %s", errForm, name)
	}
	return v, nil
}

// options reads a question's options.
func options(q object) ([]Option, error) {
	list, err := field[[]any](q, "options")
	if err != nil {
		return nil, err
	}
	out := []Option{}
	for _, item := range list {
		o, ok := item.(object)
		if !ok {
			return nil, errForm
		}
		label, labelErr := field[string](o, "label")
		description, descriptionErr := field[string](o, "description")
		if err := errors.Join(labelErr, descriptionErr); err != nil {
			return nil, err
		}
		out = append(out, Option{Label: label, Description: description})
	}
	return out, nil
}

// readFields reads the named keys of a JSON object, exactly. ambiguous reports
// that one of them is repeated or also written in another case.
func readFields(data []byte, names ...string) (fields map[string]json.RawMessage, ambiguous bool, err error) {
	d := json.NewDecoder(bytes.NewReader(data))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return nil, false, fmt.Errorf("%w: not an object", errForm)
	}
	fields = map[string]json.RawMessage{}
	for d.More() {
		key, err := d.Token()
		if err != nil {
			return nil, false, err
		}
		var value json.RawMessage
		if err := d.Decode(&value); err != nil {
			return nil, false, err
		}
		name, _ := key.(string)
		i := slices.IndexFunc(names, func(want string) bool { return strings.EqualFold(want, name) })
		if i < 0 {
			continue
		}
		if _, seen := fields[names[i]]; seen || name != names[i] {
			ambiguous = true
		}
		if name == names[i] {
			fields[name] = value
		}
	}
	if _, err := d.Token(); err != nil {
		return nil, false, err
	}
	if _, err := d.Token(); err != io.EOF {
		return nil, false, fmt.Errorf("%w: trailing data", errForm)
	}
	return fields, ambiguous, nil
}

// deeperThan reports whether data, valid JSON, nests deeper than maxDepth.
func deeperThan(data []byte) bool {
	depth, quoted := 0, false
	for i := 0; i < len(data); i++ {
		switch c := data[i]; {
		case quoted && c == '\\':
			i++
		case c == '"':
			quoted = !quoted
		case quoted:
		case c == '{' || c == '[':
			if depth++; depth > maxDepth {
				return true
			}
		case c == '}' || c == ']':
			depth--
		}
	}
	return false
}
