module github.com/alexivison/questmaster

go 1.27.5

require (
	github.com/BurntSushi/toml v1.5.0
	github.com/charmbracelet/x/ansi v0.11.6
	github.com/coder/websocket v1.8.15
	github.com/fsnotify/fsnotify v1.10.1
	github.com/spf13/cobra v1.9.1
	golang.org/x/sys v0.38.0
)

require (
	github.com/clipperhouse/displaywidth v0.9.0 // indirect
	github.com/clipperhouse/stringish v0.1.1 // indirect
	github.com/clipperhouse/uax29/v2 v2.5.0 // indirect
	github.com/inconshreveable/mousetrap v1.1.0 // indirect
	github.com/lucasb-eyer/go-colorful v1.3.0 // indirect
	github.com/mattn/go-runewidth v0.0.19 // indirect
	github.com/spf13/pflag v1.0.6 // indirect
)

retract (
	// Republished after history cleanup; cached copies contain removed content.
	[v0.3.44, v0.3.52]
	// Republished after history cleanup; cached copies contain removed content.
	v0.3.11
)
