//go:build linux || darwin

package agent

import "github.com/alexivison/questmaster/internal/antigravity"

// antigravitySpec is Google's Antigravity CLI (agy), run over the Agent Client
// Protocol by the generic launcher.
var antigravitySpec = Spec{
	Name:           "antigravity",
	DisplayName:    "Antigravity",
	DefaultCLI:     "agy",
	ResumeKey:      "antigravity_session_id",
	ResumeFileName: "antigravity-session-id",
	EnvVar:         "ANTIGRAVITY_SESSION_ID",
	BinaryEnvVar:   "AGY_BIN",
	FallbackPath:   "~/.local/bin/agy",
	Runtime:        acpRuntime("Antigravity"),
	ACP:            antigravity.Profile(),
	WorkerOnly:     true,
	HeadlessOnly:   true,
	Efforts:        EffortSourceACP,
	Models:         ModelPolicy{Native: ModelListACP},
}
