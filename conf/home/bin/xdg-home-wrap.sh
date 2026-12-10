#!/bin/sh
#
# xdg-home-wrap.sh — run a tool that hardcodes a dotdir/dotfile in $HOME with HOME
# pointed at a directory under $XDG_DATA_HOME, so those writes land there instead
# of the real $HOME. Only HOME changes: working directory, arguments and every
# other variable stay as they were (the XDG_* variables are absolute, so tools that
# honour them are unaffected).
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
ollama) home="$data/ollama" ;;
pymobiledevice3) home="$data/pymobiledevice3" ;;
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

mkdir -p "$home"
HOME="$home" exec "$real" "$@"
