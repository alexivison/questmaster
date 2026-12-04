package workerfeed

import (
	"strings"
	"testing"
)

func TestRedactCredentialsMasksSecretsWhateverTheirShape(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, in string
		secret   string
	}{
		{"assignment", "export GITHUB_TOKEN=ghp_abc123 && run", "ghp_abc123"},
		{"authorization header", "curl -H 'Authorization: Bearer sk-live-xyz' https://example.test", "sk-live-xyz"},
		{"JSON string", `{"api_key": "sk-test-123", "name": "demo"}`, "sk-test-123"},
		{"JSON with a longer name", `{"client_secret":"s3cr3t-value"}`, "s3cr3t-value"},
		{"YAML", "database:\n  password: hunter2\n  host: db.example.test", "hunter2"},
		{"YAML quoted", `access_token: 'abc.def.ghi'`, "abc.def.ghi"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got := RedactCredentials(tc.in)
			if strings.Contains(got, tc.secret) {
				t.Fatalf("RedactCredentials(%q) = %q, still holds %q", tc.in, got, tc.secret)
			}
			if !strings.Contains(got, redactedValue) {
				t.Fatalf("RedactCredentials(%q) = %q, nothing was masked", tc.in, got)
			}
		})
	}
	for _, plain := range []string{
		`{"name": "demo", "count": 3}`,
		"host: db.example.test",
		"Reading the token handling in auth.go",
	} {
		if got := RedactCredentials(plain); got != plain {
			t.Errorf("RedactCredentials(%q) = %q, want it unchanged", plain, got)
		}
	}
}
