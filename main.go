package main

import (
	"errors"
	"fmt"
	"os"

	"github.com/alexivison/questmaster/cmd"
)

func main() {
	if err := cmd.Execute(); err != nil {
		var status cmd.ExitStatus
		if errors.As(err, &status) {
			os.Exit(int(status))
		}
		fmt.Fprintf(os.Stderr, "Error: %v\n", err)
		os.Exit(1)
	}
}
