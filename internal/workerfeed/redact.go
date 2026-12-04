package workerfeed

import "regexp"

// Feed and plate text is stored in state.json and state.jsonl and shown on the
// plate, so credentials typed into a command are masked before it is stored:
// an Authorization header's value, a Bearer token, and the value of an
// assignment or key whose name ends in a secret word (GITHUB_TOKEN=, --password=,
// "api_key": "value"). This is best effort: a secret in any other shape passes
// through.
//
// The word has to end the name, so counts and other names that merely contain
// one keep their values (max_tokens, input_tokens, password_policy, passwordless,
// secret_santa). Two shapes are therefore not masked: a plural token name
// (GITHUB_TOKENS=) and a name with a suffix after the word (token_value:). Token
// is singular only because token counts are plural; the other nouns still take a
// plural, so API_KEYS= and SECRETS= are masked.
const secretWord = `(?:token|secrets?|passw(?:or)?ds?|(?:api|access|private|secret)[_-]?keys?|credentials?)`

var (
	authorizationHeaderValue = regexp.MustCompile(`(?i)(\bauthorization\s*[:=]\s*)(?:(?:bearer|basic|token|digest)\s+)?[^\s"',;]+`)
	bearerTokenValue         = regexp.MustCompile(`(?i)(\bbearer\s+)[^\s"',;]+`)
	secretAssignmentValue    = regexp.MustCompile(`(?i)([A-Za-z0-9_.-]*` + secretWord + `=)(?:"[^"]*"?|'[^']*'?|[^\s"';&|]+)`)
	// The same names written as JSON or YAML: "api_key": "value", password: value.
	secretKeyValue = regexp.MustCompile(`(?i)(["']?[A-Za-z0-9_.-]*` + secretWord + `["']?\s*:\s*)(?:"[^"]*"?|'[^']*'?|[^\s"',;{}\[\]]+)`)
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
