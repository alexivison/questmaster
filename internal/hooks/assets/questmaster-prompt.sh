#!/bin/sh
# questmaster prompt hook v1 — managed by `questmaster hooks install`
# Generated; do not edit. Re-install via `questmaster hooks install` to refresh.
# Offers a master's blocking prompt to the app while its terminal dialog stays
# open, and runs as long as the dialog does. It prints no decision unless the
# app answers: a hook failure must never stop the agent.
SESSION_ID="$QUESTMASTER_SESSION"
case "$SESSION_ID" in
    qm-*) ;;
    *) exit 0 ;;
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
        printf '%s __AGENT__/prompt %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$log"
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
    log_hook_error "questmaster-prompt.sh: binary not found (QUESTMASTER_BIN, questmaster and qm on PATH)"
    exit 0
fi
# exec, so the signal that ends the dialog's hook reaches the process waiting.
exec "$QM_BIN" hook --session "$SESSION_ID" __AGENT__ prompt
