#!/usr/bin/env zsh

# Script to setup environment after Linux (or Termux) installation

readonly SCRIPT_DIR="${0:P:h}"
readonly SCRIPT_NAME="${0:P:t}"

# Prevent running as root or any privileged user (macOS numbers its users from 501)
if [[ "$OSTYPE" == darwin* ]] && (( UID < 501 )) || [[ "$OSTYPE" != darwin* ]] && (( UID < 1000 )); then
	echo "${SCRIPT_NAME}: Current UID=$UID, and this should not be run by any privileged user!"
	return 1
# Prevent infinite recursion since this script is sourced in .zshrc
elif [[ -o login ]] || [[ -o interactive ]]; then
	echo "${SCRIPT_NAME}: This script should not be run in a login or interactive shell!"
	return 2
fi

####################
# Initialization
####################

[[ "$XDG_CONFIG_HOME" == "$HOME/.local/config" ]] || XDG_CONFIG_HOME="$HOME/.local/config"
[[ "$XDG_CACHE_HOME" == "$HOME/.local/cache" ]] || XDG_CACHE_HOME="$HOME/.local/cache"
[[ -d "${XDG_CACHE_HOME}"/zsh ]] || mkdir -p "${XDG_CACHE_HOME}/zsh"

# The env stage sets this same path, whatever ZDOTDIR an earlier zsh setup exported
ZDOTDIR="${XDG_CONFIG_HOME}/zsh"
[[ "$ZDOTDIR" -ef "${SCRIPT_DIR:h}" ]] || {
	echo "${SCRIPT_NAME}: This repo has to be at $ZDOTDIR (or linked from there), not only at ${SCRIPT_DIR:h}"
	return 1
}
(( ${+ZSH_CACHE_HOME} )) || ZSH_CACHE_HOME="${XDG_CACHE_HOME}/zsh"

# Source the zsh files just to be sure. Sourcing .zshrc will autoload all custom functions
# (OMZ's terminal-title hook would otherwise print on every command of this script)
DISABLE_AUTO_TITLE=true
local zfile zfiles=(.zshenv .zprofile .zshrc .zlogin)
for zfile in ${zfiles}; do
	source "$ZDOTDIR/$zfile" || {
		echo "${SCRIPT_NAME}: Error sourcing $zfile"
		return 1
	}
done
# Drop the prompt hooks .zshrc installed (OMZ's terminal title, gpg-agent's tty
# update): they'd fire on every command of this script.
preexec_functions=() precmd_functions=()

SUDO=$(whatami Android || echo sudo)
ROOT=$(whatami Android && echo /data/data/com.termux/files/usr)

typeset -i NEEDS_RESTART=0

####################
# Functions
####################

# Each step NAME and its plan_NAME sit together in the file of their area; the
# plan protocol is described in setup/lib.zsh, which has to come first.
source "$SCRIPT_DIR/setup/lib.zsh" || return 1
for zfile in "$SCRIPT_DIR"/setup/*.zsh; do
	[[ "${zfile:t}" == lib.zsh ]] && continue
	source "$zfile" || { echo "${SCRIPT_NAME}: Error sourcing $zfile"; return 1 }
done

### Function filters

# Base functions for all platforms
typeset -ra BASE_FUNCTIONS=(install_pkgs setup_submodules setup_zsh setup_ssh setup_pass setup_git_hooks setup_xdg)
# Android functions
typeset -ra ANDROID_FUNCTIONS=(setup_termux)
# Linux functions
typeset -ra LINUX_FUNCTIONS=(setup_de setup_pulse setup_steam_xdg setup_xdg_home_wrap setup_syncthing setup_root setup_borg setup_claude setup_flatpak remove_system_flathub setup_systemd)
# Arch Linux functions
typeset -ra ARCH_FUNCTIONS=(setup_pacman)

# What each step is for. The question adds the changes from the step's plan, so
# keep lists of files, tools or packages out of here.
typeset -rA FN_DESCRIPTIONS=(
	[install_pkgs]="Install the base packages"
	[setup_submodules]="Use system-wide copies of the vendored zsh plugins and themes"
	[setup_zsh]="Make zsh follow the XDG directories"
	[setup_ssh]="Make SSH follow the XDG directories"
	[setup_pass]="Initialize the password store"
	[setup_git_hooks]="Enable this repo's pre-commit hook"
	[setup_termux]="Set up Termux"
	[setup_xdg]="Make the system follow the XDG directories"
	[setup_de]="Install extras for your desktop environment"
	[setup_pulse]="Keep PulseAudio's cookie out of \$HOME"
	[setup_steam_xdg]="Wrap Steam so it stops creating files in \$HOME"
	[setup_xdg_home_wrap]="Wrap tools that insist on creating dotdirs in \$HOME"
	[setup_syncthing]="Sync personal folders between your machines with Syncthing"
	[setup_root]="Give root a copy of this zsh environment"
	[setup_borg]="Set up Borg backups"
	[setup_claude]="Create a least-privilege user for Claude Code"
	[setup_flatpak]="Set up Flatpak for your user"
	[remove_system_flathub]="Use Flatpak for your user only"
	[setup_systemd]="Make systemd user units follow the XDG directories"
	[setup_pacman]="Install this repo's pacman hook"
)
# Steps that ask their own, more specific questions, so main doesn't ask first
typeset -ra SELF_PROMPTING=(setup_submodules setup_pass setup_syncthing)

### Main function

function main {
	local -r usage=(
		"Usage: ${SCRIPT_NAME} [OPTION...] [STEP...]"
		"\t[-h|--help]"
		"\t[-l|--list] : List the steps for this system and what each would change"
		"\t[-y|--yes]  : Don't ask; run every step whose default answer is yes"
		"\t             (steps with their own prompts still ask)"
		"\tSTEP...     : Run only these steps, in this order, without asking first"
		"\t             (steps with their own prompts still ask); the record in"
		"\t             conf/.first_init is left as it is"
		"Steps that don't apply to this system or have nothing to change are skipped."
	)
	local f_help f_list f_yes
	zparseopts -D -F -K -- {h,-help}=f_help {l,-list}=f_list {y,-yes}=f_yes || return 1
	if (( ${#f_help} )); then
		>&2 print -l $usage
		return 0
	fi

	# Gather the steps for this platform; each plan decides whether it applies
	local -a fn_to_run=($BASE_FUNCTIONS)
	if whatami Android; then
		fn_to_run+=($ANDROID_FUNCTIONS)
	else
		fn_to_run+=($LINUX_FUNCTIONS)
		whatami Arch && fn_to_run+=($ARCH_FUNCTIONS)
	fi

	local fn
	if (( ${#f_list} )); then
		local state
		for fn in ${fn_to_run}; do
			plan_step $fn
			if [[ -n "$PLAN_SKIP" ]]; then
				state="not applicable: $PLAN_SKIP"
			elif (( ! ${#PLAN} )); then
				state="already set up"
			else
				state="to do"
			fi
			print -r -- "${(r:21:)fn} $FN_DESCRIPTIONS[$fn] ($state)"
			(( ${#PLAN} )) && print -rl -- "    - "${^PLAN}
			(( ${#PLAN_NOTES} )) && print -rl -- "    ! "${^PLAN_NOTES}
		done
		return 0
	fi

	# Named steps: run only those, without main's own prompt
	if (( $# )); then
		local -a unknown=(${@:|fn_to_run}) named_failed=()
		if (( ${#unknown} )); then
			# Tell a real step for other systems from a mistyped one
			local -ra all_steps=(${(k)FN_DESCRIPTIONS})
			local -a elsewhere=(${unknown:*all_steps})
			local system=$(whatami)
			whatami Android && system=Android
			unknown=(${unknown:|all_steps})
			(( ${#elsewhere} )) && print_fn -e "Not available on this system (${system}): ${elsewhere}"
			(( ${#unknown} )) && print_fn -e "No such step: ${unknown}"
			>&2 print "Run '${SCRIPT_NAME} --list' to see the available steps."
			return 1
		fi
		for fn in "$@"; do
			plan_step $fn
			if [[ -n "$PLAN_SKIP" ]]; then
				print_fn -e "$fn doesn't apply here: $PLAN_SKIP"
				named_failed+=($fn)
				continue
			fi
			(( ${#PLAN_NOTES} )) && print_fn -w -- "${(F)PLAN_NOTES}"
			$fn || named_failed+=($fn)
		done
		if (( ${#named_failed} )); then
			print_fn -e "Failed: ${named_failed}"
			return 1
		fi
		echo "${SCRIPT_NAME}: Done: $*"
		(( NEEDS_RESTART )) && echo "${SCRIPT_NAME}: Restart your system for changes to take effect."
		return 0
	fi

	# Without anyone to answer, every question would count as a "no" and the setup as done
	if [[ ! -t 0 ]] && (( ! ${#f_yes} )); then
		print_fn -e "There's no terminal to answer the questions from. Run this in one, or pass -y to run every step whose default answer is yes"
		return 1
	fi

	# Plans are made one at a time, right before asking: a step can change what
	# later ones have to do (install_pkgs installs flatpak, for example).
	local question
	local -a lines
	local -i fn_total=0 fn_completed=0
	local -a fn_done=() fn_declined=() fn_failed=() fn_blocked=()
	for fn in ${fn_to_run}; do
		plan_step $fn
		if [[ -n "$PLAN_SKIP" ]]; then
			[[ "$PLAN_SKIP" == needs\ * ]] && fn_blocked+=("$fn: $PLAN_SKIP")
			continue
		fi
		(( fn_total++ ))
		if (( ! ${#PLAN} )); then
			(( ${#PLAN_NOTES} )) && print_fn -w -- "${(F)PLAN_NOTES}"
			fn_done+=($fn)
			continue
		fi

		# A declined step counts as completed, so the "not initialized" warning in
		# zstages/rc/00-init.zsh stays quiet.
		if (( ${SELF_PROMPTING[(Ie)$fn]} )); then
			(( ${#PLAN_NOTES} )) && print_fn -w -- "${(F)PLAN_NOTES}"
		else
			lines=("$FN_DESCRIPTIONS[$fn] ($fn):" "  - "${^PLAN} "  ! "${^PLAN_NOTES})
			question="${(F)lines}"
			if (( ${#f_yes} )); then
				print -r -- "$question"
				[[ "$PLAN_DEFAULT" == y ]] || { fn_declined+=($fn); continue }
			else
				ask -B -d $PLAN_DEFAULT "$question"$'\n'"Proceed?" || { fn_declined+=($fn); continue }
			fi
		fi
		$fn || fn_failed+=($fn)
	done
	(( fn_completed = fn_total - ${#fn_failed} ))

	echo "$fn_completed/$fn_total" > "$SCRIPT_DIR/.first_init"

	# Mini report
	(( ${#fn_done} )) && echo "${SCRIPT_NAME}: Already set up: ${fn_done}"
	(( ${#fn_declined} )) && echo "${SCRIPT_NAME}: Skipped: ${fn_declined} (run one later with: zsh $SCRIPT_DIR/$SCRIPT_NAME STEP)"
	(( ${#fn_blocked} )) && print -rl -- "${SCRIPT_NAME}: Not possible yet:" "  - "${^fn_blocked}
	if (( $NEEDS_RESTART )); then
		echo "${SCRIPT_NAME}: Restart your system for changes to take effect."
	fi
	if (( ${#fn_failed} )); then
		print_fn -w "$fn_completed/$fn_total steps completed. Failed: ${fn_failed}"
		return 1
	fi
	echo "${SCRIPT_NAME}: Setup completed successfully."
	[[ -d "$ZDOTDIR/user" ]] || \
		echo "${SCRIPT_NAME}: For your own settings and overrides, see $ZDOTDIR/conf/user.example/README.md"
}

####################
# Main
####################

main "$@"
