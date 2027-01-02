//go:build linux || darwin

package acp

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"syscall"
	"time"

	"github.com/alexivison/questmaster/internal/launcher"
)

// listStopGrace bounds each step of stopping the agent a listing started.
const listStopGrace = 2 * time.Second

// List asks the agent at binary for the settings a new session offers: its
// models and thought levels. initialize names none, so it opens a session in cwd
// with no MCP servers, and sends no prompt and no sign-in. The caller gives args
// a private, empty home and an empty cwd, so no hook or configured server starts.
func List(ctx context.Context, binary string, args []string, cwd string) ([]ConfigOption, error) {
	cmd := exec.Command(binary, args...)
	cmd.Dir = cwd
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	cmd.Stderr = io.Discard
	cmd.WaitDelay = time.Second
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	stdout, stdoutWriter, err := os.Pipe()
	if err != nil {
		return nil, err
	}
	cmd.Stdout = stdoutWriter
	err = cmd.Start()
	stdoutWriter.Close()
	if err != nil {
		stdout.Close()
		return nil, fmt.Errorf("start %s: %w", binary, err)
	}
	conn := NewConn(stdin)
	done := make(chan struct{})
	responses := make(chan Message, 2)
	go func() {
		Read(stdout, func(msg Message) {
			switch {
			case msg.IsResponse():
				select {
				case responses <- msg:
				default:
				}
			case msg.IsRequest():
				_ = conn.Refuse(msg.ID, msg.Method)
			}
		}, func(string) {})
		close(responses)
	}()
	go func() {
		_ = cmd.Wait()
		close(done)
	}()
	defer func() {
		conn.Close()
		if !launcher.WaitDone(done, listStopGrace) {
			launcher.SignalGroup(cmd, syscall.SIGTERM)
			if !launcher.WaitDone(done, listStopGrace) {
				launcher.SignalGroup(cmd, syscall.SIGKILL)
				launcher.WaitDone(done, listStopGrace)
			}
		}
		stdout.Close()
	}()

	call := func(method string, params any, result any) error {
		id := conn.NextID()
		// The write runs apart: an agent that is not reading must not outlast ctx.
		sent := make(chan error, 1)
		go func() { sent <- conn.Request(id, method, params) }()
		for {
			select {
			case err := <-sent:
				if err != nil {
					return fmt.Errorf("%s: %w", method, err)
				}
				sent = nil
			case msg, ok := <-responses:
				if !ok {
					return fmt.Errorf("%s: the agent closed its output", method)
				}
				if got, isNumber := msg.RequestID(); !isNumber || got != id {
					continue
				}
				if msg.Error != nil {
					return fmt.Errorf("%s: %w", method, msg.Error)
				}
				return json.Unmarshal(msg.Result, result)
			case <-ctx.Done():
				return fmt.Errorf("%s: %w", method, ctx.Err())
			}
		}
	}
	var initialized json.RawMessage
	if err := call("initialize", InitializeParams(false), &initialized); err != nil {
		return nil, err
	}
	var setup SessionSetup
	if err := call("session/new", map[string]any{"cwd": cwd, "mcpServers": []any{}}, &setup); err != nil {
		return nil, err
	}
	if setup.SessionID == "" {
		return nil, errors.New("session/new named no session")
	}
	return setup.ConfigOptions, nil
}
