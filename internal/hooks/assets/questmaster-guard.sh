#!/bin/sh
# questmaster guard hook v1 — managed by `questmaster hooks install`
# Generated; do not edit. Re-install via `questmaster hooks install` to refresh.
# Runs only inside a Questmaster session. Prints the guard's verdict for the
# tool call on stdin, or {} (allow) whenever the guard cannot run: a hook
# failure must never stop the agent. Errors go to the session's hook-errors.log.
SESSION_ID="$QUESTMASTER_SESSION"
case "$SESSION_ID" in
    qm-*) ;;
    *) echo '{}'; exit 0 ;;
esac
log_hook_error() {
    case "$SESSION_ID" in *[!A-Za-z0-9_-]*) return 0 ;; esac
    (
        umask 077
        dir="${QUESTMASTER_STATE_ROOT:-$HOME/.questmaster-state}/$SESSION_ID"
        log="$dir/hook-errors.log"
        mkdir -p "$dir" || exit 0
        if [ -f "$log" ] && [ "$(($(wc -c < "$log")))" -ge 1048576 ]; then
            mv -f "$log" "$log.1"
        fi
        printf '%s __AGENT__/guard %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$log"
    ) 2>/dev/null
}
QM_BIN=""
if [ -x "$QUESTMASTER_BIN" ]; then
    QM_BIN="$QUESTMASTER_BIN"
elif command -v questmaster >/dev/null 2>&1; then
    QM_BIN="questmaster"
elif command -v qm >/dev/null 2>&1; then
    QM_BIN="qm"
fi
if [ -z "$QM_BIN" ]; then
    log_hook_error "questmaster-guard.sh: binary not found (QUESTMASTER_BIN, questmaster and qm on PATH)"
    echo '{}'
    exit 0
fi
# The binary prints one JSON line on stdout and writes to stderr only when a
# check could not run (which allows the call). Both are captured, so a clean
# run is one line that starts with { and anything else is logged and allowed.
QM_OUT=$("$QM_BIN" guard check --agent __AGENT__ --session "$SESSION_ID" 2>&1)
QM_STATUS=$?
if [ "$QM_STATUS" -eq 0 ]; then
    case "$QM_OUT" in
        '{'*'}') printf '%s\n' "$QM_OUT"; exit 0 ;;
    esac
fi
log_hook_error "questmaster-guard.sh: $QM_BIN exit $QM_STATUS: $(printf '%s' "$QM_OUT" | tr '\n' ' ' | cut -c1-2000)"
echo '{}'
