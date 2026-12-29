#!/usr/bin/env zsh

# Script to setup environment after Linux (or Termux) installation

readonly SCRIPT_DIR="${0:P:h}"
readonly SCRIPT_NAME="${0:P:t}"

# Prevent running as root or any privileged user
if (( $UID < 1000 )); then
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

(( ${+ZDOTDIR} )) || ZDOTDIR="${XDG_CONFIG_HOME}/zsh"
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

function record_installed {
	local -r line="$(record_line "$@")"
	local -a lines=()
	[[ -f "$INSTALLED_RECORD" ]] && lines=("${(@f)$(<"$INSTALLED_RECORD")}")
	lines=("${(@)lines:#$1$'\t'*}" "$line")
	mkdir -p "${INSTALLED_RECORD:h}" && print -rl -- ${lines} >| "$INSTALLED_RECORD"
}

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

### Setup functions

# Sets reply to the base packages for this system
function base_pkgs {
	reply=(rsync patch git zsh wget curl vim fastfetch)
	if whatami Android; then
		reply+=(getconf mount-utils)
	elif whatami Arch && has_desktop; then
		reply+=(ttf-meslo-nerd flatpak plymouth power-profiles-daemon)
	fi
}

function plan_install_pkgs {
	local -a reply missing
	local manager
	manager=$(pkg-install --which 2>/dev/null) || { PLAN_SKIP="no supported package manager found"; return }
	base_pkgs
	missing=(${(f)"$(pkg-install --missing ${reply})"})
	(( ${#missing} )) || return 0
	[[ "$manager" == brew ]] || plan_needs_root || return 0
	PLAN=("Refresh and upgrade the whole system first" "Install with $manager: ${missing}")
	plan_image_default
}

# Installs system packages through pkg-install (lib/interactive/packages.zsh),
# which picks the package manager and skips what's already installed. The
# system is only refreshed and upgraded when something is actually missing.
function install_pkgs {
	local -a reply
	base_pkgs
	pkg-install -u -y ${reply}
}

# Sets REPLY to the system-wide zshenv: the existing one, else where this
# system's zsh keeps its files
function system_zshenv {
	local -a found=("$ROOT"/etc/zsh/zshenv(N) "$ROOT"/etc/zshenv(N))
	if (( ${#found} )); then
		REPLY=$found[1]
	elif [[ -d "$ROOT"/etc/zsh ]]; then
		REPLY="$ROOT"/etc/zsh/zshenv
	else
		REPLY="$ROOT"/etc/zshenv
	fi
}

function plan_setup_zsh {
	local REPLY
	system_zshenv
	sys_file_has "$ZDOTDIR/conf/etc/zsh/zshenv" "$REPLY" && return 0
	PLAN=("Set XDG_CONFIG_HOME, XDG_CACHE_HOME and ZDOTDIR in $REPLY, for every user: zsh then reads its files from ~/.local/config/zsh instead of ~")
	local -a own=("$HOME"/.{zshenv,zprofile,zshrc,zlogin,zlogout}(N))
	(( ${#own} )) && PLAN_NOTES+=("zsh won't read these anymore; move what you need from them into $ZDOTDIR/user: ${own}")
	plan_needs_root
}

# Sets up zsh system-wide to follow the XDG Base Directory Specification
function setup_zsh {
	local REPLY
	system_zshenv
	local -r zshenv=$REPLY
	sys_file_has "$ZDOTDIR/conf/etc/zsh/zshenv" "$zshenv" && return 0

	# Appended, so the distro's own lines stay and ours win
	{ [[ -s "$zshenv" ]] && print; <"$ZDOTDIR/conf/etc/zsh/zshenv" } | as_root tee -a "$zshenv" >/dev/null || return 1
	NEEDS_RESTART=1
	print_fn -s "Added the zsh variables to $zshenv"
}

# sshd (StrictModes) ignores authorized_keys when the file, or any folder from it
# up to $HOME, is writable by group or others. Some distros (e.g. Raspberry Pi OS)
# create ~/.config that way, which locks the user out once the keys live under it.
function loose_ssh_paths {
	local -a targets=(
		"$HOME" "$HOME/.local" "$XDG_CONFIG_HOME"
		{"$XDG_CONFIG_HOME/ssh","$HOME/.ssh"}{,/authorized_keys}
	)
	# `-` follows symlinks, whose own mode is always 777
	local -aU loose=(${^targets}(N-f:g+w:) ${^targets}(N-f:o+w:))
	reply=(${loose})
}

function fix_ssh_modes {
	local -a reply
	loose_ssh_paths
	(( ${#reply} )) || return 0
	chmod go-w ${reply} \
		&& print_fn -i "Removed group/other write access so sshd accepts your keys: ${reply} (undo with: chmod g+w)"
}

function plan_setup_ssh {
	[[ -d "$ROOT"/etc/ssh ]] || { PLAN_SKIP="OpenSSH isn't installed"; return }
	local -a reply
	loose_ssh_paths
	(( ${#reply} )) && PLAN+=("Remove group/other write access, which makes sshd ignore your keys: ${reply}")
	sys_dir_missing "$ZDOTDIR/conf/etc/ssh" "$ROOT"/etc/ssh
	(( ! ${#reply} )) || { plan_needs_root && plan_needs_rsync } || return 0
	local file REPLY
	for file in ${reply}; do
		replaces_note "$ROOT/etc/ssh/$file"
		case $file in
		ssh_config.d/* )  PLAN+=("$ROOT/etc/ssh/$file: ssh reads its keys, known hosts and config.d from \$XDG_CONFIG_HOME/ssh$REPLY") ;;
		sshd_config.d/* )
			PLAN+=("$ROOT/etc/ssh/$file: sshd refuses passwords and root logins, and reads authorized_keys from \$XDG_CONFIG_HOME/ssh or ~/.ssh$REPLY")
			# sshd keeps the first value it reads, and reads these in order
			local -a earlier=() list=(sh -c 'cd "$1" && for f in *.conf; do [ "$f" \< 99-user.conf ] && grep -Eils "^[[:space:]]*(PasswordAuthentication|PermitRootLogin)[[:space:]]+yes" "$f"; done' sh "$ROOT/etc/ssh/sshd_config.d")
			if can_sudo; then
				earlier=(${(f)"$(sudo -n "${list[@]}" 2>/dev/null)"})
			else
				earlier=(${(f)"$("${list[@]}" 2>/dev/null)"})
				local -a hidden=("$ROOT"/etc/ssh/sshd_config.d/*.conf(N^R))
				hidden=(${(M)hidden:#*/([0-8]*|9[0-8]*)})
				[[ -n "$SUDO" && -d "$ROOT"/etc/ssh/sshd_config.d ]] && { (( ${#hidden} )) || [[ ! -r "$ROOT"/etc/ssh/sshd_config.d ]] } \
					&& PLAN_NOTES+=("Files in $ROOT/etc/ssh/sshd_config.d that only root can read may still allow passwords; check with: sudo sshd -T | grep -i passwordauth")
			fi
			(( ${#earlier} )) && PLAN_NOTES+=("sshd still allows passwords or root logins, since this comes first: ${earlier}")
			local -a keys=({"$XDG_CONFIG_HOME/ssh","$HOME/.ssh"}/authorized_keys(N-.L+0))
			if (( ! ${#keys} )); then
				PLAN_NOTES+=("You have no authorized_keys: without passwords, nobody can log in to this machine over SSH")
				[[ -n "$SSH_CONNECTION" ]] && PLAN_DEFAULT=n
			fi
		;;
		* )               PLAN+=("$ROOT/etc/ssh/$file$REPLY") ;;
		esac
	done
}

# Sets up SSH system-wide to follow the XDG Base Directory Specification
function setup_ssh {
	fix_ssh_modes || return 1

	local -a reply
	sys_dir_missing "$ZDOTDIR/conf/etc/ssh" "$ROOT"/etc/ssh
	(( ${#reply} )) || return 0
	sys_install "$ZDOTDIR/conf/etc/ssh" "$ROOT"/etc/ssh ${reply} \
		&& print_fn -s "Installed in $ROOT/etc/ssh: ${reply}" || return 1
	[[ -n "${(M)reply:#sshd_config.d/*}" ]] || return 0
	NEEDS_RESTART=1
	print_fn -i "A running sshd keeps its old settings until it restarts"
}

# Sets reply to the vendored repos that are also installed system-wide and that
# the user hasn't switched on or off yet
function system_submodules {
	local name REPLY
	reply=()
	for name in zsh-syntax-highlighting powerlevel10k; do
		zstyle -s ":zprofile:submodules:$name" enabled REPLY && continue
		_zsubmodule_system_path $name && reply+=($name)
	done
}

function plan_setup_submodules {
	local -a reply
	system_submodules
	(( ${#reply} )) && PLAN=("Choose between the system-wide and the vendored copy of: ${reply}")
}

# Offers to use distro-installed copies of zsh-syntax-highlighting and
# powerlevel10k instead of their vendored clones, recording each choice in
# $ZDOTDIR/user/settings.zsh.
function setup_submodules {
	local name choice
	local -a reply
	local -A sm_paths=(
		[zsh-syntax-highlighting]=vendor/plugins/zsh-syntax-highlighting
		[powerlevel10k]=vendor/themes/powerlevel10k
	)
	system_submodules
	for name in ${reply}; do
		_zsubmodule_system_path $name || continue
		choice=--on
		ask -B -d y "$name is installed system-wide ($REPLY). Use it instead of the vendored copy?" && choice=--off

		mkdir -p "$ZDOTDIR/user" && print -r -- "zsubmod $choice $name" >> "$ZDOTDIR/user/settings.zsh" || return 1
		zsubmod $choice $name
		if [[ "$choice" == --off ]]; then
			print_fn -s "Disabled the vendored $name in $ZDOTDIR/user/settings.zsh"
			print_fn -i "To free its disk space: rm -rf \"\$ZDOTDIR/$sm_paths[$name]\""
		else
			print_fn -i "Keeping the vendored $name (recorded in $ZDOTDIR/user/settings.zsh)"
		fi
	done
	return 0
}

function plan_setup_pass {
	command-has -a pass gpg || { PLAN_SKIP="pass or gpg isn't installed"; return }
	local -r store="${PASSWORD_STORE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/password-store}"
	[[ -f "$store/.gpg-id" ]] && return 0
	[[ -n "$(gpg --list-secret-keys --with-colons 2>/dev/null)" ]] \
		|| { PLAN_SKIP="no GPG secret key found (create one with 'gpg --full-generate-key')"; return }
	PLAN=("Initialize the password store at $store with one of your GPG keys")
}

# Initializes the password store with one of the user's existing GPG secret keys
# (key creation is left to the user: `gpg --full-generate-key`).
function setup_pass {
	local -r store="${PASSWORD_STORE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/password-store}"
	if [[ -f "$store/.gpg-id" ]]; then
		print_fn -i "Password store already initialized at $store"
		return 0
	fi

	# Collect each secret key's fingerprint and first user ID from the colon
	# listing: `sec` opens a key, its first `fpr` is the primary fingerprint,
	# its first `uid` field 10 is the user ID.
	local -a fprs uids
	local line in_sec=0 want_fpr=0 want_uid=0
	local -a fields
	while IFS= read -r line; do
		fields=("${(@s.:.)line}")
		case $fields[1] in
		sec ) in_sec=1 want_fpr=1 want_uid=1 ;;
		ssb ) in_sec=0 ;;
		fpr ) (( in_sec && want_fpr )) && { fprs+=("$fields[10]"); want_fpr=0 } ;;
		uid ) (( in_sec && want_uid )) && { uids+=("$fields[10]"); want_uid=0 } ;;
		esac
	done < <(gpg --list-secret-keys --with-colons 2>/dev/null)

	if (( ! ${#fprs} )); then
		print_fn -w "No GPG secret key found; skipping password store setup (create one with 'gpg --full-generate-key')"
		return 0
	fi

	print_fn -i "Available GPG secret keys:"
	local -i i
	local -a choice_opts=()
	for (( i=1; i<=${#fprs}; i++ )); do
		printf '  %d) %s  %s\n' $i "$fprs[$i]" "$uids[$i]"
		choice_opts+=(-o $i)
	done

	ask -d s ${choice_opts} -o s \
		-p "Initialize the password store at $store with which key? (s to skip)" || return 1
	[[ "$REPLY" == s ]] && return 0

	pass init "$fprs[$REPLY]" || { print_fn -e "pass init failed"; return 1; }
	print_fn -s "Password store initialized with key $fprs[$REPLY]"
}

function plan_setup_pulse {
	(( ${+commands[pulseaudio]} || ${+commands[pactl]} )) || { PLAN_SKIP="PulseAudio's tools aren't installed"; return }
	local -r conf="$XDG_CONFIG_HOME/pulse/client.conf"
	[[ -f "$conf" ]] && \grep -Eq '^[[:space:]]*cookie-file[[:space:]]*=' "$conf" && return 0
	PLAN=("Set cookie-file to $XDG_CONFIG_HOME/pulse/cookie in $conf")
}

# Points PulseAudio clients at the XDG cookie path (PULSE_COOKIE from the
# pulseaudio extension) through the per-user client.conf, for clients that start
# without the session environment. Per-user because the path is this user's.
function setup_pulse {
	local -r conf="$XDG_CONFIG_HOME/pulse/client.conf"
	local -r cookie="$XDG_CONFIG_HOME/pulse/cookie"
	[[ -f "$conf" ]] && \grep -Eq '^[[:space:]]*cookie-file[[:space:]]*=' "$conf" && return 0
	mkdir -p "${conf:h}" && print -r -- "cookie-file = $cookie" >> "$conf" || return 1
	print_fn -s "PulseAudio clients now read their cookie from $cookie"
}

# Sets reply to the command that runs Syncthing's CLI
function syncthing_cmd {
	if command-has syncthing; then
		reply=(syncthing)
	elif command-has flatpak && flatpak info com.github.zocker_160.SyncThingy &>/dev/null; then
		reply=(flatpak run --command=syncthing com.github.zocker_160.SyncThingy)
	else
		return 1
	fi
}

# Sets reply to the folders to sync: ID, label and directory of each
function syncthing_folders {
	reply=(zsh-user "zsh user overlay" "$ZDOTDIR/user")
	[[ -n "$GNUPGHOME" ]] && reply=(gnupg-home "GNUPGHOME" "$GNUPGHOME" ${reply})
	[[ -n "$SSH_HOME" ]] && reply=(ssh-config "SSH" "$SSH_HOME" ${reply})
}

# Prints the shared ignore rules of folder ID, built from conf/syncthing/
function syncthing_ignores {
	local -r templates="$ZDOTDIR/conf/syncthing"
	print -r -- "// Generated by first_init.zsh from conf/syncthing/ in the zsh repo; edit there."
	print -r -- "// Synced to every peer; included by each peer's own .stignore."
	print
	<"$templates/$1.stignore"
	print
	<"$templates/common.stignore"
}

# Sets REPLY to what's left to do for folder ID at DIR, given the CLI command:
# "add", "ignores", "elsewhere PATH" (registered with another path: left alone),
# "git" (its own git working copy, so something else syncs it: left alone) or nothing
function syncthing_folder_state {
	local -r id=$1 dir=${2:A}
	shift 2
	local -a existing=(${(f)"$("$@" cli config folders list 2>/dev/null)"})
	REPLY=add
	[[ -e "$dir/.git" ]] && REPLY=git
	(( ${existing[(Ie)$id]} )) || return 0
	local current=$("$@" cli config folders "$id" path get)
	current=${current/#\~/$HOME}
	if [[ "${current:A}" != "$dir" ]]; then
		REPLY="elsewhere $current"
	elif [[ "$(syncthing_ignores $id)" != "$(cat "$dir/.stglobalignore" 2>/dev/null)" ]] \
		|| ! \grep -qxF '#include .stglobalignore' "$dir/.stignore" 2>/dev/null; then
		REPLY=ignores
	else
		REPLY=""
	fi
}

# Sets reply to the private keys Syncthing would send to the peers: those outside
# keys/ that don't use the default id_* names
function syncthing_exposed_keys {
	reply=()
	[[ -d "$SSH_HOME" ]] || return 0
	local f first_line
	for f in "$SSH_HOME"/**/*(.N); do
		[[ "$f" == "$SSH_HOME"/keys/* || "${f:t}" == id_* ]] && continue
		read -r first_line < "$f" 2>/dev/null || continue
		[[ "$first_line" == "-----BEGIN "*"PRIVATE KEY-----" ]] && reply+=("$f")
	done
	return 0
}

function plan_setup_syncthing {
	local -a reply st
	syncthing_cmd || { PLAN_SKIP="Syncthing isn't installed"; return }
	st=(${reply})
	"${st[@]}" cli config folders list &>/dev/null \
		|| { PLAN_SKIP="Syncthing isn't running; start it and run this step again"; return }
	local id label dir REPLY
	local -a in_git=()
	local -i ssh_synced=1
	syncthing_folders
	for id label dir in "${reply[@]}"; do
		syncthing_folder_state $id "$dir" ${st}
		case $REPLY in
		add )         PLAN+=("Sync $label ($dir) as folder '$id'") ;;
		ignores )     PLAN+=("Update the ignore rules of folder '$id' in $dir") ;;
		git )         in_git+=("$dir"); [[ "$id" == ssh-config ]] && ssh_synced=0 ;;
		elsewhere* )  PLAN_NOTES+=("Syncthing folder '$id' points at ${REPLY#elsewhere }, not $dir; leaving it alone") ;;
		esac
	done
	if (( ${#in_git} )); then
		PLAN_NOTES+=("Already synced through git, so left alone: ${in_git}")
		(( ! ${#PLAN} && ${#in_git} == ${#reply} / 3 )) && { PLAN_SKIP="its folders are already synced through git"; return }
	fi
	# Only a problem once the SSH folder is, or is about to be, synced
	(( ssh_synced )) || return 0
	syncthing_exposed_keys
	(( ${#reply} )) && PLAN_NOTES+=("Private keys outside $SSH_HOME/keys/ sync to your peers; move them there: ${reply}")
	return 0
}

# Registers this repo's Syncthing folders (SSH, GnuPG, the user/ overlay) under
# fixed folder IDs, so peers that run this too get the same folders offered, and
# installs their ignore rules from conf/syncthing/. Syncthing never syncs
# .stignore itself, so it only holds `#include .stglobalignore` plus rules local
# to this machine; the generated .stglobalignore is a normal file and syncs.
# Pairing devices and sharing folders with them stays manual (Syncthing GUI).
function setup_syncthing {
	local -a reply st
	syncthing_cmd || return 1
	st=(${reply})

	# Writes DIR/.stglobalignore from the templates and, unless it already
	# includes it, rewrites DIR/.stignore to include it, keeping any old rules
	# the templates don't have as machine-local ones (old file kept as .bak).
	install_ignores() {
		local id=$1 dir=$2
		local global="$dir/.stglobalignore" local_file="$dir/.stignore"
		syncthing_ignores "$id" >| "$global" || return 1

		local -a old_lines kept=()
		local line
		if [[ -f "$local_file" ]]; then
			old_lines=("${(@f)$(<"$local_file")}")
			(( ${old_lines[(I)\#include .stglobalignore]} )) && return 0
			# Compare without the (?d) prefix, which only changes deletion behaviour
			local -a global_lines=("${(@f)$(<"$global")}")
			global_lines=(${global_lines#\(\?d\)})
			for line in ${old_lines}; do
				[[ -z "$line" || "$line" == //* ]] && continue
				(( ${global_lines[(Ie)${line#\(\?d\)}]} )) || kept+=("$line")
			done
			cp -p "$local_file" "$local_file.bak"
		fi
		{
			print -r -- "// Not synced by Syncthing. Shared rules live in .stglobalignore (generated from"
			print -r -- "// conf/syncthing/ in the zsh repo); add rules for this machine only below."
			print -r -- "#include .stglobalignore"
			print
			print -r -- "// Machine-local rules"
			if (( ${#kept} )); then
				print -rl -- ${kept}
			fi
		} >| "$local_file" || return 1
		(( ${#kept} )) && print_fn -i "Kept these rules from the old $local_file as machine-local: ${(j:, :)kept}"
		return 0
	}

	local id label dir state REPLY
	syncthing_folders
	for id label dir in "${reply[@]}"; do
		syncthing_folder_state $id "$dir" ${st}
		state=$REPLY
		case $state in
		add )     ask -B -d y "Sync $label ($dir) with Syncthing as folder '$id'?" || continue ;;
		ignores ) ask -B -d y "Update the ignore rules of Syncthing folder '$id' in $dir?" || continue ;;
		* )       continue ;;
		esac
		dir=${dir:A}
		[[ -d "$dir" ]] || mkdir -p "$dir" || return 1
		install_ignores "$id" "$dir" || { print_fn -e "Couldn't write the ignore files in $dir"; return 1; }

		if [[ "$state" == ignores ]]; then
			print_fn -s "Updated the ignore rules of Syncthing folder '$id'"
		else
			"${st[@]}" cli config folders add --id "$id" --label "$label" --path "$dir" || return 1
			print_fn -s "Added Syncthing folder '$id' ($dir). Share it with your devices in the Syncthing GUI"
		fi
	done
	return 0
}

function plan_setup_systemd {
	has_systemd || { PLAN_SKIP="systemd isn't running"; return }
	local -a reply
	local REPLY
	sys_dir_missing "$ZDOTDIR/conf/etc/systemd/user.conf.d" /etc/systemd/user.conf.d
	replaces_note /etc/systemd/user.conf.d/xdg.conf
	(( ${reply[(Ie)xdg.conf]} )) && PLAN+=("/etc/systemd/user.conf.d/xdg.conf: give every user's systemd units XDG_CONFIG_HOME and XDG_CACHE_HOME, and look for units in ~/.local/config/systemd too$REPLY")
	reply=(${reply:#xdg.conf})
	PLAN+=(/etc/systemd/user.conf.d/${^reply})
	(( ! ${#PLAN} )) || { plan_needs_root && plan_needs_rsync }
}

# Sets up systemd's user managers to follow the XDG Base Directory Specification.
# The borg units under conf/etc/systemd/system belong to setup_borg.
function setup_systemd {
	local -a reply
	sys_dir_missing "$ZDOTDIR/conf/etc/systemd/user.conf.d" /etc/systemd/user.conf.d
	(( ${#reply} )) || return 0
	sys_install "$ZDOTDIR/conf/etc/systemd/user.conf.d" /etc/systemd/user.conf.d ${reply} || return 1
	NEEDS_RESTART=1
	print_fn -s "Installed in /etc/systemd/user.conf.d: ${reply}"
}

function plan_setup_termux {
	local -a reply
	[[ -L "$ROOT"/etc/termux/chosen_mirrors ]] || PLAN+=("Choose the package mirrors and upgrade the packages")
	[[ -d ~/storage ]] || PLAN+=("Ask Android for access to the shared storage (~/storage)")
	sys_dir_missing "$ZDOTDIR/conf/home/termux" "$HOME/.termux"
	if (( ! ${#reply} )); then
		return 0
	elif (( ${+commands[rsync]} )); then
		PLAN+=("Copy into ~/.termux, keeping any you have as .bak: ${reply}")
	else
		PLAN_NOTES+=("Copying ${reply} into ~/.termux needs rsync (see install_pkgs)")
		(( ${#PLAN} )) || PLAN_SKIP=$PLAN_NOTES
	fi
	return 0
}

# Sets up Termux
function setup_termux {
	# Setup pkg mirrors
	if [[ ! -L "$ROOT"/etc/termux/chosen_mirrors ]]; then
		termux-change-repo
		pkg upgrade -y
	fi

	# Setup Termux storage
	[[ -d ~/storage ]] || termux-setup-storage

	# Add .termux configuration and scripts
	local -a reply
	sys_dir_missing "$ZDOTDIR/conf/home/termux" "$HOME/.termux"
	(( ! ${#reply} || ! ${+commands[rsync]} )) || sys_install "$ZDOTDIR/conf/home/termux" "$HOME/.termux" ${reply} || return 1
	local -a boot_scripts=("$HOME"/.termux/boot/**/*.sh(-.N))
	(( ${#boot_scripts} )) && chmod ug+x ${boot_scripts}

	# TODO: Install rish and add it to path
	return 0
}

# True when xdg-user-dirs-update still recreates the user directories at login
# (without an `enabled` line of its own, the system-wide user-dirs.conf applies)
function user_dirs_enabled {
	(( ${+commands[xdg-user-dirs-update]} )) || return 1
	! \grep -Eq '^enabled=False' "$XDG_CONFIG_HOME"/user-dirs.conf 2>/dev/null
}

# Sets reply to NAME DIR pairs of the variables pam_env.conf lacks
function missing_pam_env {
	local -r pam_env=/etc/security/pam_env.conf
	local name dir
	reply=()
	[[ -n "$SUDO" && -f "$pam_env" ]] && (( ${+commands[sudo]} )) || return 0
	for name dir in XDG_CONFIG_HOME config XDG_CACHE_HOME cache; do
		\grep -Eq "^${name}[[:space:]]" "$pam_env" || reply+=($name $dir)
	done
}

readonly SUDO_ENV_FILE=/etc/sudo-root.env SUDOERS_FILE=/etc/sudoers.d/50-xdg-env

# Print the contents of the files that give commands run through sudo root's XDG
# directories
function sudo_env_contents {
	local -r root_home=$(getent passwd root | cut -d: -f6)
	print -l -- "XDG_CONFIG_HOME=${root_home}/.local/config" "XDG_CACHE_HOME=${root_home}/.local/cache"
}
function sudoers_contents { print -r -- "Defaults>root env_file=${SUDO_ENV_FILE}" }

# True when sudo doesn't set the XDG variables yet. /etc/sudoers.d is only readable
# by root; without a cached sudo password, trust the env file, which is installed
# together with it.
function sudo_env_missing {
	[[ -n "$SUDO" && -d /etc/sudoers.d ]] && (( ${+commands[sudo]} && ${+commands[visudo]} )) || return 1
	[[ "$(cat "$SUDO_ENV_FILE" 2>/dev/null)" == "$(sudo_env_contents)" ]] || return 0
	can_sudo || return 1
	[[ "$(sudo -n cat "$SUDOERS_FILE" 2>/dev/null)" != "$(sudoers_contents)" ]]
}

function plan_setup_xdg {
	local -a reply
	local dotdir REPLY
	user_dirs_enabled && PLAN+=("Stop xdg-user-dirs-update from running at every login ($XDG_CONFIG_HOME/user-dirs.conf)")
	for dotdir in cache config; do
		dotdir_mounted $dotdir && PLAN_NOTES+=("~/.$dotdir is a mount point, so it stays; mount it at ~/.local/$dotdir instead")
		dotdir_movable $dotdir \
			&& PLAN+=("Move ~/.$dotdir into ~/.local/$dotdir and leave a symlink in its place (what's already there wins; files and directories that differ from it are kept in ~/.local/$dotdir.old-DATE)")
	done
	loose_ssh_paths
	(( ${#reply} )) && PLAN+=("Remove group/other write access, which makes sshd ignore your keys: ${reply}")
	gnupg_conf_missing && PLAN+=("Set GNUPGHOME for your systemd units (${GNUPG_CONF})")
	missing_pam_env
	(( ${#reply} )) && PLAN+=("Set at login, through /etc/security/pam_env.conf: ${(j:, :)${(@M)reply:#XDG_*}}")
	sudo_env_missing && PLAN+=("Set root's XDG_CONFIG_HOME and XDG_CACHE_HOME for commands run through sudo ($SUDO_ENV_FILE, $SUDOERS_FILE)")
	return 0
}

# Units of the systemd user manager that use gpg (e.g. to sign commits) need
# GNUPGHOME too. Set per user, not in pam_env or /etc/systemd: gpg fails when
# the directory it names doesn't exist, as for root and service accounts.
readonly GNUPG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/gnupg"
readonly GNUPG_CONF="$XDG_CONFIG_HOME/systemd/user.conf.d/gnupg.conf"
function gnupg_conf_missing {
	[[ -d "$GNUPG_DATA" && ! -e "$GNUPG_CONF" ]] && has_systemd
}

# Sets REPLY to how ENTRY can move to TARGET, whose files win: "move" when it's
# free, "replace" when TARGET only links to ENTRY, "drop" when ENTRY adds nothing,
# "merge" for two directories, else "conflict"
function merge_action {
	local -r entry=$1 target=$2
	local entry_link="" target_link=""
	[[ -L "$entry" ]] && entry_link=$(link_target "$entry")
	[[ -L "$target" ]] && target_link=$(link_target "$target")
	REPLY=conflict
	if [[ ! -e "$target" && ! -L "$target" ]]; then
		REPLY=move
	elif [[ -n "$target_link" ]] && { [[ "$target_link" == "$entry" ]] || [[ -z "$entry_link" && "$target" -ef "$entry" ]] }; then
		REPLY=replace
	elif [[ -n "$entry_link" ]]; then
		# Links to TARGET, or to the same place as TARGET
		[[ -n "$target_link" && "$(readlink "$entry")" == "$(readlink "$target")" ]] && REPLY=drop
		[[ "$entry_link" == ("$target"|"$target_link") || ( -z "$target_link" && "$entry" -ef "$target" ) ]] && REPLY=drop
	elif [[ -n "$target_link" ]]; then
		:
	elif [[ -d "$entry" && -d "$target" ]]; then
		REPLY=merge
	elif [[ -f "$entry" && -f "$target" ]] && cmp -s "$entry" "$target"; then
		REPLY=drop
	fi
	return 0
}

# True when something under directory SRC conflicts with directory DST
function merge_conflicts {
	local entry REPLY
	for entry in "$1"/*(DN); do
		merge_action "$entry" "$2/${entry:t}"
		[[ "$REPLY" == conflict ]] && return 0
		[[ "$REPLY" == merge ]] && merge_conflicts "$entry" "$2/${entry:t}" && return 0
	done
	return 1
}

# Moves the entries of directory SRC into directory DST. An entry with any conflict
# stays in SRC as a whole and is added to conflicts (declared by the caller): the
# files of an app belong together (a database and its journal, say).
function merge_dir {
	local -r src=$1 dst=$2
	local entry target REPLY
	for entry in "$src"/*(DN); do
		target="$dst/${entry:t}"
		merge_action "$entry" "$target"
		case $REPLY in
		move )     mv "$entry" "$target" ;;
		replace )  rm -f "$target" && mv "$entry" "$target" ;;
		drop )     rm -f "$entry" ;;
		merge )
			! merge_conflicts "$entry" "$target" && merge_dir "$entry" "$target" && rmdir "$entry"
		;;
		* )        false ;;
		esac || conflicts+=("$entry")
	done
	return 0
}

# True when ~/.NAME is a real directory that can be moved, not a symlink or a mount
function dotdir_movable {
	[[ -d "$HOME/.$1" && ! -L "$HOME/.$1" ]] && ! dotdir_mounted $1
}
function dotdir_mounted { mountpoint -q "$HOME/.$1" 2>/dev/null }

# Prints where symlink LINK points, as an absolute path but following no other link
function link_target {
	local dest=$(readlink "$1")
	[[ "$dest" == /* ]] || dest="${1:h}/$dest"
	print -r -- "${dest:a}"
}

# Moves directory SRC to DST and leaves a symlink in its place. Merges into an
# existing DST, whose files win; what differs is kept in DST.old-DATE.
function relocate_dotdir {
	local -r src=$1 dst=$2
	local link dest rel old
	local -a conflicts=()

	# A DST that only points back at SRC is the opposite layout: nothing to merge
	if [[ -L "$dst" && "$dst" -ef "$src" ]]; then
		rm -f "$dst" || return 1
	elif [[ -L "$dst" && ! -e "$dst" ]]; then
		print_fn -e "$dst is a link to $(readlink "$dst"), which is missing (an unmounted disk?); left alone"
		return 1
	elif [[ "$dst" -ef "$src" ]]; then
		print_fn -e "$src and $dst are the same directory; left alone"
		return 1
	fi

	# Make relative links absolute if they'd point elsewhere from DST
	for link in "$src"/**/*(D@N); do
		dest=$(readlink "$link")
		[[ "$dest" == /* ]] && continue
		rel="$dst/${${link#$src/}:h}/$dest"
		dest=$(link_target "$link")
		[[ "${rel:a}" == "$dst/${dest#$src/}" ]] || ln -sfn "$dest" "$link" || return 1
	done

	mkdir -p "$dst" && merge_dir "$src" "$dst" || return 1
	if ! rmdir "$src" 2>/dev/null; then
		old="$dst.old-$(date +%Y%m%d%H%M%S)"
		mv "$src" "$old" || return 1
		print_fn -w "Already in $dst with other contents, so kept in $old: ${(j:, :)${(@)conflicts:t}}. Compare, then delete it"
	fi
	ln -s "$dst" "$src" && print_fn -i "Moved $src into $dst and linked it"
}

# Sets up XDG configuration and dotdirs locations
function setup_xdg {
	# Disable xdg-user-dirs-update from firing on every login
	if user_dirs_enabled; then
		local -r user_dirs="$XDG_CONFIG_HOME/user-dirs.conf"
		if \grep -Eq '^enabled=' "$user_dirs" 2>/dev/null; then
			sed -i 's;^enabled=.*;enabled=False;' "$user_dirs"
		else
			print -r -- "enabled=False" >> "$user_dirs"
		fi || return 1
		print_fn -i "Turned xdg-user-dirs-update off in $user_dirs (delete its enabled=False line to undo)"
	fi

	# Relocate .config and .cache directories
	local dotdir
	for dotdir in cache config; do
		dotdir_movable $dotdir || continue
		relocate_dotdir "$HOME/.$dotdir" "$HOME/.local/$dotdir" || return 1
	done
	fix_ssh_modes || return 1

	if gnupg_conf_missing; then
		mkdir -p "${GNUPG_CONF:h}"
		print -l -- '[Manager]' "ManagerEnvironment=\"GNUPGHOME=${GNUPG_DATA/#$HOME/%h}\"" > "$GNUPG_CONF"
		print_fn -i "Set GNUPGHOME for systemd user units in $GNUPG_CONF, from the next login or 'systemctl --user daemon-reload' (delete it to undo)"
	fi

	# Make XDG_CONFIG_HOME and XDG_CACHE_HOME exist outside zsh too, since
	# /etc/zsh/zshenv only reaches processes started from zsh: logins get them
	# from pam_env (per user, through @{HOME}), and commands run as root through
	# sudo (which resets the environment) from an env_file. Without them, ssh
	# refuses ssh_config paths built from ${XDG_CONFIG_HOME}. The systemd user
	# manager gets them from conf/etc/systemd/user.conf.d/xdg.conf.
	[[ -n "$SUDO" ]] || return 0
	local name dir
	local -a reply
	local -r pam_env=/etc/security/pam_env.conf
	missing_pam_env
	for name dir in ${reply}; do
		print -r -- "${name} DEFAULT=@{HOME}/.local/${dir}" | $SUDO tee -a "$pam_env" >/dev/null \
			&& print_fn -i "Added ${name} to ${pam_env} (remove that line to undo)" || return 1
	done

	sudo_env_missing || return 0
	local -r tmp_env=$(mktemp) tmp_sudoers=$(mktemp)
	local -i retval=0
	sudo_env_contents > "$tmp_env"
	sudoers_contents > "$tmp_sudoers"
	# Never install a sudoers file visudo rejects: a broken one locks sudo out
	if visudo -cqf "$tmp_sudoers"; then
		$SUDO install -m 0644 -o root -g root "$tmp_env" "$SUDO_ENV_FILE" \
			&& $SUDO install -m 0440 -o root -g root "$tmp_sudoers" "$SUDOERS_FILE" \
			&& print_fn -i "Set the XDG variables for sudo as root in ${SUDO_ENV_FILE} via ${SUDOERS_FILE} (delete both to undo)"
		retval=$?
	else
		print_fn -e "visudo rejected the generated ${SUDOERS_FILE:t}; skipped the sudo part"
		retval=1
	fi
	rm -f "$tmp_env" "$tmp_sudoers"
	return retval
}

function plan_setup_pacman {
	(( ${+commands[pacman]} )) || { PLAN_SKIP="pacman isn't installed"; return }
	sys_file_has "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook && return 0
	local REPLY
	replaces_note /etc/pacman.d/hooks/zsh.hook
	PLAN=("/etc/pacman.d/hooks/zsh.hook: open shells find newly installed commands after each pacman transaction$REPLY")
	plan_needs_root || return 0
	plan_image_default
}

# Installs the pacman hook that works with this repo's pacman plugin
function setup_pacman {
	sys_file_has "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook && return 0
	$SUDO install -Dm644 --backup=simple --suffix=.bak "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook \
		&& print_fn -s "Installed /etc/pacman.d/hooks/zsh.hook"
}

# What root's sparse ZDOTDIR links to in this repo, and what it copies
typeset -ra ROOT_LINKS=(lib extensions zstages vendor conf completions)
typeset -ra ROOT_COPIES=(.zshenv .zprofile .zshrc .zlogin .zlogout)

function root_zdotdir { print -r -- "$(getent passwd root | cut -d: -f6)/.local/config/zsh" }

function plan_setup_root {
	(( ${+commands[sudo]} )) || { PLAN_SKIP="sudo isn't installed"; return }
	local -r target=$(root_zdotdir)
	local f
	local -a links=() copies=()
	PLAN_DEFAULT=n
	if ! can_sudo; then
		recorded_installed "$target" "$ZDOTDIR"/${^ROOT_COPIES} && return 0
		PLAN=(
			"Link into $target: ${ROOT_LINKS}"
			"Copy into $target: ${ROOT_COPIES}"
			"Keep an unrelated $target, if root has one, as a backup next to it"
		)
		# Set up before, with older startup files: this is only a refresh
		\grep -qs -- "^$target"$'\t' "$INSTALLED_RECORD" && PLAN_DEFAULT=y
		return 0
	fi
	for f in ${ROOT_LINKS}; do
		[[ -e "$ZDOTDIR/$f" ]] || continue
		[[ "$(sudo -n readlink "$target/$f")" == "$ZDOTDIR/$f" ]] || links+=($f)
	done
	for f in ${ROOT_COPIES}; do
		[[ -f "$ZDOTDIR/$f" ]] || continue
		sudo -n cmp -s "$ZDOTDIR/$f" "$target/$f" || copies+=($f)
	done
	(( ${#links} )) && PLAN+=("Link into $target: ${links}")
	(( ${#copies} )) && PLAN+=("Copy into $target: ${copies}")
	if root_is_shared "$target"; then
		# Already opted in: this is only a refresh
		PLAN_DEFAULT=y
	elif (( ${#PLAN} )) && sudo -n test -e "$target"; then
		PLAN+=("Keep the existing $target as a backup next to it")
	fi
	return 0
}

# True when TARGET is a ZDOTDIR made by setup_root, from this repo
function root_is_shared {
	[[ "$(sudo readlink "$1/lib")" == "$ZDOTDIR/lib" ]]
}

# Shares this zsh environment with root (sparse ZDOTDIR: symlinked code dirs,
# copied startup files, independent user-config space). Run again, it refreshes
# the links and copies and leaves root's own files alone.
function setup_root {
	local -r target=$(root_zdotdir)

	if ! root_is_shared "$target" && sudo test -e "$target"; then
		local backup="${target}.bak"
		sudo test -e "$backup" && backup+=".$(date +%Y%m%d%H%M%S)"
		sudo mv "$target" "$backup" || return 1
		print_fn -i "Backed up $target to $backup"
	fi

	# Independent: root has its own custom dir and no .p10k.zsh by default
	sudo mkdir -p "$target/custom/themes" || return 1

	# Symlink shared code directories — always reflect the live repo state
	local f
	for f in ${ROOT_LINKS}; do
		[[ -e "$ZDOTDIR/$f" ]] || continue
		sudo ln -sfn "$ZDOTDIR/$f" "$target/$f" || return 1
	done

	# Symlink the powerlevel10k theme so root can opt into p10k by dropping a
	# .p10k.zsh into its $ZDOTDIR (10-setup.zsh gates ZSH_THEME on this file).
	if [[ -e "$ZDOTDIR/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme" ]]; then
		sudo ln -sfn "$ZDOTDIR/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme" \
			"$target/custom/themes/powerlevel10k.zsh-theme"
	fi

	# Copy startup entry point files (stable boilerplate; 00-init.zsh warns root
	# when they fall behind)
	for f in ${ROOT_COPIES}; do
		[[ -f "$ZDOTDIR/$f" ]] || continue
		sudo cp "$ZDOTDIR/$f" "$target/$f" || return 1
	done

	record_installed "$target" "$ZDOTDIR"/${^ROOT_COPIES}
	print_fn -s "Root's zsh environment is set up at $target"
}

# Base Flatpak apps, all graphical
typeset -ra FLATPAK_APPS=(com.github.tchx84.Flatseal io.missioncenter.MissionCenter)

# True when the system-wide flathub remote can go: nothing was installed from it,
# and the system doesn't come with it on purpose
function system_flathub_unused {
	is_steamos && return 1
	flatpak remotes --system --columns=name 2>/dev/null | \grep -qx flathub || return 1
	! flatpak list --system --all --columns=origin 2>/dev/null | \grep -qx flathub
}

function plan_setup_flatpak {
	command-has flatpak || { PLAN_SKIP="Flatpak isn't installed"; return }
	has_desktop || { PLAN_SKIP="no desktop environment installed"; return }
	flatpak remotes --user --columns=name 2>/dev/null | \grep -qx flathub || PLAN+=("Add the flathub remote for your user")
	local app
	for app in ${FLATPAK_APPS}; do
		flatpak info "$app" &>/dev/null || PLAN+=("Install $app for your user")
	done
	return 0
}

# Sets up the per-user Flatpak remote and base apps
function setup_flatpak {
	flatpak --user remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || return 1
	local app
	local -a missing=()
	for app in ${FLATPAK_APPS}; do
		flatpak info "$app" &>/dev/null || missing+=($app)
	done
	(( ${#missing} )) || return 0
	flatpak --user --noninteractive -y install flathub ${missing}
}

function plan_remove_system_flathub {
	command-has flatpak || { PLAN_SKIP="Flatpak isn't installed"; return }
	system_flathub_unused || return 0
	flatpak remotes --user --columns=name 2>/dev/null | \grep -qx flathub \
		|| { PLAN_SKIP="it's your only flathub remote (see setup_flatpak)"; return }
	PLAN=("Remove the system-wide flathub remote, which no installed app uses, so apps install for your user only")
	# Distros other than Arch may ship it for their app store
	whatami Arch || PLAN_DEFAULT=n
	plan_needs_root
}

function remove_system_flathub {
	system_flathub_unused || return 0
	$SUDO flatpak --system remote-delete flathub \
		&& print_fn -i "Removed the system-wide flathub remote (undo with: sudo flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo)"
}

# Sets reply to the extra packages for the installed desktop environment
function de_pkgs {
	reply=()
	has_kde && reply+=(kdeconnect)
	# TODO: Add other DEs
	return 0
}

function plan_setup_de {
	has_desktop || { PLAN_SKIP="no desktop environment installed"; return }
	local -a reply missing
	de_pkgs
	(( ${#reply} )) || { PLAN_SKIP="nothing to add for this desktop environment"; return }
	pkg-install --which &>/dev/null || { PLAN_SKIP="no supported package manager found"; return }
	missing=(${(f)"$(pkg-install --missing ${reply})"})
	(( ${#missing} )) || return 0
	plan_needs_root || return 0
	PLAN=("Install: ${missing}")
	plan_image_default
}

# Sets up DE (Desktop Environment)
function setup_de {
	local -a reply
	de_pkgs
	(( ${#reply} )) || return 0
	pkg-install -y ${reply}
	# FIXME: Set Monospace font to the installed Meslo Nerd font
	#qt6ct -set monospace_font "MesloLGS Nerd Font Mono"
}

readonly STEAM_DESKTOP=/usr/share/applications/steam.desktop
readonly STEAM_OVERRIDE="${XDG_DATA_HOME:-$HOME/.local/share}/applications/steam.desktop"
readonly STEAM_WRAPPER="$HOME/.local/bin/steam-xdg-wrap.zsh"

# Sets REPLY to the command steam.desktop should launch: the wrapper, optionally
# prefixed with `env STEAM_XDG_MODE=<mode> [STEAM_XDG_SHARE=…]` so GUI launches use
# a non-default mode. For `private`, pre-share the standard user dirs (resolved
# via xdg-user-dir, existing only — Documents/Pictures may be XDG-relocated)
# so Steam's file dialogs and games still reach Documents/Downloads/Pictures/
# Videos; any inherited $STEAM_XDG_SHARE is merged in.
function steam_launch {
	REPLY="$STEAM_WRAPPER"
	if [[ -z "$STEAM_XDG_MODE" ]]; then
		local -a execs=(${(M)${(f)"$(cat "$STEAM_OVERRIDE" 2>/dev/null)"}:#Exec=*$STEAM_WRAPPER *})
		(( ${#execs} )) && REPLY="${${execs[1]#Exec=}%%$STEAM_WRAPPER *}$STEAM_WRAPPER"
	elif [[ "$STEAM_XDG_MODE" == private ]]; then
		local -a shares=()
		if command-has xdg-user-dir; then
			local key p
			for key in DOCUMENTS DOWNLOAD PICTURES VIDEOS; do
				p=$(xdg-user-dir "$key" 2>/dev/null)
				[[ -n "$p" && -d "$p" && "$p" != "$HOME" ]] && shares+=("$p")
			done
		fi
		[[ -n "$STEAM_XDG_SHARE" ]] && shares+=(${(s.:.)STEAM_XDG_SHARE})
		REPLY="env STEAM_XDG_MODE=private"
		(( ${#shares} )) && REPLY+=" STEAM_XDG_SHARE=${(uj.:.)shares}"
		REPLY+=" $STEAM_WRAPPER"
	elif [[ "$STEAM_XDG_MODE" != bind ]]; then
		REPLY="env STEAM_XDG_MODE=${STEAM_XDG_MODE} $STEAM_WRAPPER"
	fi
}

# True when the steam.desktop override is missing, older than the system entry,
# or launches something other than LAUNCH
function steam_override_stale {
	[[ -r "$STEAM_DESKTOP" ]] || return 1
	[[ ! -e "$STEAM_OVERRIDE" || "$STEAM_OVERRIDE" -ot "$STEAM_DESKTOP" ]] \
		|| ! \grep -qF -- "Exec=$1 " "$STEAM_OVERRIDE"
}

function plan_setup_steam_xdg {
	# The wrapper only knows the distro package's path
	[[ -x /usr/bin/steam ]] || { PLAN_SKIP="Steam isn't installed (as a system package)"; return }
	local REPLY
	steam_launch
	[[ "${STEAM_WRAPPER:A}" == "${ZDOTDIR:A}/conf/home/bin/steam-xdg-wrap.zsh" ]] \
		|| PLAN+=("Link the wrapper as $STEAM_WRAPPER")
	local -r launch=$REPLY
	if steam_override_stale "$launch"; then
		replaces_note "$STEAM_OVERRIDE"
		PLAN+=("Make the menu entry and steam:// links start Steam through it: ${STEAM_OVERRIDE}${REPLY}")
	fi
	if [[ -L "$HOME/.pki" ]]; then
		PLAN+=("Remove the ~/.pki symlink")
	elif [[ -d "$HOME/.pki" ]]; then
		PLAN+=("Move ~/.pki into ${XDG_DATA_HOME:-$HOME/.local/share}/pki")
	fi
	[[ "$launch" == *STEAM_XDG_MODE=private* && -d "$HOME/.steam" && ! -L "$HOME/.steam" ]] \
		&& PLAN+=("Move ~/.steam into ${XDG_STATE_HOME:-$HOME/.local/state}/steam")
	(( ${#PLAN} )) || return 0
	command-has bwrap || PLAN_NOTES+=("bubblewrap isn't installed: Steam starts unwrapped until it is")
	if is_steamos; then
		PLAN_DEFAULT=n
		PLAN_NOTES+=("This is SteamOS or a system like it, where Steam runs the session: wrapping it could break Game Mode")
	fi
	return 0
}

# Routes Steam launches through conf/home/bin/steam-xdg-wrap.zsh, which runs the
# client in a rootless mount namespace so Steam's XDG-ignoring $HOME writes
# (steamwebhelper hardcodes ~/.pki/nssdb, games scatter ~/.<game> dirs) never hit
# the real $HOME. Symlinks the wrapper into ~/.local/bin, installs a user
# steam.desktop override pointing every Exec= at it (so menu / steam:// launches
# are wrapped too), and retires any live ~/.pki. The wrapper's mode is chosen at
# launch via $STEAM_XDG_MODE (bind|private, default bind); set it in this setup's
# env to bake `env STEAM_XDG_MODE=…` into the desktop Exec. Left unset, the mode an
# earlier run baked in stays. See home-dotfile-cleanup.
function setup_steam_xdg {
	local script="$ZDOTDIR/conf/home/bin/steam-xdg-wrap.zsh"
	local bin="$STEAM_WRAPPER"
	[[ -d "${bin:h}" ]] || mkdir -p "${bin:h}"
	if [[ ! -L "$bin" || "${bin:A}" != "${script:A}" ]]; then
		ln -sfn "$script" "$bin"
		print_fn -s "Steam XDG wrapper linked: $bin -> $script"
	fi

	command-has bwrap || \
		print_fn -w "bwrap not installed — Steam will launch unwrapped until it is (pkg: bubblewrap)."

	local REPLY
	steam_launch
	local -r launch=$REPLY

	# User-level steam.desktop override: copy the system entry verbatim and point
	# every Exec= (main action, sub-actions, steam:// handler) at the launch cmd.
	# Regenerate when missing, when the system entry is newer, or when the baked
	# launch command has changed (e.g. mode/share switch).
	if steam_override_stale "$launch"; then
		mkdir -p "${STEAM_OVERRIDE:h}"
		[[ -e "$STEAM_OVERRIDE" ]] && { cp -p "$STEAM_OVERRIDE" "$STEAM_OVERRIDE.bak" || return 1 }
		sed "s#/usr/bin/steam#$launch#g" "$STEAM_DESKTOP" > "$STEAM_OVERRIDE" || return 1
		command-has update-desktop-database && \
			update-desktop-database "${STEAM_OVERRIDE:h}" 2>/dev/null
		print_fn -s "Steam desktop override installed: $STEAM_OVERRIDE"
	elif [[ ! -r "$STEAM_DESKTOP" ]]; then
		print_fn -w "$STEAM_DESKTOP not found — skipping the desktop override."
	fi

	# Retire any live ~/.pki so the wrapper's namespace owns the path. A symlink
	# (current minimal state) already points at the XDG store → just drop it; a
	# real dir is migrated into the XDG store first. Per the standing rule we only
	# touch it because the data lives in / moves to $XDG_DATA_HOME/pki.
	local pki="$HOME/.pki" xdg_pki="${XDG_DATA_HOME:-$HOME/.local/share}/pki"
	if [[ -L "$pki" ]]; then
		rm -f "$pki" && print_fn -s "Removed ~/.pki symlink — now namespace-bound at launch."
	elif [[ -d "$pki" ]]; then
		xdg-migrate "$pki" "$xdg_pki" && \
			print_fn -s "Migrated ~/.pki into $xdg_pki — now namespace-bound at launch."
	fi

	# Private mode keeps ~/.steam in the private home: move a real ~/.steam there.
	# Only with Steam closed, since it holds Steam's pid, pipe and token.
	if [[ "$launch" == *STEAM_XDG_MODE=private* && -d "$HOME/.steam" && ! -L "$HOME/.steam" ]]; then
		if pgrep -u "$UID" -x steam >/dev/null; then
			print_fn -w "Steam is running: close it and run this step again to move ~/.steam into the private home."
		else
			xdg-migrate "$HOME/.steam" "${XDG_STATE_HOME:-$HOME/.local/state}/steam/.steam"
		fi
	fi

	return 0
}

readonly HOME_WRAPPER="$ZDOTDIR/conf/home/bin/xdg-home-wrap.sh"
readonly ANDROID_DATA="${XDG_DATA_HOME:-$HOME/.local/share}/android"

# Sets the associative array `tools` (declared by the caller) to the installed tools
# xdg-home-wrap.sh handles: tool -> "dotdir fake-HOME" (keep in sync with the case
# in that script)
function home_wrap_tools {
	local -r data="${XDG_DATA_HOME:-$HOME/.local/share}"
	tools=(
		adb ".android $ANDROID_DATA"
		fastboot ".android $ANDROID_DATA"
		emulator ".android $ANDROID_DATA"
		ollama ".ollama $data/ollama"
		pymobiledevice3 ".pymobiledevice3 $data/pymobiledevice3"
		cloudflared ".cloudflared $data/cloudflared"
		mega-cmd ".megaCmd $data/megaCmd"
		mega-cmd-server ".megaCmd $data/megaCmd"
		mega-exec ".megaCmd $data/megaCmd"
		# No fake HOME: the wrapper points them at the XDG npmrc instead
		npm "" npx ""
	)
	local tool
	for tool in ${(k)tools}; do
		# Not command-has: aliases and functions count there. Android's tools may
		# only be in the SDK, where the wrapper finds them too.
		(( ${+commands[$tool]} )) && continue
		case $tool in
		adb | fastboot ) [[ -x "$ANDROID_DATA/sdk/platform-tools/$tool" ]] && continue ;;
		emulator )       [[ -x "$ANDROID_DATA/sdk/emulator/emulator" ]] && continue ;;
		esac
		unset "tools[$tool]"
	done
}

# True when LINK is something other than our link: a file, or another program's
# symlink (pipx and uv install tools that way). Dead links and ones to a moved
# copy of the wrapper may be replaced.
function home_wrap_blocked {
	[[ -e "$1" && "${1:A:t}" != "${HOME_WRAPPER:t}" ]]
}

# Sets REPLY to what to do about DOT, the ~/.<dotdir> of a tool whose fake HOME is
# DATA: "move" a real directory; "drop" a symlink to the data's new place; "relink"
# one to somewhere else (another disk, say) from there; "keep" such a symlink when
# its new place is taken; or nothing. Sets dest (declared by the caller) to where a
# symlink points, also when that's missing (an unmounted disk).
function home_wrap_dot_action {
	local -r src="$HOME/$1" data=$2
	local -r target="$data/$1"
	REPLY="" dest=""
	if [[ -L "$src" ]]; then
		dest=$(readlink "$src")
		[[ "$dest" == /* ]] || dest="$HOME/$dest"
		dest=${dest:A}
	fi
	if [[ ! -L "$src" ]]; then
		[[ -d "$src" ]] && REPLY=move
	elif [[ "$dest" == ("${data:A}"|"${target:A}") ]]; then
		REPLY=drop
	elif [[ -e "$target" || -L "$target" ]]; then
		REPLY=keep
	else
		REPLY=relink
	fi
	return 0
}

function plan_setup_xdg_home_wrap {
	local -A tools
	local tool link
	local -a to_link=() blocked=()
	local -aU dots=() dropped=() relinked=() kept=()
	local dot dest REPLY
	home_wrap_tools
	(( ${#tools} )) || { PLAN_SKIP="none of the tools it handles is installed"; return }
	for tool in ${(ko)tools}; do
		link="$HOME/.local/bin/$tool"
		if home_wrap_blocked "$link"; then
			blocked+=($link)
			continue
		fi
		[[ "${link:A}" == "${HOME_WRAPPER:A}" ]] || to_link+=($tool)
		[[ -n "$tools[$tool]" ]] || continue
		dot=${tools[$tool]%% *}
		home_wrap_dot_action "$dot" "${tools[$tool]#* }"
		case $REPLY in
		move )   dots+=("~/$dot") ;;
		drop )   dropped+=("~/$dot") ;;
		relink ) relinked+=("~/$dot (to $dest)") ;;
		keep )   kept+=("~/$dot") ;;
		esac
	done
	[[ -f "$HOME/.emulator_console_auth_token" ]] && dots+=("~/.emulator_console_auth_token")
	(( ${#to_link} )) && PLAN+=("Run through the wrapper, linked in ~/.local/bin: ${(j:, :)to_link}")
	(( ${#dots} )) && PLAN+=("Move out of \$HOME: ${(j:, :)dots}")
	(( ${#relinked} )) && PLAN+=("Move these symlinks out of \$HOME, without touching what they point to: ${(j:, :)relinked}")
	(( ${#dropped} )) && PLAN+=("Remove these symlinks, which aren't needed anymore: ${(j:, :)dropped}")
	(( ${#kept} )) && PLAN_NOTES+=("Symlinks left alone, since the tool already has other data under ${XDG_DATA_HOME:-~/.local/share}: ${kept}")
	(( ${#blocked} )) && PLAN_NOTES+=("Installed by something else, so left unwrapped: ${blocked}")
	return 0
}

# Routes tools that hardcode a dotdir in $HOME through conf/home/bin/xdg-home-wrap.sh,
# which runs them with HOME under $XDG_DATA_HOME (see the mapping there). Links the
# wrapper into ~/.local/bin under each installed tool's name, then retires the
# tool's ~/.<dotdir>: a real dir is migrated to <fake HOME>/.<dotdir>, and so is a
# symlink to somewhere else; a symlink to the data (the older layout) is dropped,
# and data that sat directly in the fake HOME is moved one level down into .<dotdir>.
function setup_xdg_home_wrap {
	local -r script=$HOME_WRAPPER bindir="$HOME/.local/bin"
	local -A tools
	home_wrap_tools
	[[ -d "$bindir" ]] || mkdir -p "$bindir"

	local tool dot dest home target link REPLY
	for tool in ${(k)tools}; do
		# Its state must not move while the server has it open
		if [[ "$tool" == mega-* && -e "$HOME/.megaCmd" ]] && pgrep -x mega-cmd-server &>/dev/null; then
			print_fn -w "mega-cmd-server is running: skipping $tool (run mega-quit, then this step again)"
			continue
		fi
		link="$bindir/$tool"
		if [[ ! -L "$link" || "${link:A}" != "${script:A}" ]]; then
			home_wrap_blocked "$link" && { print_fn -w "$link was installed by something else: skipping $tool"; continue; }
			ln -sfn "$script" "$link" && print_fn -s "XDG HOME wrapper linked: $link"
		fi

		[[ -n "${tools[$tool]}" ]] || continue
		dot="${tools[$tool][(w)1]}" home="${tools[$tool][(w)2]}"
		target="$home/$dot"
		home_wrap_dot_action "$dot" "$home"
		case $REPLY in
		move ) xdg-migrate "$HOME/$dot" "$target" ;;
		relink )
			mkdir -p "$home" && ln -s "$dest" "$target" && rm -f "$HOME/$dot" \
				&& print_fn -s "Moved the ~/$dot symlink to $target"
		;;
		drop )
			if [[ -e "$HOME/$dot" && "$dest" == "${home:A}" && ! -e "$target" ]]; then
				mv "$home" "$home.tmp" && mkdir -p "$home" && mv "$home.tmp" "$target" \
					&& print_fn -s "Moved $home into $target" || return 1
			fi
			rm -f "$HOME/$dot" && print_fn -s "Removed the ~/$dot symlink"
		;;
		esac
	done

	# The emulator writes its console token next to .android in the fake HOME.
	[[ -f "$HOME/.emulator_console_auth_token" ]] &&
		mkdir -p "$ANDROID_DATA" &&
		mv "$HOME/.emulator_console_auth_token" "$ANDROID_DATA/" &&
		print_fn -s "Moved ~/.emulator_console_auth_token into $ANDROID_DATA"
	return 0
}

readonly BORG_CONFIG="$XDG_CONFIG_HOME/borg"
readonly BORG_BIN=/usr/local/bin/borg-backup.zsh

# Sets reply to what's still to link into $BORG_CONFIG: this repo's config and
# exclude lists, one by one, since borg keeps its repository keys and security data
# in that directory too. Older setups link the whole directory, which works as well.
function missing_borg_links {
	local name
	reply=()
	for name in borg-config.json excludes; do
		[[ "${${:-$BORG_CONFIG/$name}:A}" == "${ZDOTDIR:A}/conf/home/borg/$name" ]] || reply+=($name)
	done
}

# Sets reply to the borg units this system lacks. Existing ones are never replaced:
# hosts adapt them (another script, sandboxing...).
function missing_borg_units {
	reply=()
	has_systemd || return 0
	local unit
	for unit in "$ZDOTDIR"/conf/etc/systemd/system/borg-*(.N:t); do
		[[ -e "/etc/systemd/system/$unit" ]] || reply+=($unit)
	done
}

function plan_setup_borg {
	command-has borg || { PLAN_SKIP="Borg isn't installed"; return }
	local -a reply
	local -r passphrase_plan="Generate a repository passphrase in /etc/borg/passphrase, readable by root only"
	local REPLY
	if [[ ! -d /etc/borg ]]; then
		PLAN+=("$passphrase_plan")
	elif can_sudo; then
		sudo -n test -f /etc/borg/passphrase || PLAN+=("$passphrase_plan")
	else
		PLAN_NOTES+=("If /etc/borg has no passphrase file yet (only root can see it), this step generates one")
	fi
	missing_borg_links
	local name
	for name in ${reply}; do
		replaces_note "$BORG_CONFIG/$name"
		[[ -L "$BORG_CONFIG/$name" ]] && REPLY=""
		PLAN+=("Link this repo's $name into $BORG_CONFIG$REPLY")
	done
	[[ "${BORG_BIN:A}" == "${ZDOTDIR:A}/conf/home/bin/borg-backup.zsh" ]] || {
		[[ -L "$BORG_BIN" ]] && REPLY="" || replaces_note "$BORG_BIN"
		PLAN+=("Link the backup script as $BORG_BIN$REPLY")
	}
	missing_borg_units
	(( ${#reply} )) && PLAN+=("Install in /etc/systemd/system, without enabling them: ${reply}")
	(( ${#PLAN} )) || { PLAN_NOTES=(); return 0 }
	plan_needs_root
}

# Symlinks this repo's borg config files into $XDG_CONFIG_HOME/borg so borg-backup.zsh
# (run as root via sudo) finds borg-config.json + excludes/, and installs its
# units. Per-host settings go in borg-config.override.json — gitignored via
# `*.override.*`.
function setup_borg {
	# Repo passphrase: /etc/borg (0700) holds the plaintext passphrase (0400),
	# the source of truth from which a host can derive a systemd-creds encrypted
	# credential. Generate once and never overwrite — clobbering it would orphan
	# any existing repo. SD formatting, the mount unit, the encrypted credential
	# and the per-host override config are deliberately NOT handled here; those
	# are one-shots that vary per machine.
	$SUDO install -d -m 0700 -o root -g root /etc/borg || return 1
	if ! $SUDO test -f /etc/borg/passphrase; then
		local passphrase
		passphrase=$(openssl rand -base64 48) && [[ -n "$passphrase" ]] \
			|| { print_fn -e "Couldn't generate a passphrase with openssl"; return 1 }
		print -r -- "$passphrase" | $SUDO tee /etc/borg/passphrase >/dev/null || return 1
		$SUDO chmod 0400 /etc/borg/passphrase
		$SUDO chown root:root /etc/borg/passphrase
		print_fn -s "Generated borg passphrase: /etc/borg/passphrase"
	fi

	local -a reply
	local name
	missing_borg_links
	(( ! ${#reply} )) || mkdir -p "$BORG_CONFIG" || return 1
	for name in ${reply}; do
		if [[ -e "$BORG_CONFIG/$name" && ! -L "$BORG_CONFIG/$name" ]]; then
			[[ ! -e "$BORG_CONFIG/$name.bak" ]] || { print_fn -e "$BORG_CONFIG/$name.bak is in the way; move it and run this step again"; return 1 }
			mv "$BORG_CONFIG/$name" "$BORG_CONFIG/$name.bak" || return 1
		fi
		ln -sfn "$ZDOTDIR/conf/home/borg/$name" "$BORG_CONFIG/$name" || return 1
		print_fn -s "Borg config linked: $BORG_CONFIG/$name"
	done

	# Expose the nightly runner on sudo's secure_path so `sudo borg-backup.zsh`
	# resolves. The target provisioner (conf/tools/borg-target.zsh) is a
	# once-per-host one-shot and is deliberately NOT linked — run it by path.
	local -r script="$ZDOTDIR/conf/home/bin/borg-backup.zsh"
	if [[ "${BORG_BIN:A}" != "${script:A}" ]]; then
		[[ ! -e "$BORG_BIN" || -L "$BORG_BIN" ]] || $SUDO mv "$BORG_BIN" "$BORG_BIN.bak" || return 1
		$SUDO ln -sfn "$script" "$BORG_BIN" || return 1
		print_fn -s "Borg script linked: $BORG_BIN -> $script"
	fi

	local unit
	missing_borg_units
	(( ${#reply} )) || return 0
	for unit in ${reply}; do
		sed "s/@USER@/$USER/g" "$ZDOTDIR/conf/etc/systemd/system/$unit" \
			| as_root tee "/etc/systemd/system/$unit" >/dev/null || return 1
	done
	$SUDO systemctl daemon-reload
	print_fn -s "Installed in /etc/systemd/system: ${reply}"
	print_fn -i "Once the backup target and its credential exist, turn the backups on with: sudo systemctl enable --now borg-backup.timer"
}

readonly CLAUDE_PROVISIONER="$ZDOTDIR/conf/tools/claude-sandbox.zsh"

function plan_setup_claude {
	command-has docker || { PLAN_SKIP="Docker isn't installed"; return }
	[[ -x "$CLAUDE_PROVISIONER" ]] || { PLAN_SKIP="$CLAUDE_PROVISIONER is missing"; return }
	# The user comes first and the tools last, so a run that broke off isn't done
	id claude &>/dev/null && [[ -x /usr/local/bin/claude-run && -x /usr/local/bin/dctl && -x /usr/local/bin/claude-ctx ]] \
		&& { ! can_sudo || sudo -n test -f /etc/sudoers.d/10-claude-run -a -f /etc/sudoers.d/99-claude } && return 0
	plan_needs_root || return 0
	PLAN=(
		"Create the system user 'claude' (groups adm and systemd-journal), which can read the logs, and read and write the Docker project you name through its group"
		"Install claude-run, dctl (limited Docker control) and claude-ctx in /usr/local/bin"
		"Let your account run claude-run as 'claude' without a password (/etc/sudoers.d/10-claude-run)"
		"Let 'claude' run these as root without a password (/etc/sudoers.d/99-claude): dctl, docker start/stop/restart on any container, and commands that only read the state of Docker, systemd, the logs, the firewall and the disks"
	)
	PLAN_NOTES=("Whoever controls 'claude' can change that project's stacks and start them with dctl, which can amount to root on this machine")
	PLAN_DEFAULT=n
}

# Provisions the least-privilege `claude` automation user for Claude Code: its
# restricted sudo policy, the dctl Docker-control wrapper and the SessionStart
# profile hook. The provisioner is a once-per-host one-shot (it creates a user);
# naming this step re-runs it, which refreshes the policy.
function setup_claude {
	"$CLAUDE_PROVISIONER" || { print_fn -w "claude-sandbox provisioning failed"; return 1; }
	print_fn -s "claude automation user provisioned."
}

### Repo-local setup

function plan_setup_git_hooks {
	(( ${+commands[git]} )) || { PLAN_SKIP="git isn't installed"; return }
	[[ -d "$ZDOTDIR/.git" ]] || { PLAN_SKIP="$ZDOTDIR isn't a git clone"; return }

	local -r current=$(git -C "$ZDOTDIR" config --local --default '' core.hooksPath)
	[[ "$current" == "conf/hooks" ]] && return 0
	[[ -n "$current" ]] && { PLAN_SKIP="core.hooksPath is already set to '$current'"; return }

	# HTTPS clones are typically read-only mirrors where pushing (and thus the
	# hook) doesn't apply.
	local -r origin_url=$(git -C "$ZDOTDIR" config --local --default '' remote.origin.url)
	[[ "$origin_url" == (git@*|ssh://*) ]] || { PLAN_SKIP="only for clones you push from (over SSH)"; return }

	PLAN=("Set core.hooksPath=conf/hooks in this repo: commits check that lib/ and completions/ match")
}

# Points this repo's git hooksPath at conf/hooks so the pre-commit completion
# drift check runs on commits that touch lib/ or completions/.
function setup_git_hooks {
	git -C "$ZDOTDIR" config --local core.hooksPath conf/hooks \
		&& print_fn -s "Pre-commit hook enabled."
}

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
	[setup_root]="Share this zsh environment with root"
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
