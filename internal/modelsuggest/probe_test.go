package modelsuggest

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const piModelsResponse = `{"id":"qm-models","type":"response","command":"get_available_models","success":true,"data":{"models":[` +
	`{"id":"claude-example","name":"Claude Example","provider":"anthropic","contextWindow":1000000},` +
	`{"id":"example-code","name":"Example Code","provider":"openai-codex"},` +
	`{"id":"vendor/model:v1","provider":"custom-host"}]}}` + "\n"

var piModels = []Model{
	{ID: "anthropic/claude-example", Name: "Claude Example", Label: "anthropic/claude-example"},
	{ID: "openai-codex/example-code", Name: "Example Code", Label: "openai-codex/example-code"},
	{ID: "custom-host/vendor/model:v1", Label: "custom-host/vendor/model:v1"},
}

func TestParsePiModels(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, output string
		want         []Model
		wantErr      bool
	}{
		{"names and provider prefixes", piModelsResponse, piModels, false},
		{"other records around the answer", "[Extensions] loaded\n" + `{"type":"extension_ui_request","method":"setTitle"}` + "\n" + piModelsResponse, piModels, false},
		{"signed out", `{"type":"response","command":"get_available_models","success":true,"data":{"models":[]}}`, nil, false},
		{"refused", `{"type":"response","command":"get_available_models","success":false,"error":"no"}`, nil, true},
		{"no answer", "Use /login to sign in\n", nil, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			got, err := parsePiModels([]byte(tc.output))
			if (err != nil) != tc.wantErr || !slices.Equal(got, tc.want) {
				t.Fatalf("models = %v, %v; want %v (error %t)", got, err, tc.want, tc.wantErr)
			}
		})
	}
}

func TestPiHarnessProberUsesConfiguredBinaryAndProviderExtensions(t *testing.T) {
	binary := filepath.Join(t.TempDir(), "pi cli")
	script := "#!/bin/sh\n" +
		"[ \"$*\" = '--mode rpc --no-session --offline' ] || exit 19\n" +
		"read -r request\n" +
		"case $request in *get_available_models*) ;; *) exit 20 ;; esac\n" +
		"cat <<'MODELS'\n" + piModelsResponse + "MODELS\n"
	if err := os.WriteFile(binary, []byte(script), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PI_BIN", binary)
	probe := HarnessProber(" Pi ")
	if probe == nil {
		t.Fatal("Pi has no native model prober")
	}
	got, err := probe(context.Background())
	if err != nil || !slices.Equal(got, piModels) {
		t.Fatalf("native Pi models = %v, %v", got, err)
	}
}

func TestModelProbeBoundsOutputAndCancellation(t *testing.T) {
	t.Parallel()
	if _, err := modelProbeOutput(context.Background(), "", "sh", "-c", fmt.Sprintf("head -c %d /dev/zero", maxModelProbeBytes+1)); err == nil || !strings.Contains(err.Error(), "exceeds") {
		t.Fatalf("oversized output error = %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := modelProbeOutput(ctx, "", "sh", "-c", "exit 0"); err == nil {
		t.Fatal("canceled probe succeeded")
	}
	if _, err := modelProbeOutput(context.Background(), "", "sh", "-c", "exit 23"); err == nil {
		t.Fatal("failed listing succeeded")
	}
	entries := strings.TrimSuffix(strings.Repeat(`{"id":"model","provider":"example"},`, maxProbedModels+1), ",")
	output := `{"type":"response","command":"get_available_models","success":true,"data":{"models":[` + entries + `]}}`
	if _, err := parsePiModels([]byte(output)); err == nil {
		t.Fatal("unbounded model inventory accepted")
	}
}

func TestResolvePiNeverFetchesCatalog(t *testing.T) {
	t.Parallel()
	for _, available := range [][]string{{"example/model"}, nil} {
		got := Resolve(context.Background(), ResolveOptions{
			Agent: "pi", Root: t.TempDir(), Refresh: true,
			Prober: func(context.Context) ([]Model, error) { return modelsWithIDs(available), nil },
			Fetch: func(context.Context, string) ([]byte, error) {
				t.Error("Pi consulted an external model catalog")
				return nil, nil
			},
		})
		if !slices.Equal(ids(got.Models), available) || got.Source != SourceHarness {
			t.Fatalf("Pi resolve = %+v, want %v", got, available)
		}
	}
}
