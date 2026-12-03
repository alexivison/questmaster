package state

import (
	"os"
	"strings"
	"testing"
)

func TestValidateArtifactFile(t *testing.T) {
	t.Parallel()
	for name, tt := range map[string]struct {
		file    string
		allowed bool
	}{
		"html":     {"report.html", true},
		"htm":      {"report.HTM", true},
		"markdown": {"notes.md", true},
		"image":    {"render.PNG", true},
		"gif":      {"loop.gif", true},
		"json":     {"run-log.json", false},
		"patch":    {"change.patch", false},
		"diff":     {"change.diff", false},
		"script":   {"run.sh", false},
		"text":     {"prompt.txt", false},
		"none":     {"README", false},
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			err := ValidateArtifactFile(tt.file)
			if tt.allowed && err != nil {
				t.Fatalf("ValidateArtifactFile(%q) = %v, want nil", tt.file, err)
			}
			if !tt.allowed {
				if err == nil {
					t.Fatalf("ValidateArtifactFile(%q) accepted", tt.file)
				}
				if !strings.Contains(err.Error(), "--message-file") || !strings.Contains(err.Error(), "--prompt-file") {
					t.Fatalf("error does not name the alternative channels: %v", err)
				}
			}
		})
	}
}

func TestValidateArtifactKind(t *testing.T) {
	t.Parallel()
	for _, kind := range []string{"html", "markdown", "image", " HTML "} {
		if err := ValidateArtifactKind(kind); err != nil {
			t.Fatalf("ValidateArtifactKind(%q) = %v", kind, err)
		}
	}
	for _, kind := range []string{"json", "patch", "text"} {
		if err := ValidateArtifactKind(kind); err == nil {
			t.Fatalf("ValidateArtifactKind(%q) accepted", kind)
		}
	}
}

func TestCreateArtifactRefusesNonUserFacingFile(t *testing.T) {
	root := setStateRoot(t)
	_, err := CreateArtifactAt(root, "qm-a", ArtifactCreateOptions{
		Name: "run-log.json", ProjectID: "project-a", Content: strings.NewReader("{}"),
	})
	if err == nil {
		t.Fatal("json artifact accepted")
	}
	if _, statErr := os.Stat(root + "/artifact-files"); !os.IsNotExist(statErr) {
		t.Fatalf("refused artifact left files behind: %v", statErr)
	}
}
