#!/bin/sh
#
# xdg-home-wrap.sh — run a tool that hardcodes a dotdir/dotfile in $HOME with HOME
# pointed at a directory under $XDG_DATA_HOME, so those writes land there instead
# of the real $HOME. Only HOME changes: working directory, arguments and every
# other variable stay as they were (the XDG_* variables are absolute, so tools that
# honour them are unaffected). npm needs no other HOME: it only gets the variables
# that point it at the XDG npmrc, for callers without the zsh environment (systemd
# units and what they start).
#
# Install: symlink this script into ~/.local/bin under the tool's name
# (setup_xdg_home_wrap in conf/first_init.zsh does it). ~/.local/bin precedes
# /usr/bin in the session PATH, so GUI apps and scripts go through it too. The
# wrapper runs the next executable of the same name found in PATH, or the tool's
# known install path when it is not in PATH.
#
# POSIX sh: it must work from any caller, without the zsh environment.

data="${XDG_DATA_HOME:-$HOME/.local/share}"
android="${ANDROID_ROOT:-$data/android}"
name="${0##*/}"
fallback=""
home=""
# What `ollama launch` can start; keep in sync with the case below.
agents="claude codex opencode pi droid copilot cline qwen kimi"

# Tool -> fake HOME. Each tool then writes <fake HOME>/.<its dotdir>.
case "$name" in
adb|fastboot)
	home="$android"
	fallback="${ANDROID_HOME:-$android/sdk}/platform-tools/$name"
	;;
emulator)
	# Also keeps ~/.emulator_console_auth_token out of $HOME.
	home="$android"
	fallback="${ANDROID_HOME:-$android/sdk}/emulator/emulator"
	;;
ollama)
	home="$data/ollama"
	# `ollama launch` (and the menu a bare `ollama` shows) starts coding agents, which
	# need the real HOME: it finds them as links to this script, which puts it back.
	# Only installed ones are linked, since ollama offers to install what it can't find.
	if [ "${1:-launch}" = launch ]; then
		shims="$home/launch-shims"
		self=$(readlink -f "$0")
		mkdir -p "$shims"
		for t in $agents; do
			if command -v "$t" >/dev/null; then ln -sfn "$self" "$shims/$t"; else rm -f "$shims/$t"; fi
		done
		export XDG_HOME_WRAP_REAL="${XDG_HOME_WRAP_REAL:-$HOME}"
		PATH="$shims:$PATH"
	fi
	;;
pymobiledevice3) home="$data/pymobiledevice3" ;;
# The other mega-* commands are scripts around mega-exec, which starts the server.
mega-cmd|mega-cmd-server|mega-exec) home="$data/megaCmd" ;;
cloudflared)
	home="$data/cloudflared"
	# It logs in through xdg-open, and a browser needs the real HOME: the xdg-open
	# in xdg-home-wrap.d is this script again, and puts it back.
	export XDG_HOME_WRAP_REAL="${XDG_HOME_WRAP_REAL:-$HOME}"
	PATH="$(dirname "$(readlink -f "$0")")/xdg-home-wrap.d:$PATH"
	;;
xdg-open|claude|codex|opencode|pi|droid|copilot|cline|qwen|kimi)
	home="${XDG_HOME_WRAP_REAL:-$HOME}"
	unset XDG_HOME_WRAP_REAL
	PATH="${PATH#"${0%/*}:"}"
	;;
npm|npx)
	# The npmrc refers to these, so they must be set.
	export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
	export XDG_DATA_HOME="$data"
	export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
	export NPM_CONFIG_USERCONFIG="${NPM_CONFIG_USERCONFIG:-$XDG_CONFIG_HOME/npm/.npmrc}"
	;;
*)
	echo "xdg-home-wrap: no HOME mapping for '$name'" >&2
	exit 127
	;;
esac

# Next $name in PATH that is not this wrapper.
self=$(readlink -f "$0")
real=""
IFS=:
for d in $PATH; do
	[ -n "$d" ] && [ -x "$d/$name" ] || continue
	[ "$(readlink -f "$d/$name")" = "$self" ] && continue
	real="$d/$name"
	break
done
unset IFS
[ -z "$real" ] && [ -x "$fallback" ] && real="$fallback"
if [ -z "$real" ]; then
	echo "xdg-home-wrap: $name not found" >&2
	exit 127
fi

[ -n "$home" ] || exec "$real" "$@"
mkdir -p "$home"
HOME="$home" exec "$real" "$@"
