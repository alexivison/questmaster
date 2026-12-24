package tmux

import "strings"

// DashboardShellPrefix starts the name of the Battle Report's own tmux session. It is not
// state.SessionIDPrefix on purpose: the session has no manifest, and a manifest-less qm-
// name is an audit orphan.
const DashboardShellPrefix = "battle-report-"

// DashboardShellName is the Battle Report's session on the server labelled label. The label
// is part of the name so that two servers of one state root never hold the same name.
func DashboardShellName(label string) string { return DashboardShellPrefix + label }

// IsDashboardShell reports whether name is a Battle Report session.
func IsDashboardShell(name string) bool { return strings.HasPrefix(name, DashboardShellPrefix) }
