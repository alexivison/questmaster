#!/bin/sh
# questmaster prompt hook v1 — managed by `questmaster hooks install`
# Generated; do not edit. Re-install via `questmaster hooks install` to refresh.
# Offers a master's blocking prompt to the app while its terminal dialog stays
# open, and runs as long as the dialog does. It prints no decision unless the
# app answers, and always exits 0, since Claude reads exit 2 as a denial: a hook
# failure must never stop the agent. Where it does nothing it still reads its
# input, so that Claude can finish writing it.
SESSION_ID="$QUESTMASTER_SESSION"
case "$SESSION_ID" in
    qm-*) ;;
    *)
        cat > /dev/null 2>&1
        exit 0
        ;;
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
    cat > /dev/null 2>&1
    exit 0
fi
# Run as a child, so that no way it dies becomes this script's exit status. The
# signal that ends the dialog's hook is passed on to it.
child=""
ended=""
end_child() {
    ended=1
    [ -n "$child" ] && kill -TERM "$child" 2>/dev/null
}
trap end_child HUP INT QUIT TERM
# A background command reads /dev/null unless it is handed its input.
exec 3<&0
QUESTMASTER_HOOK_PARENT="$PPID" QUESTMASTER_HOOK_SCRIPT="$$" "$QM_BIN" hook --session "$SESSION_ID" __AGENT__ prompt <&3 3<&- &
child=$!
exec 3<&-
[ -n "$ended" ] && kill -TERM "$child" 2>/dev/null
# A trapped signal cuts wait short, so wait until the child is gone.
while :; do
    wait "$child" 2>/dev/null
    status=$?
    kill -0 "$child" 2>/dev/null || break
done
if [ "$status" -ne 0 ] && [ -z "$ended" ]; then
    log_hook_error "questmaster-prompt.sh: hook exited $status"
fi
exit 0
