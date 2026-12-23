package cmd

import (
	"context"
	"errors"
	"fmt"
	"strings"

	"github.com/alexivison/questmaster/internal/message"
	"github.com/alexivison/questmaster/internal/state"
	"github.com/alexivison/questmaster/internal/tmux"
	"github.com/alexivison/questmaster/internal/tmuxroute"
	"github.com/spf13/cobra"
)

func newSendCmd(store *state.Store, client *tmux.Client, routes ...*tmuxroute.Router) *cobra.Command {
	var messageFile string
	cmd := &cobra.Command{
		Use:   "send <recipient|master|all> [message]",
		Short: "Send to a session, report to your master, or broadcast to workers",
		Long: `Send a message using one recipient form:

  questmaster send <session-id> "message"  Send directly to a session
  questmaster send master "message"        Worker report to its parent
  questmaster send all "message"           Master broadcast to its workers

Use --message-file <path> or --message-file - for file or stdin input.

Example:
  questmaster send qm-1234567890 "rebase onto main, then rerun the tests"
  questmaster send master --message-file report.md
  questmaster send all "wrap up and report your status"`,
		Args: cobra.RangeArgs(1, 2),
		RunE: func(cmd *cobra.Command, args []string) error {
			text, err := messageFromArgsAndFile(cmd, args[1:], messageFile)
			if err != nil {
				return err
			}
			ctx := cmd.Context()
			recipient := args[0]
			router, err := commandRouter(store, client, routes)
			if err != nil {
				return err
			}
			svc := message.NewServiceWithRouter(store, router)
			var sent message.Sent
			var sendErr error
			switch recipient {
			case "master":
				sender, err := discoverSessionRouted(ctx, store, router)
				if err != nil {
					return err
				}
				sent, sendErr = svc.Report(ctx, sender, text)
			case "all":
				master, err := discoverMasterSessionRouted(ctx, store, router)
				if err != nil {
					return err
				}
				result, err := svc.BroadcastFrom(ctx, master, master, text)
				if err != nil {
					return err
				}
				out := struct {
					Recipient  string   `json:"recipient"`
					Registered int      `json:"registered"`
					Accepted   int      `json:"accepted"`
					Submitted  int      `json:"submitted"`
					Held       []string `json:"held,omitempty"`
					Note       string   `json:"note,omitempty"`
				}{recipient, result.Registered, result.Accepted, result.Submitted, result.Held, ""}
				var notes []string
				if len(result.Held) > 0 {
					notes = append(notes, heldNote(result.Held))
				}
				if len(result.NotSent) > 0 {
					notes = append(notes, notSentNote(result.NotSent))
				}
				if len(result.Unconfirmed) > 0 {
					notes = append(notes, unconfirmedNote(result.Unconfirmed, ""))
				}
				out.Note = strings.Join(notes, " ")
				warnSend(cmd, out.Note)
				return writeJSON(cmd.OutOrStdout(), out)
			default:
				sender, err := discoverSessionRouted(ctx, store, router)
				if err != nil {
					sent, sendErr = svc.Relay(ctx, recipient, text)
				} else if source, readErr := store.Read(sender); readErr == nil && source.ExtraString("parent_session") == recipient {
					sent, sendErr = svc.Report(ctx, sender, text)
				} else {
					sent, sendErr = svc.RelayFrom(ctx, sender, recipient, text)
				}
			}
			var note string
			switch {
			case errors.Is(sendErr, tmux.ErrTypedNotSent):
				note = notSentNote([]string{recipient})
			case sendErr != nil:
				return sendErr
			case sent.Delivery == "":
				note = heldNote([]string{recipient})
			case sent.Reason != "":
				note = unconfirmedNote([]string{recipient}, sent.Reason)
			}
			warnSend(cmd, note)
			return writeJSON(cmd.OutOrStdout(), struct {
				Recipient string           `json:"recipient"`
				Delivery  message.Delivery `json:"delivery"`
				Note      string           `json:"note,omitempty"`
			}{recipient, sent.Delivery, note})
		},
	}
	cmd.Flags().StringVar(&messageFile, "message-file", "", "read message from a file, or '-' for stdin")
	return cmd
}

// errReportHeld is a launcher's report that the master's pane did not take. Nothing
// was typed, so the report is not marked reported and its question stays open.
var errReportHeld = errors.New("report not delivered: the master's pane is not at its prompt (it may be showing a dialog), so nothing was typed into it")

// reportToMaster is a launcher's report to its master. A held report is an error, so
// the launcher logs it instead of dropping it.
func reportToMaster(ctx context.Context, store *state.Store, router *tmuxroute.Router, sessionID, text string) error {
	sent, err := message.NewServiceWithRouter(store, router).Report(ctx, sessionID, text)
	if err != nil {
		return err
	}
	if sent.Delivery == "" {
		return errReportHeld
	}
	return nil
}

// heldNote says what a send did not do: the keystroke fallback found the recipients'
// panes not at their prompt, so nothing was typed into them.
func heldNote(recipients []string) string {
	if len(recipients) == 1 {
		return fmt.Sprintf("Nothing was delivered to %s: its pane is not at its prompt (it may be showing a dialog), so nothing was typed into it. Send the message again later.", recipients[0])
	}
	return fmt.Sprintf("Nothing was delivered to %s: their panes are not at their prompt (they may be showing a dialog), so nothing was typed into them. Send the message again later.", strings.Join(recipients, ", "))
}

// notSentNote says a message is typed in the recipients' input boxes and went no
// further, so a sender does not send it again (tmux.ErrTypedNotSent).
func notSentNote(recipients []string) string {
	return fmt.Sprintf("The message is typed in the input box of %s but was not sent: Enter did not submit it. Do not send it again, which would add a second copy; it goes once Enter is pressed there.", strings.Join(recipients, ", "))
}

// unconfirmedNote says a submitted message was not seen to leave the input box.
func unconfirmedNote(recipients []string, reason string) string {
	note := fmt.Sprintf("The message was typed into %s and Enter pressed, but not confirmed as sent", strings.Join(recipients, ", "))
	if reason != "" {
		note += ": " + reason
	}
	return note + "."
}

// warnSend repeats a note on stderr, where a sender reads it as plain text.
func warnSend(cmd *cobra.Command, note string) {
	if note != "" {
		fmt.Fprintf(cmd.ErrOrStderr(), "warning: %s\n", note)
	}
}
