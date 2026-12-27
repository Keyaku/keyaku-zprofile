#!/data/data/com.termux/files/usr/bin/sh
# Claude Code `Stop` hook: posts an Android notification when a turn finishes.
# Registered by `termux_claude_notify on` (android.plugin.zsh). Reads the hook's
# JSON on stdin. Always exits 0 and prints nothing, so it can't disturb Claude.

[ -n "$TERMUX_VERSION" ] || exit 0
command -v termux-notification >/dev/null 2>&1 || exit 0
command -v jq >/dev/null 2>&1 || exit 0

input=$(cat)
field() { printf '%s' "$input" | jq -r "$1" 2>/dev/null; }

session=$(field '.session_id // "default"')
project=$(field '.cwd // "" | split("/") | last // ""')
# First 200 characters of the reply, on a single line
text=$(field '.last_assistant_message // "" | gsub("[[:space:]]+"; " ") | .[:200]')

# One notification per session: a new turn replaces the previous one.
# Tapping it brings Termux to the front (actions run without our $PATH).
termux-notification \
	--id "claude-${session:-default}" \
	--group claude-code \
	--title "Claude Code${project:+: $project}" \
	--content "${text:-Turn finished}" \
	--action "${PREFIX:-/data/data/com.termux/files/usr}/bin/am start -n com.termux/.app.TermuxActivity" \
	>/dev/null 2>&1 </dev/null
exit 0
