//go:build linux || darwin

package agent

import (
	"strings"
	"testing"
)

// TestValidatePiRuntimeDirChecksBothSockets: the launcher's socket name is one
// byte longer than the extension's, so a directory can fit one and not the other.
func TestValidatePiRuntimeDirChecksBothSockets(t *testing.T) {
	t.Parallel()
	// "/" + name is 8 bytes for pi.sock and 9 for ctl.sock; the limit is 103.
	fitsBoth := "/" + strings.Repeat("a", 103-9-1)
	fitsPiOnly := fitsBoth + "a"
	fitsNeither := fitsPiOnly + "a"
	for dir, wantErr := range map[string]string{
		fitsBoth:    "",
		fitsPiOnly:  "launcher socket",
		fitsNeither: "Pi messaging socket",
	} {
		err := validatePiRuntimeDir(dir)
		switch {
		case wantErr == "" && err != nil:
			t.Errorf("a %d-byte directory: %v", len(dir), err)
		case wantErr != "" && (err == nil || !strings.Contains(err.Error(), wantErr)):
			t.Errorf("a %d-byte directory: err = %v, want one naming the %s", len(dir), err, wantErr)
		}
	}
}
