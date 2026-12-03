package guard

import (
	"errors"
	"strings"
)

// The lexer splits a shell script into simple commands without evaluating
// anything. It knows quoting, escapes, command separators, redirections, here
// documents and brace expansion, and it records the command substitutions a
// word holds so the evaluator can inspect them too. It never expands a
// variable by itself: decode does that against the values the evaluator
// knows, and leaves every other expansion marked unresolved.

// Limits keep one hook call bounded whatever the agent sends.
const (
	maxScriptBytes = 256 * 1024
	maxCommands    = 512
	maxBraceWords  = 64
	maxDepth       = 5
)

var errTooComplex = errors.New("the command is too large or too nested to inspect")

// stmt is one simple command, or a "(" / ")" that opens or closes a subshell.
type stmt struct {
	paren string
	cmd   *simpleCmd
}

// simpleCmd is a command with its raw (still quoted) words.
type simpleCmd struct {
	words []string // raw words after brace expansion, leading assignments included
	// inputs are the raw targets of `<` redirections; here are the raw bodies
	// of here documents and the raw words of here strings.
	inputs []string
	here   []heredoc
	// sep is the operator that ends the command: ; & && || | or a newline.
	sep string
}

type heredoc struct {
	body   string
	quoted bool // a quoted delimiter: the body is not expanded
	str    bool // a here string (<<<): body is a raw word
}

// word is a decoded shell word.
type word struct {
	text string // the value with quotes removed; an unresolved expansion stays as written
	dyn  bool   // holds an expansion that cannot be resolved here
	glob bool   // holds an unquoted * ? or [
}

type lexer struct {
	src     string
	pos     int
	out     []stmt
	cur     *simpleCmd
	pending []*heredocRef
	count   int
	err     error
}

type heredocRef struct {
	cmd   *simpleCmd
	idx   int
	delim string
	strip bool
}

// lex splits src into commands.
func lex(src string) ([]stmt, error) {
	if len(src) > maxScriptBytes {
		return nil, errTooComplex
	}
	l := &lexer{src: src, cur: &simpleCmd{}}
	l.run()
	return l.out, l.err
}

func (l *lexer) fail(err error) {
	if l.err == nil {
		l.err = err
	}
	l.pos = len(l.src)
}

func (l *lexer) flush(sep string) {
	c := l.cur
	if len(c.words) > 0 || len(c.inputs) > 0 || len(c.here) > 0 {
		c.sep = sep
		l.out = append(l.out, stmt{cmd: c})
		l.count++
		if l.count > maxCommands {
			l.fail(errTooComplex)
		}
	}
	l.cur = &simpleCmd{}
}

func (l *lexer) peek(offset int) byte {
	if l.pos+offset < len(l.src) {
		return l.src[l.pos+offset]
	}
	return 0
}

func (l *lexer) run() {
	for l.pos < len(l.src) && l.err == nil {
		c := l.src[l.pos]
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			l.pos++
		case c == '\\' && l.peek(1) == '\n':
			l.pos += 2
		case c == '\n':
			l.pos++
			l.flush("\n")
			l.readHeredocs()
		case c == '#':
			for l.pos < len(l.src) && l.src[l.pos] != '\n' {
				l.pos++
			}
		case c == ';':
			l.pos++
			if l.peek(0) == ';' || l.peek(0) == '&' {
				l.pos++
			}
			l.flush(";")
		case c == '&':
			switch {
			case l.peek(1) == '&':
				l.pos += 2
				l.flush("&&")
			case l.peek(1) == '>':
				l.pos += 2
				if l.peek(0) == '>' {
					l.pos++
				}
				l.skipTarget()
			default:
				l.pos++
				l.flush("&")
			}
		case c == '|':
			switch {
			case l.peek(1) == '|':
				l.pos += 2
				l.flush("||")
			case l.peek(1) == '&':
				l.pos += 2
				l.flush("|")
			default:
				l.pos++
				l.flush("|")
			}
		case c == '(':
			l.pos++
			l.flush("")
			l.out = append(l.out, stmt{paren: "("})
		case c == ')':
			l.pos++
			l.flush("")
			l.out = append(l.out, stmt{paren: ")"})
		case c == '<' || c == '>':
			l.redirect()
		default:
			l.word()
		}
	}
	l.flush("")
	if len(l.pending) > 0 && l.err == nil {
		l.readHeredocs()
	}
}

// skipTarget consumes the word after a redirection that is not an input.
func (l *lexer) skipTarget() {
	l.skipBlanks()
	l.scanWord()
}

func (l *lexer) skipBlanks() {
	for l.pos < len(l.src) && (l.src[l.pos] == ' ' || l.src[l.pos] == '\t') {
		l.pos++
	}
}

// redirect handles a redirection operator at l.pos.
func (l *lexer) redirect() {
	c := l.src[l.pos]
	if l.peek(1) == '(' { // process substitution: <(cmd) or >(cmd)
		l.word()
		return
	}
	switch {
	case c == '<' && strings.HasPrefix(l.src[l.pos:], "<<<"):
		l.pos += 3
		l.skipBlanks()
		raw := l.scanWord()
		l.cur.here = append(l.cur.here, heredoc{body: raw, str: true})
	case c == '<' && strings.HasPrefix(l.src[l.pos:], "<<"):
		l.pos += 2
		strip := false
		if l.peek(0) == '-' {
			strip = true
			l.pos++
		}
		l.skipBlanks()
		raw := l.scanWord()
		quoted := strings.ContainsAny(raw, `'"\`)
		delim := decode(raw, nil).text
		l.cur.here = append(l.cur.here, heredoc{quoted: quoted})
		l.pending = append(l.pending, &heredocRef{cmd: l.cur, idx: len(l.cur.here) - 1, delim: delim, strip: strip})
	case c == '<':
		l.pos++
		if l.peek(0) == '&' || l.peek(0) == '>' {
			l.pos++
			l.skipTarget()
			return
		}
		l.skipBlanks()
		if raw := l.scanWord(); raw != "" {
			l.cur.inputs = append(l.cur.inputs, raw)
		}
	default: // > >> >& >|
		l.pos++
		if l.peek(0) == '>' || l.peek(0) == '&' || l.peek(0) == '|' {
			l.pos++
		}
		l.skipTarget()
	}
}

// readHeredocs reads the bodies of the here documents opened on the line that
// just ended.
func (l *lexer) readHeredocs() {
	for _, ref := range l.pending {
		var body strings.Builder
		for l.pos < len(l.src) {
			end := strings.IndexByte(l.src[l.pos:], '\n')
			var line string
			if end < 0 {
				line = l.src[l.pos:]
				l.pos = len(l.src)
			} else {
				line = l.src[l.pos : l.pos+end]
				l.pos += end + 1
			}
			check := line
			if ref.strip {
				check = strings.TrimLeft(check, "\t")
			}
			if check == ref.delim {
				break
			}
			body.WriteString(line)
			body.WriteByte('\n')
		}
		ref.cmd.here[ref.idx].body = body.String()
	}
	l.pending = nil
}

// word reads one word, brace-expands it and appends the results to the
// current command. An fd number before a redirection is dropped.
func (l *lexer) word() {
	start := l.pos
	raw := l.scanWord()
	if l.pos == start {
		l.pos++ // never stall on an unexpected byte
		return
	}
	if isDigits(raw) && (l.peek(0) == '<' || l.peek(0) == '>') {
		return
	}
	for _, w := range braceExpand(raw) {
		l.cur.words = append(l.cur.words, w)
	}
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// scanWord returns the raw text of the word at l.pos and advances past it. It
// stops at an unquoted blank or operator and skips quoted spans, escapes and
// substitutions whole.
func (l *lexer) scanWord() string {
	start := l.pos
	for l.pos < len(l.src) {
		c := l.src[l.pos]
		switch c {
		case ' ', '\t', '\r', '\n', ';', '&', '|', ')':
			return l.src[start:l.pos]
		case '(':
			// A "(" inside a word only follows $ or <, >, handled below; a bare
			// one ends the word (a function definition such as name()).
			return l.src[start:l.pos]
		case '<', '>':
			if l.peek(1) == '(' {
				end := matchParen(l.src, l.pos+2)
				if end < 0 {
					l.fail(errTooComplex)
					return l.src[start:]
				}
				l.pos = end + 1
				continue
			}
			return l.src[start:l.pos]
		case '\\':
			if l.pos+1 < len(l.src) {
				l.pos += 2
			} else {
				l.pos++
			}
		case '\'':
			end := strings.IndexByte(l.src[l.pos+1:], '\'')
			if end < 0 {
				l.pos = len(l.src)
			} else {
				l.pos += end + 2
			}
		case '"':
			l.pos = skipDouble(l.src, l.pos+1)
		case '`':
			end := strings.IndexByte(l.src[l.pos+1:], '`')
			if end < 0 {
				l.pos = len(l.src)
			} else {
				l.pos += end + 2
			}
		case '$':
			l.pos = skipDollar(l.src, l.pos)
		default:
			l.pos++
		}
	}
	return l.src[start:]
}

// skipDouble returns the index after the double-quoted span whose opening
// quote is just before i.
func skipDouble(s string, i int) int {
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
		case '"':
			return i + 1
		case '$':
			i = skipDollar(s, i)
		case '`':
			end := strings.IndexByte(s[i+1:], '`')
			if end < 0 {
				return len(s)
			}
			i += end + 2
		default:
			i++
		}
	}
	return len(s)
}

// skipDollar returns the index after the expansion that starts with the $ at i.
func skipDollar(s string, i int) int {
	if i+1 >= len(s) {
		return i + 1
	}
	switch s[i+1] {
	case '(':
		if i+2 < len(s) && s[i+2] == '(' { // $(( arithmetic ))
			if end := strings.Index(s[i+3:], "))"); end >= 0 {
				return i + 3 + end + 2
			}
			return len(s)
		}
		end := matchParen(s, i+2)
		if end < 0 {
			return len(s)
		}
		return end + 1
	case '{':
		end := matchBrace(s, i+2)
		if end < 0 {
			return len(s)
		}
		return end + 1
	case '\'':
		// $'…' keeps its escapes: find the closing quote.
		j := i + 2
		for j < len(s) {
			if s[j] == '\\' {
				j += 2
				continue
			}
			if s[j] == '\'' {
				return j + 1
			}
			j++
		}
		return len(s)
	case '"':
		return skipDouble(s, i+2)
	}
	return i + 1
}

// matchParen returns the index of the ")" that closes a "(" opened just
// before i, or -1.
func matchParen(s string, i int) int {
	depth := 1
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
			continue
		case '\'':
			end := strings.IndexByte(s[i+1:], '\'')
			if end < 0 {
				return -1
			}
			i += end + 2
			continue
		case '"':
			i = skipDouble(s, i+1)
			continue
		case '`':
			end := strings.IndexByte(s[i+1:], '`')
			if end < 0 {
				return -1
			}
			i += end + 2
			continue
		case '(':
			depth++
		case ')':
			depth--
			if depth == 0 {
				return i
			}
		}
		i++
	}
	return -1
}

// matchBrace returns the index of the "}" that closes a "{" opened just
// before i, or -1.
func matchBrace(s string, i int) int {
	depth := 1
	for i < len(s) {
		switch s[i] {
		case '\\':
			i += 2
			continue
		case '\'':
			end := strings.IndexByte(s[i+1:], '\'')
			if end < 0 {
				return -1
			}
			i += end + 2
			continue
		case '"':
			i = skipDouble(s, i+1)
			continue
		case '{':
			depth++
		case '}':
			depth--
			if depth == 0 {
				return i
			}
		}
		i++
	}
	return -1
}

// braceExpand expands the first unquoted {a,b} group of a raw word, then each
// result, up to maxBraceWords words. A word it cannot expand, a numeric range
// included, is returned as it is: decode treats the braces as literal text.
func braceExpand(raw string) []string {
	if !strings.Contains(raw, "{") {
		return []string{raw}
	}
	out := []string{raw}
	for round := 0; round < 8; round++ {
		var next []string
		changed := false
		for _, w := range out {
			pre, alts, post, ok := splitBrace(w)
			if !ok {
				next = append(next, w)
				continue
			}
			changed = true
			for _, a := range alts {
				next = append(next, pre+a+post)
			}
			if len(next) > maxBraceWords {
				return []string{raw}
			}
		}
		out = next
		if !changed {
			break
		}
	}
	return out
}

// splitBrace finds the first top-level {a,b,...} group in raw.
func splitBrace(raw string) (pre string, alts []string, post string, ok bool) {
	for i := 0; i < len(raw); i++ {
		switch raw[i] {
		case '\\':
			i++
		case '\'':
			end := strings.IndexByte(raw[i+1:], '\'')
			if end < 0 {
				return "", nil, "", false
			}
			i += end + 1
		case '"':
			i = skipDouble(raw, i+1) - 1
		case '$':
			i = skipDollar(raw, i) - 1
		case '`':
			end := strings.IndexByte(raw[i+1:], '`')
			if end < 0 {
				return "", nil, "", false
			}
			i += end + 1
		case '{':
			end := matchBrace(raw, i+1)
			if end < 0 {
				return "", nil, "", false
			}
			body := raw[i+1 : end]
			parts, comma := splitTopLevelCommas(body)
			if !comma {
				continue
			}
			return raw[:i], parts, raw[end+1:], true
		}
	}
	return "", nil, "", false
}

func splitTopLevelCommas(body string) ([]string, bool) {
	var parts []string
	depth, last := 0, 0
	for i := 0; i < len(body); i++ {
		switch body[i] {
		case '\\':
			i++
		case '\'':
			end := strings.IndexByte(body[i+1:], '\'')
			if end < 0 {
				return nil, false
			}
			i += end + 1
		case '"':
			i = skipDouble(body, i+1) - 1
		case '{':
			depth++
		case '}':
			depth--
		case ',':
			if depth == 0 {
				parts = append(parts, body[last:i])
				last = i + 1
			}
		}
	}
	if len(parts) == 0 {
		return nil, false
	}
	return append(parts, body[last:]), true
}

// lookupFunc resolves a variable name the evaluator knows.
type lookupFunc func(name string) (string, bool)

// decoded is a word plus the command substitutions found inside it.
type decoded struct {
	word
	subs []string
}

// decode turns a raw word into its value: it removes quotes, resolves a
// leading ~ and the variables lookup knows, and marks everything else
// unresolved. The bodies of $(…), `…` and <(…) are returned in subs.
func decode(raw string, lookup lookupFunc) decoded {
	var d decoded
	var b strings.Builder
	atStart := true
	for i := 0; i < len(raw); {
		c := raw[i]
		switch c {
		case '\\':
			if i+1 < len(raw) {
				if raw[i+1] != '\n' {
					b.WriteByte(raw[i+1])
				}
				i += 2
			} else {
				b.WriteByte('\\')
				i++
			}
		case '\'':
			end := strings.IndexByte(raw[i+1:], '\'')
			if end < 0 {
				b.WriteString(raw[i+1:])
				i = len(raw)
			} else {
				b.WriteString(raw[i+1 : i+1+end])
				i += end + 2
			}
		case '"':
			i = decodeDouble(raw, i+1, &b, &d, lookup)
		case '`':
			end := strings.IndexByte(raw[i+1:], '`')
			if end < 0 {
				d.subs = append(d.subs, raw[i+1:])
				b.WriteString(raw[i:])
				i = len(raw)
			} else {
				d.subs = append(d.subs, raw[i+1:i+1+end])
				b.WriteString(raw[i : i+end+2])
				i += end + 2
			}
			d.dyn = true
		case '$':
			i = decodeDollar(raw, i, false, &b, &d, lookup)
		case '<', '>':
			// process substitution <(cmd) or >(cmd)
			if i+1 < len(raw) && raw[i+1] == '(' {
				if end := matchParen(raw, i+2); end >= 0 {
					d.subs = append(d.subs, raw[i+2:end])
					b.WriteString(raw[i : end+1])
					i = end + 1
					d.dyn = true
					break
				}
			}
			b.WriteByte(c)
			i++
		case '*', '?', '[':
			d.glob = true
			b.WriteByte(c)
			i++
		case '~':
			if atStart && lookup != nil {
				end := i + 1
				for end < len(raw) && raw[end] != '/' {
					end++
				}
				if end == i+1 {
					if home, ok := lookup("HOME"); ok && home != "" {
						b.WriteString(home)
						i = end
						break
					}
				}
				d.dyn = true
			}
			b.WriteByte(c)
			i++
		default:
			b.WriteByte(c)
			i++
		}
		atStart = false
	}
	d.text = b.String()
	return d
}

// decodeDouble decodes the double-quoted span that starts at i (just after the
// opening quote) and returns the index after its closing quote.
func decodeDouble(raw string, i int, b *strings.Builder, d *decoded, lookup lookupFunc) int {
	for i < len(raw) {
		c := raw[i]
		switch c {
		case '"':
			return i + 1
		case '\\':
			if i+1 < len(raw) {
				switch raw[i+1] {
				case '$', '`', '"', '\\':
					b.WriteByte(raw[i+1])
				case '\n':
				default:
					b.WriteByte('\\')
					b.WriteByte(raw[i+1])
				}
				i += 2
			} else {
				b.WriteByte('\\')
				i++
			}
		case '`':
			end := strings.IndexByte(raw[i+1:], '`')
			if end < 0 {
				d.subs = append(d.subs, raw[i+1:])
				b.WriteString(raw[i:])
				d.dyn = true
				return len(raw)
			}
			d.subs = append(d.subs, raw[i+1:i+1+end])
			b.WriteString(raw[i : i+end+2])
			d.dyn = true
			i += end + 2
		case '$':
			i = decodeDollar(raw, i, true, b, d, lookup)
		default:
			b.WriteByte(c)
			i++
		}
	}
	return len(raw)
}

// decodeDollar decodes the expansion that starts at the $ at i.
func decodeDollar(raw string, i int, inDouble bool, b *strings.Builder, d *decoded, lookup lookupFunc) int {
	if i+1 >= len(raw) {
		b.WriteByte('$')
		return i + 1
	}
	switch n := raw[i+1]; {
	case n == '(':
		end := skipDollar(raw, i)
		text := raw[i:end]
		if !strings.HasPrefix(text, "$((") {
			body := strings.TrimSuffix(raw[i+2:end], ")")
			d.subs = append(d.subs, body)
		}
		b.WriteString(text)
		d.dyn = true
		return end
	case n == '{':
		end := skipDollar(raw, i)
		text := raw[i:end]
		name := strings.TrimSuffix(raw[i+2:end], "}")
		if v, ok := resolveVar(name, lookup); ok {
			expand(v, inDouble, b, d)
		} else {
			b.WriteString(text)
			d.dyn = true
		}
		return end
	case n == '\'' && !inDouble:
		end := skipDollar(raw, i)
		body := raw[i+2 : end]
		body = strings.TrimSuffix(body, "'")
		b.WriteString(ansiC(body))
		return end
	case n == '"' && !inDouble:
		return decodeDouble(raw, i+2, b, d, lookup)
	case isNameStart(n):
		j := i + 1
		for j < len(raw) && isNameChar(raw[j]) {
			j++
		}
		name := raw[i+1 : j]
		if v, ok := resolveVar(name, lookup); ok {
			expand(v, inDouble, b, d)
		} else {
			b.WriteString(raw[i:j])
			d.dyn = true
		}
		return j
	case n >= '0' && n <= '9', n == '@', n == '*', n == '#', n == '?', n == '$', n == '!', n == '-':
		b.WriteString(raw[i : i+2])
		d.dyn = true
		return i + 2
	}
	b.WriteByte('$')
	return i + 1
}

func resolveVar(name string, lookup lookupFunc) (string, bool) {
	if lookup == nil {
		return "", false
	}
	for i := 0; i < len(name); i++ {
		if !isNameChar(name[i]) {
			return "", false
		}
	}
	if name == "" || !isNameStart(name[0]) {
		return "", false
	}
	return lookup(name)
}

// expand writes a resolved variable value. An unquoted value that the shell
// would split or glob is unresolved.
func expand(v string, inDouble bool, b *strings.Builder, d *decoded) {
	if !inDouble && strings.ContainsAny(v, " \t\n*?[") {
		d.dyn = true
	}
	b.WriteString(v)
}

func isNameStart(c byte) bool {
	return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

func isNameChar(c byte) bool { return isNameStart(c) || (c >= '0' && c <= '9') }

// ansiC decodes the escapes of a $'…' string that matter for spelling a path
// or a command; an unknown escape stays as written.
func ansiC(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '\\' || i+1 >= len(s) {
			b.WriteByte(s[i])
			continue
		}
		i++
		switch s[i] {
		case 'n':
			b.WriteByte('\n')
		case 't':
			b.WriteByte('\t')
		case 'r':
			b.WriteByte('\r')
		case 'a':
			b.WriteByte(7)
		case 'b':
			b.WriteByte(8)
		case 'e', 'E':
			b.WriteByte(27)
		case 'f':
			b.WriteByte(12)
		case 'v':
			b.WriteByte(11)
		case '\\', '\'', '"', '?':
			b.WriteByte(s[i])
		case 'x':
			v, n := hexByte(s[i+1:])
			if n == 0 {
				b.WriteString(`\x`)
			} else {
				b.WriteByte(v)
				i += n
			}
		case '0', '1', '2', '3', '4', '5', '6', '7':
			v, n := octByte(s[i:])
			b.WriteByte(v)
			i += n - 1
		default:
			b.WriteByte('\\')
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

func hexByte(s string) (byte, int) {
	var v byte
	n := 0
	for n < 2 && n < len(s) {
		h := hexVal(s[n])
		if h < 0 {
			break
		}
		v = v<<4 | byte(h)
		n++
	}
	return v, n
}

func hexVal(c byte) int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c-'a') + 10
	case c >= 'A' && c <= 'F':
		return int(c-'A') + 10
	}
	return -1
}

func octByte(s string) (byte, int) {
	var v int
	n := 0
	for n < 3 && n < len(s) && s[n] >= '0' && s[n] <= '7' {
		v = v*8 + int(s[n]-'0')
		n++
	}
	return byte(v), n
}

// extractSubs returns the bodies of the $(…) and `…` substitutions in text, for
// an unquoted here document whose body the shell expands.
func extractSubs(text string) []string {
	var subs []string
	for i := 0; i < len(text); i++ {
		switch text[i] {
		case '\\':
			i++
		case '`':
			end := strings.IndexByte(text[i+1:], '`')
			if end < 0 {
				return subs
			}
			subs = append(subs, text[i+1:i+1+end])
			i += end + 1
		case '$':
			if i+1 < len(text) && text[i+1] == '(' && !strings.HasPrefix(text[i:], "$((") {
				if end := matchParen(text, i+2); end >= 0 {
					subs = append(subs, text[i+2:end])
					i = end
				}
			}
		}
	}
	return subs
}
