package palette_test

import (
	"regexp"
	"testing"

	"github.com/alexivison/questmaster/internal/palette"
	"github.com/alexivison/questmaster/internal/state"
)

func TestPaletteCoversDisplayColours(t *testing.T) {
	t.Parallel()
	p := palette.Source()
	hex := regexp.MustCompile(`^#[0-9a-f]{6}$`)
	for _, name := range state.DisplayColorOptions() {
		if !hex.MatchString(p.Display[name]) {
			t.Errorf("display colour %q missing or invalid: %q", name, p.Display[name])
		}
	}
	for name, value := range palette.Colors() {
		if !hex.MatchString(value) {
			t.Errorf("colour %q invalid: %q", name, value)
		}
	}
	if palette.Display("") != palette.Colors()["textBody"] || palette.Display("none") != p.Display["none"] {
		t.Fatal("unset and explicitly neutral colours must match the app's distinct fallbacks")
	}
}

func TestDisplayOrderListsEveryColourOnceAndShadesFollowTheirHues(t *testing.T) {
	t.Parallel()
	p := palette.Source()
	order := palette.DisplayOrder()
	if len(order) != 42 || len(p.Display) != len(order)+1 {
		t.Fatalf("display colours = %d ordered, %d valued, want 42 and 43 (with none)", len(order), len(p.Display))
	}
	seen := map[string]bool{}
	for _, name := range order {
		if seen[name] || name == "none" {
			t.Errorf("display_order repeats or lists %q", name)
		}
		seen[name] = true
		if _, ok := p.Display[name]; !ok {
			t.Errorf("display_order lists %q with no value", name)
		}
	}
	for i, hue := range order[:14] {
		if order[14+i] != "bright-"+hue || order[28+i] != "dark-"+hue {
			t.Errorf("shades of %q = %q, %q; want bright- then dark- in the same hue order", hue, order[14+i], order[28+i])
		}
	}
}
