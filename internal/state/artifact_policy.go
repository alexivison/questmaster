package state

import (
	"fmt"
	"path/filepath"
	"strings"
)

// artifactRedirect names where agent-to-agent material goes instead.
const artifactRedirect = "briefs, plans, patches, logs and other agent working files are not artifacts: " +
	"send them with `questmaster send --message-file`, or put them in a worker's spawn prompt (`--prompt-file`)"

// ValidateArtifactFile reports whether a new artifact may have this file name.
// An artifact is something the user opens in the artifact view: an HTML page,
// a Markdown document or an image. Anything else, such as JSON, a patch, a
// shell script or a prompt dump, is refused when it is created or added.
// Artifacts already registered keep loading whatever their extension.
func ValidateArtifactFile(path string) error {
	switch strings.ToLower(filepath.Ext(path)) {
	case ".html", ".htm", ".md", ".markdown", ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg":
		return nil
	}
	return fmt.Errorf("%q is not a page, document or image the user can open (use .html, .md or an image; prefer an HTML page that shows the image): %s", filepath.Base(path), artifactRedirect)
}

// ValidateArtifactKind reports whether kind is one the artifact view renders.
func ValidateArtifactKind(kind string) error {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case ArtifactKindHTML, ArtifactKindMarkdown, ArtifactKindImage:
		return nil
	}
	return fmt.Errorf("artifact kind %q is not one of %s, %s, %s: %s", kind, ArtifactKindHTML, ArtifactKindMarkdown, ArtifactKindImage, artifactRedirect)
}
