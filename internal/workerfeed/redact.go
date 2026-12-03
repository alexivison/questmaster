package workerfeed

import "regexp"

// Feed and plate text is stored in state.json and state.jsonl and shown on the
// plate, so credentials typed into a command are masked before it is stored:
// an Authorization header's value, a Bearer token, and the value of an
// assignment whose name says it holds a secret (GITHUB_TOKEN=, --password=).
// This is best effort: a secret in any other shape passes through.
var (
	authorizationHeaderValue = regexp.MustCompile(`(?i)(\bauthorization\s*[:=]\s*)(?:(?:bearer|basic|token|digest)\s+)?[^\s"',;]+`)
	bearerTokenValue         = regexp.MustCompile(`(?i)(\bbearer\s+)[^\s"',;]+`)
	secretAssignmentValue    = regexp.MustCompile(`(?i)([A-Za-z0-9_.-]*(?:token|secret|passw(?:or)?d|api[_-]?key|access[_-]?key|private[_-]?key|credential)s?[A-Za-z0-9_.-]*=)(?:"[^"]*"?|'[^']*'?|[^\s"';&|]+)`)
	// The same names written as JSON or YAML: "api_key": "value", password: value.
	secretKeyValue = regexp.MustCompile(`(?i)(["']?[A-Za-z0-9_.-]*(?:token|secret|passw(?:or)?d|api[_-]?key|access[_-]?key|private[_-]?key|credential)s?[A-Za-z0-9_.-]*["']?\s*:\s*)(?:"[^"]*"?|'[^']*'?|[^\s"',;{}\[\]]+)`)
)

const redactedValue = "[redacted]"

// RedactCredentials masks the credentials in s (see the patterns above).
func RedactCredentials(s string) string {
	if s == "" {
		return s
	}
	s = authorizationHeaderValue.ReplaceAllString(s, "${1}"+redactedValue)
	s = bearerTokenValue.ReplaceAllString(s, "${1}"+redactedValue)
	s = secretKeyValue.ReplaceAllString(s, "${1}"+redactedValue)
	return secretAssignmentValue.ReplaceAllString(s, "${1}"+redactedValue)
}
