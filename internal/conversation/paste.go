package conversation

import "strings"

const (
	pasteOpenPrefix = `<pasted_content id="`
	// maxPasteIDLen bounds an id: Claude Code's are a few characters.
	maxPasteIDLen = 64
)

// UnwrapPaste replaces each <pasted_content id="X">…</pasted_content id="X"> pair, the wrapper
// Claude Code puts around a bracketed paste in the prompt its UserPromptSubmit hook receives,
// with the text inside, trimmed of the line breaks the wrapper adds. Text beside a wrapper
// (the user typed some around the paste) stays. The closing tag repeats the opening tag's id:
// an opening tag with no matching closing tag, a closing tag with no opening one, and a
// malformed tag are left as they are.
func UnwrapPaste(text string) string {
	if !strings.Contains(text, pasteOpenPrefix) {
		return text
	}
	var out strings.Builder
	rest := text
	for {
		i := strings.Index(rest, pasteOpenPrefix)
		if i < 0 {
			break
		}
		afterPrefix := rest[i+len(pasteOpenPrefix):]
		end := strings.Index(afterPrefix, `">`)
		if end < 0 || end > maxPasteIDLen || strings.ContainsAny(afterPrefix[:end], "<>\"\n") {
			// Not a well-formed opening tag: keep through its prefix and look further on.
			out.WriteString(rest[:i+len(pasteOpenPrefix)])
			rest = afterPrefix
			continue
		}
		id := afterPrefix[:end]
		body := afterPrefix[end+len(`">`):]
		closeAt := strings.Index(body, `</pasted_content id="`+id+`">`)
		if closeAt < 0 {
			out.WriteString(rest[:i+len(pasteOpenPrefix)])
			rest = afterPrefix
			continue
		}
		out.WriteString(rest[:i])
		out.WriteString(strings.Trim(body[:closeAt], "\r\n"))
		rest = body[closeAt+len(`</pasted_content id="`+id+`">`):]
	}
	out.WriteString(rest)
	return out.String()
}
