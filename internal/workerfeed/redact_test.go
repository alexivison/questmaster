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
		{"OpenAI key assignment", "OPENAI_API_KEY=sk-openai-1 node x.js", "sk-openai-1"},
		{"password flag", "--password=hunter3 --user x", "hunter3"},
		{"AWS secret key assignment", "AWS_SECRET_ACCESS_KEY=aws-secret-1 aws s3 ls", "aws-secret-1"},
		{"plural API keys", "API_KEYS=key-plural-1 node x.js", "key-plural-1"},
		{"plural secrets", "SECRETS=sec-plural-1 node x.js", "sec-plural-1"},
		{"plural passwords", `{"PASSWORDS": "pw-plural-1"}`, "pw-plural-1"},
		{"bare token key", "token: tok-bare-1", "tok-bare-1"},
		{"camel accessToken", `"accessToken": "tok-camel"`, "tok-camel"},
		{"camel apiKey", "apiKey: key-camel-1", "key-camel-1"},
		{"secret_key", "secret_key: sk-secret-key-1", "sk-secret-key-1"},
		{"upper DB_PASSWORD", "DB_PASSWORD: pw-db-1", "pw-db-1"},
		{"refresh_token", "refresh_token: rt-1", "rt-1"},
		{"credentials", "CREDENTIALS: cred-1", "cred-1"},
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
		"max_tokens: 4096",
		`"max_tokens": 4096`,
		"MAX_TOKENS=4096 claude -p",
		"--max-tokens=4096",
		"input_tokens: 812, output_tokens: 90",
		`{"total_tokens": 1024}`,
		"cache_creation_input_tokens: 0",
		"tokenizer: cl100k_base",
		"token_budget: 2000",
		"password_policy: strict",
		`{"tokens": 3}`,
		"passwordless: true",
		"secret_santa: alice",
	} {
		if got := RedactCredentials(plain); got != plain {
			t.Errorf("RedactCredentials(%q) = %q, want it unchanged", plain, got)
		}
	}
}
