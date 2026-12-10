package agent

import (
	"fmt"
	"strings"
)

// ValidateReasoningEffort rejects an effort only when the harness reported a
// list for the selected model. Empty data means the harness is authoritative.
func ValidateReasoningEffort(provider, model, effort string, supported []string) error {
	if effort == "" || len(supported) == 0 {
		return nil
	}
	for _, level := range supported {
		if level == effort {
			return nil
		}
	}
	return fmt.Errorf("invalid --reasoning-effort %q for %s model %q (supported: %s)", effort, provider, model, strings.Join(supported, ", "))
}

// ValidateChrome refuses --chrome for a harness whose Spec does not declare
// Chrome, so the flag is never silently ignored.
func ValidateChrome(provider string) error {
	spec := SpecOf(provider)
	if spec.Chrome {
		return nil
	}
	name := spec.DisplayName
	if name == "" {
		name = provider
	}
	return fmt.Errorf("--chrome is not supported for the %s agent: Claude in Chrome runs only with Claude", name)
}
