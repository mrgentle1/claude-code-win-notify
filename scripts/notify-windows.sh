#!/bin/bash
# Claude Code → Windows 11 Taskbar Notification (WSL + BurntToast)
# This file should be copied to ~/.claude/notify-windows.sh

# ── Configuration ──────────────────────────────────────────────
# Windows path to the scripts directory (where .ps1 files live)
# Update this to match where you placed the scripts folder.
SCRIPTS_DIR='C:\Users\<USERNAME>\claude-notify\scripts'
# ───────────────────────────────────────────────────────────────

INPUT=$(cat)
TITLE=$(echo "$INPUT" | jq -r '.notification_type // "Notification"')
MESSAGE=$(echo "$INPUT" | jq -r '.message // ""' | cut -c1-256)

# Detect terminal/IDE type for window focus
if [ -n "$WT_SESSION" ]; then
    PROC_NAME="WindowsTerminal"
elif [ "$TERM_PROGRAM" = "vscode" ] || [ -n "$VSCODE_PID" ]; then
    PROC_NAME="Code"
elif [ "$TERMINAL_EMULATOR" = "JetBrains-JediTerm" ]; then
    PROC_NAME="idea64"
else
    # Unknown terminal — scripts will auto-detect via parent process chain
    PROC_NAME=""
fi

GROUP_KEY="${PROC_NAME:-Unknown}"
TOKEN="CNOT_${EPOCHREALTIME//./_}_$$"

# Set terminal title with token (for Windows Terminal multi-window identification)
printf '\e]0;%s\a' "$TOKEN" > /dev/tty 2>/dev/null || true

# Toast notification (click brings terminal to foreground)
powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File \
    "$SCRIPTS_DIR\\toast-focus.ps1" \
    -Title "$TITLE" -Message "$MESSAGE" -ProcessName "$PROC_NAME" -Token "$TOKEN" &

# Taskbar badge + flash
powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File \
    "$SCRIPTS_DIR\\taskbar-flash.ps1" \
    -GroupKey "$GROUP_KEY" -ProcessName "$PROC_NAME" -Token "$TOKEN" &

# Restore terminal title after token has been picked up
{ sleep 5; printf '\e]0;\a' > /dev/tty 2>/dev/null || true; } &
