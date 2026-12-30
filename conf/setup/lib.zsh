# Shared by every step: the plan protocol, system checks and safe system-file edits.
# Sourced by conf/first_init.zsh; not meant to run on its own.

### Plans
#
# Every step NAME has a plan_NAME function that looks at the system without
# changing it and says what the step would do. main shows that when asking, and
# doesn't ask at all when there's nothing to do. A plan sets:
#   PLAN          one line per pending change (empty: already set up)
#   PLAN_SKIP     why the step doesn't apply to this system (empty: it does)
#   PLAN_DEFAULT  the default answer, y or n
#   PLAN_NOTES    warnings to show along with the question
typeset -a PLAN PLAN_NOTES
typeset PLAN_SKIP PLAN_DEFAULT

function plan_step {
	PLAN=() PLAN_NOTES=() PLAN_SKIP="" PLAN_DEFAULT=y
	# Find what earlier steps installed: zsh only fills $commands once
	rehash
	plan_$1
}

### System checks

# True when a desktop environment is installed. Looks for its session files, since
# $XDG_CURRENT_DESKTOP is missing over SSH, and a headless system can still have
# graphical.target as its default.
function has_desktop {
	[[ -n "$XDG_CURRENT_DESKTOP" ]] && return 0
	local -a sessions=(/usr/share/{wayland-sessions,xsessions}/*.desktop(N))
	(( ${#sessions} ))
}

function has_kde {
	[[ ":$XDG_CURRENT_DESKTOP:" == *:KDE:* ]] || (( ${+commands[plasmashell]} ))
}

# True on SteamOS and on systems that boot into its Game Mode session (Bazzite,
# ChimeraOS, CachyOS Handheld...), recognized by the commands Steam calls there.
function is_steamos {
	whatami SteamOS Bazzite ChimeraOS HoloISO SteamFork \
		|| (( ${+commands[steamos-session-select]} || ${+commands[steamos-update]} ))
}

# True when the system comes as an image that updates replace as a whole, so
# packages installed into it fail to install or don't last.
function is_image_based {
	[[ -e /run/ostree-booted ]] || whatami SteamOS
}

# Makes "no" the default for a step that installs into the system image
function plan_image_default {
	is_image_based || return 0
	PLAN_DEFAULT=n
	PLAN_NOTES+=("This system is updated as a whole image: installing into it may fail, or be undone by the next update")
}

# True when sudo works without asking for a password right now. Plans must never
# ask for one.
function can_sudo {
	[[ -n "$SUDO" ]] && sudo -n true 2>/dev/null
}

# Without sudo (e.g. a Debian installed with a root password), makes a step that
# has to write as root not apply. Termux needs neither.
function plan_needs_root {
	[[ -z "$SUDO" ]] || (( ${+commands[sudo]} )) && return 0
	PLAN=() PLAN_SKIP="needs root, and sudo isn't installed"
	return 1
}

# For steps that copy with rsync, one of the base packages
function plan_needs_rsync {
	(( ${+commands[rsync]} )) && return 0
	PLAN=() PLAN_SKIP="needs rsync (see install_pkgs)"
	return 1
}

# Record of what was installed where only root can look, so that plans can tell
# without a sudo password: `KEY<tab>checksum of the sources`
readonly INSTALLED_RECORD="${XDG_STATE_HOME:-$HOME/.local/state}/zsh/first_init.tsv"

function record_line { print -r -- "$1"$'\t'"$(cat -- "${@:2}" | cksum)" }  # KEY SOURCE...

function record_value {  # KEY VALUE
	local -a lines=()
	[[ -f "$INSTALLED_RECORD" ]] && lines=("${(@f)$(<"$INSTALLED_RECORD")}")
	lines=("${(@)lines:#$1$'\t'*}" "$1"$'\t'"$2")
	mkdir -p "${INSTALLED_RECORD:h}" && print -rl -- ${lines} >| "$INSTALLED_RECORD"
}

function record_installed { record_value "$1" "${"$(record_line "$@")"#*$'\t'}" }

function recorded_installed {
	[[ -f "$INSTALLED_RECORD" ]] && \grep -qxF -- "$(record_line "$@")" "$INSTALLED_RECORD"
}

# Succeeds when system file DST has every setting of file SRC, fails with 1 when
# it doesn't. When DST can't be read without a sudo password, goes by the record.
function sys_file_has {
	local -r src=$1 dst=$2
	if [[ -f "$dst" && -r "$dst" ]]; then
		file_contents_in -q "$src" "$dst"
		return
	fi
	if can_sudo; then
		sudo -n test -f "$dst" || return 1
		local -r tmp=$(mktemp)
		sudo -n cat "$dst" > "$tmp"
		file_contents_in -q "$src" "$tmp"
		local -ri retval=$?
		rm -f "$tmp"
		return retval
	fi
	# Only a parent directory this user can search proves that DST is missing
	[[ ! -e "$dst" && ( -x "${dst:h}" || ! -e "${dst:h}" ) ]] && return 1
	recorded_installed "$dst" "$src"
}

# Sets reply to the files of directory SRC that directory DST lacks or has with
# other settings, as paths relative to them
function sys_dir_missing {
	local -r src=$1 dst=$2
	local file
	reply=()
	for file in "$src"/**/*(.DN); do
		sys_file_has "$file" "$dst/${file#$src/}" || reply+=("${file#$src/}")
	done
}

# Runs CMD as root, creating files others can read whatever this user's umask is
# (sudo keeps it)
function as_root { ( umask 022; $SUDO "$@" ) }

# Sets REPLY to a warning suffix when a file about to be installed at DST exists
function replaces_note {
	REPLY=""
	if [[ -e "$1" ]] || { can_sudo && sudo -n test -e "$1" }; then
		REPLY=" (replaces the current one, kept as ${1:t}.bak)"
	fi
}

# Installs FILES (relative paths) from directory SRC into DST as root, and only
# those. A file already there is kept as FILE.bak.
function sys_install {
	local -r src=$1 dst=$2
	local file
	shift 2
	as_root mkdir -p "$dst" || return 1
	print -rl -- "$@" | as_root rsync -rcq --chmod=D755,F644 --backup --suffix=.bak --files-from=- "$src/" "$dst" || return 1
	for file in "$@"; do
		record_installed "$dst/$file" "$src/$file"
	done
}
