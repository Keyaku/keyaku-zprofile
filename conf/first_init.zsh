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

# Source ZSH files just to be sure. Sourcing .zshrc will autoload all custom functions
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

### Setup functions

# Installs system packages through pkg-install (lib/interactive/packages.zsh),
# which picks the package manager and skips what's already installed. The
# system is only refreshed and upgraded when something is actually missing.
function install_pkgs {
	local -a pkgs=(rsync patch git zsh wget curl vim fastfetch)
	if whatami Android; then
		pkgs+=(getconf mount-utils)
	elif whatami Arch; then
		pkgs+=(ttf-meslo-nerd flatpak plymouth power-profiles-daemon)
	fi
	pkg-install -u -y ${pkgs}
}

# Sets up ZSH system-wide to follow XDG Base Directory Specification
function setup_zsh {
	# Set zshenv file path
	local zshenv=$(echo "$ROOT"/etc/**/zshenv(N.))
	[[ -z "$zshenv" ]] && zshenv="$ROOT"/etc/zsh/zshenv
	[[ ! -d "${zshenv:h}" ]] && zshenv="$ROOT"/etc/zshenv

	# Add missing variables to zshenv
	if [[ ! -f "$zshenv" ]]; then
		NEEDS_RESTART=1
		$SUDO cp "$ZDOTDIR/conf/etc/zsh/zshenv" "$zshenv"
	elif ! file_contents_in -q "$ZDOTDIR/conf/etc/zsh/zshenv" "$zshenv"; then
		NEEDS_RESTART=1
		echo "Adding ZSH variables to system zshenv..."
		diff -u "$zshenv" "$ZDOTDIR/conf/etc/zsh/zshenv" > "$ZSH_CACHE_HOME"/zshenv.patch
		$SUDO patch -su -d/ -p0 -i "$ZSH_CACHE_HOME"/zshenv.patch
	fi
}

# sshd (StrictModes) ignores authorized_keys when the file, or any folder from it
# up to $HOME, is writable by group or others. Some distros (e.g. Raspberry Pi OS)
# create ~/.config that way, which locks the user out once the keys live under it.
function fix_ssh_modes {
	local -a targets=(
		"$HOME" "$HOME/.local" "$XDG_CONFIG_HOME"
		{"$XDG_CONFIG_HOME/ssh","$HOME/.ssh"}{,/authorized_keys}
	)
	# `-` follows symlinks, whose own mode is always 777
	local -aU loose=(${^targets}(N-f:g+w:) ${^targets}(N-f:o+w:))
	(( ${#loose} )) || return 0
	chmod go-w ${loose} \
		&& print_fn -i "Removed group/other write access so sshd accepts your keys: ${loose} (undo with: chmod g+w)"
}

# Sets up SSH system-wide to follow XDG Base Directory Specification
function setup_ssh {
	fix_ssh_modes || return 1

	# Set ssh_config file paths
	local ssh_system="$ROOT"/etc/ssh

	# Synchronize SSH configuration files
	if ! file_contents_in -q "$ZDOTDIR/conf/etc/ssh" "$ssh_system"; then
		echo "Synchronizing SSH conf..."
		$SUDO rsync -rzcq --no-t "$ZDOTDIR/conf/etc/ssh/" "$ssh_system"
	fi
}

# Offers to use distro-installed copies of zsh-syntax-highlighting and
# powerlevel10k instead of their vendored clones, recording each choice in
# $ZDOTDIR/user/settings.zsh.
function setup_submodules {
	local name sm_path
	local -A sm_paths=(
		[zsh-syntax-highlighting]=vendor/plugins/zsh-syntax-highlighting
		[powerlevel10k]=vendor/themes/powerlevel10k
	)
	for name sm_path in ${(kv)sm_paths}; do
		_zsubmodule_enabled $name || continue
		_zsubmodule_system_path $name || continue

		ask -B -d y "$name is installed system-wide ($REPLY). Use it instead of the vendored copy?" || continue

		mkdir -p "$ZDOTDIR/user" && print -r -- "zsubmod --off $name" >> "$ZDOTDIR/user/settings.zsh"
		zsubmod --off $name
		print_fn -s "Disabled the vendored $name in $ZDOTDIR/user/settings.zsh"
		print_fn -i "To free its disk space: rm -rf \"\$ZDOTDIR/$sm_path\""
	done
	return 0
}

# Initializes the password store with one of the user's existing GPG secret keys.
# Skipped when pass/gpg are absent, the store is already initialized, or no
# secret key exists (key creation is left to the user: `gpg --full-generate-key`).
function setup_pass {
	command-has -a pass gpg || return 0

	local store="${PASSWORD_STORE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/password-store}"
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

# Points PulseAudio clients at the XDG cookie path (PULSE_COOKIE from the
# pulseaudio extension) through the per-user client.conf, for clients that start
# without the session environment. Per-user because the path is this user's.
function setup_pulse {
	(( ${+commands[pulseaudio]} || ${+commands[pactl]} )) || return 0
	local -r conf="$XDG_CONFIG_HOME/pulse/client.conf"
	local -r cookie="$XDG_CONFIG_HOME/pulse/cookie"
	[[ -f "$conf" ]] && [[ "$(<"$conf")" == *cookie-file* ]] && return 0

	ask -B -d y "Set PulseAudio's cookie-file to $cookie in $conf?" || return 0
	mkdir -p "${conf:h}" && print -r -- "cookie-file = $cookie" >> "$conf" || return 1
	print_fn -s "PulseAudio clients now read their cookie from $cookie"
}

# Registers this repo's Syncthing folders (SSH, GnuPG, the user/ overlay) under
# fixed folder IDs, so peers that run this too get the same folders offered, and
# installs their ignore rules from conf/syncthing/. Syncthing never syncs
# .stignore itself, so it only holds `#include .stglobalignore` plus rules local
# to this machine; the generated .stglobalignore is a normal file and syncs.
# Pairing devices and sharing folders with them stays manual (Syncthing GUI).
function setup_syncthing {
	local -a st
	if command-has syncthing; then
		st=(syncthing)
	elif flatpak info --user com.github.zocker_160.SyncThingy &>/dev/null; then
		st=(flatpak run --command=syncthing com.github.zocker_160.SyncThingy)
	else
		return 0
	fi
	local -a existing
	existing=(${(f)"$("${st[@]}" cli config folders list 2>/dev/null)"}) || {
		print_fn -w "Syncthing isn't running; start it and re-run this step to set up its folders"
		return 0
	}

	local -r templates="$ZDOTDIR/conf/syncthing"

	# Writes DIR/.stglobalignore from the templates and, unless it already
	# includes it, rewrites DIR/.stignore to include it, keeping any old rules
	# the templates don't have as machine-local ones (old file kept as .bak).
	install_ignores() {
		local id=$1 dir=$2
		local global="$dir/.stglobalignore" local_file="$dir/.stignore"
		{
			print -r -- "// Generated by first_init.zsh from conf/syncthing/ in the zsh repo; edit there."
			print -r -- "// Synced to every peer; included by each peer's own .stignore."
			print
			<"$templates/$id.stignore"
			print
			<"$templates/common.stignore"
		} >| "$global" || return 1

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

	local -a folders=(
		ssh-config "SSH" "$SSH_HOME"
		gnupg-home "GNUPGHOME" "$GNUPGHOME"
		zsh-user "zsh user overlay" "$ZDOTDIR/user"
	)
	local id label dir current
	for id label dir in ${folders}; do
		[[ -n "$dir" ]] || continue
		ask -B -d y "Sync $label ($dir) with Syncthing as folder '$id'?" || continue
		dir=${dir:A}
		[[ -d "$dir" ]] || mkdir -p "$dir" || return 1
		install_ignores "$id" "$dir" || { print_fn -e "Couldn't write the ignore files in $dir"; return 1; }

		if (( ${existing[(Ie)$id]} )); then
			current=$("${st[@]}" cli config folders "$id" path get)
			current=${current/#\~/$HOME}
			[[ "${current:A}" == "$dir" ]] || print_fn -w "Syncthing folder '$id' points at $current, not $dir"
			print_fn -s "Updated the ignore rules of Syncthing folder '$id'"
		else
			"${st[@]}" cli config folders add --id "$id" --label "$label" --path "$dir" || return 1
			print_fn -s "Added Syncthing folder '$id' ($dir). Share it with your devices in the Syncthing GUI"
		fi
	done

	# Private keys outside keys/ sync unless they use the default id_* names
	if [[ -d "$SSH_HOME" ]]; then
		local f first_line
		for f in "$SSH_HOME"/**/*(.N); do
			[[ "$f" == "$SSH_HOME"/keys/* || "${f:t}" == id_* ]] && continue
			read -r first_line < "$f" 2>/dev/null || continue
			[[ "$first_line" == "-----BEGIN "*"PRIVATE KEY-----" ]] && \
				print_fn -w "Private key outside keys/ will sync to your peers: $f (move it into $SSH_HOME/keys/)"
		done
	fi
	return 0
}

# Sets up systemd system-wide to follow XDG Base Directory Specification
function setup_systemd {
	# Synchronize /etc/systemd. -p preserves the source file modes so the
	# system-sleep helper stays 0755 while drop-in .conf files stay 0644.
	if ! file_contents_in -q "$ZDOTDIR/conf/etc/systemd" /etc/systemd; then
		NEEDS_RESTART=1
		echo "Synchronizing systemd conf..."
		$SUDO rsync -rzcpq --no-t "$ZDOTDIR/conf/etc/systemd/" "/etc/systemd"
	fi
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
	rsync -rzcq --no-t "$ZDOTDIR/conf/home/termux/" "$HOME/.termux"
	local -a boot_scripts=("$HOME"/.termux/boot/**/*.sh(-.N))
	(( ${#boot_scripts} )) && chmod ug+x ${boot_scripts}

	# TODO: Install rish and add it to path
	return 0
}

# Sets up XDG configuration and dotdirs locations
function setup_xdg {
	# Disable xdg-user-dirs-update from firing on every login
	# (without an `enabled` line of its own, the system-wide user-dirs.conf applies)
	local -r user_dirs_conf="$XDG_CONFIG_HOME/user-dirs.conf"
	if ! \grep -qs '^enabled=False' "$user_dirs_conf"; then
		if \grep -qs '^enabled=' "$user_dirs_conf"; then
			sed -i 's;^enabled=.*;enabled=False;' "$user_dirs_conf"
		else
			print -r -- 'enabled=False' >> "$user_dirs_conf"
		fi && print_fn -i "Disabled xdg-user-dirs-update in $user_dirs_conf (remove its 'enabled' line to undo)"
	fi

	# Relocate .config and .cache directories
	local -a dotdirs=(cache config)
	local dotdir
	for dotdir in ${dotdirs}; do
		if [[ -d "$HOME/.$dotdir" && ! -L "$HOME/.$dotdir" ]]; then
			rsync -Praz "$HOME/.$dotdir/" "$HOME/.local/$dotdir"
			rm -rf "$HOME/.$dotdir"
			ln -s "$HOME/.local/$dotdir" "$HOME/.$dotdir"
		fi
	done
	# rsync gave ~/.local/config the mode ~/.config had
	fix_ssh_modes || return 1

	# Units of the systemd user manager that use gpg (e.g. to sign commits) need
	# GNUPGHOME too. Set per user, not in pam_env or /etc/systemd: gpg fails when
	# the directory it names doesn't exist, as for root and service accounts.
	local -r gnupg_home="${XDG_DATA_HOME:-$HOME/.local/share}/gnupg"
	local -r gnupg_conf="${XDG_CONFIG_HOME:-$HOME/.local/config}/systemd/user.conf.d/gnupg.conf"
	if [[ -d "$gnupg_home" && ! -e "$gnupg_conf" ]] && has_systemd; then
		mkdir -p "${gnupg_conf:h}"
		print -l -- '[Manager]' "ManagerEnvironment=\"GNUPGHOME=${gnupg_home/#$HOME/%h}\"" > "$gnupg_conf"
		print_fn -i "Set GNUPGHOME for systemd user units in $gnupg_conf, from the next login or 'systemctl --user daemon-reload' (delete it to undo)"
	fi

	# Make XDG_CONFIG_HOME and XDG_CACHE_HOME exist outside zsh too, since
	# /etc/zsh/zshenv only reaches processes started from zsh: logins get them
	# from pam_env (per user, through @{HOME}), and commands run as root through
	# sudo (which resets the environment) from an env_file. Without them, ssh
	# refuses ssh_config paths built from ${XDG_CONFIG_HOME}. The systemd user
	# manager gets them from conf/etc/systemd/user.conf.d/xdg.conf.
	[[ -n "$SUDO" ]] || return 0
	local name dir

	local -r pam_env=/etc/security/pam_env.conf
	if [[ -f "$pam_env" ]]; then
		for name dir in XDG_CONFIG_HOME config XDG_CACHE_HOME cache; do
			\grep -Eq "^${name}[[:space:]]" "$pam_env" && continue
			print -r -- "${name} DEFAULT=@{HOME}/.local/${dir}" | $SUDO tee -a "$pam_env" >/dev/null \
				&& print_fn -i "Added ${name} to ${pam_env} (remove that line to undo)"
		done
	fi

	(( ${+commands[visudo]} )) && [[ -d /etc/sudoers.d ]] || return 0
	local -r root_home=$(getent passwd root | cut -d: -f6)
	local -r env_file=/etc/sudo-root.env sudoers_file=/etc/sudoers.d/50-xdg-env
	local tmp_env=$(mktemp) tmp_sudoers=$(mktemp)
	print -l -- "XDG_CONFIG_HOME=${root_home}/.local/config" "XDG_CACHE_HOME=${root_home}/.local/cache" > "$tmp_env"
	print -r -- "Defaults>root env_file=${env_file}" > "$tmp_sudoers"
	if ! $SUDO cmp -s "$tmp_env" "$env_file" || ! $SUDO cmp -s "$tmp_sudoers" "$sudoers_file"; then
		# Never install a sudoers file visudo rejects: a broken one locks sudo out
		if visudo -cqf "$tmp_sudoers"; then
			$SUDO install -m 0644 -o root -g root "$tmp_env" "$env_file" \
				&& $SUDO install -m 0440 -o root -g root "$tmp_sudoers" "$sudoers_file" \
				&& print_fn -i "Set the XDG variables for sudo as root in ${env_file} via ${sudoers_file} (delete both to undo)"
		else
			print_fn -e "visudo rejected the generated ${sudoers_file:t}; skipped the sudo part"
		fi
	fi
	rm -f "$tmp_env" "$tmp_sudoers"
}

# Sets up some pacman configuration and hooks
function setup_pacman {
	# Prepare rehash hook, to work with this repo's pacman plugin
	if [[ ! -f /etc/pacman.d/hooks/zsh.hook ]]; then
		[[ -d /etc/pacman.d/hooks ]] || $SUDO mkdir -p /etc/pacman.d/hooks
		$SUDO cp "$SCRIPT_DIR"/etc/pacman/hooks/zsh.hook /etc/pacman.d/hooks/.
	fi
}

# Installs this ZSH environment for the root user (sparse ZDOTDIR: symlinked
# code dirs, copied startup files, independent user-config space).
function setup_root {
	(( ${+commands[sudo]} )) || return 1

	ask -Bd n -p "Would you like to install this ZSH environment for the root user?" || return 0

	local root_home=$(getent passwd root | cut -d: -f6)
	local root_zdotdir="${root_home}/.local/config/zsh"

	if [[ -d "$root_zdotdir" && ! -L "$root_zdotdir" ]]; then
		sudo mv "$root_zdotdir" "${root_zdotdir}.bak"
		print_fn -i "Backed up $root_zdotdir to ${root_zdotdir}.bak"
	fi

	sudo mkdir -p "$root_zdotdir"

	# Symlink shared code directories — always reflect the live repo state
	local dir
	for dir in lib extensions zstages vendor conf completions; do
		[[ -e "$ZDOTDIR/$dir" ]] || continue
		sudo ln -sfn "$ZDOTDIR/$dir" "$root_zdotdir/$dir"
	done

	# Independent: root has its own custom dir and no .p10k.zsh by default
	sudo mkdir -p "$root_zdotdir/custom/themes"

	# Symlink the powerlevel10k theme so root can opt into p10k by dropping a
	# .p10k.zsh into its $ZDOTDIR (10-setup.zsh gates ZSH_THEME on this file).
	if [[ -e "$ZDOTDIR/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme" ]]; then
		sudo ln -sfn "$ZDOTDIR/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme" \
			"$root_zdotdir/custom/themes/powerlevel10k.zsh-theme"
	fi

	# Copy startup entry point files (stable boilerplate; sync manually if they change)
	local f
	for f in .zshenv .zprofile .zshrc .zlogin .zlogout; do
		[[ -f "$ZDOTDIR/$f" ]] || continue
		sudo cp "$ZDOTDIR/$f" "$root_zdotdir/$f"
	done

	print_fn -s "Root ZSH environment installed at $root_zdotdir."
}

# Sets up Flatpak user repo and base packages
function setup_flatpak {
	local fp_install=user
	flatpak-installations | \grep -q user || flatpak --user remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo
	if flatpak-installations | \grep -q system; then
		if ask -Bd y -p "Flatpak: Would you like to remove the default system flathub repo?"; then
			$SUDO flatpak --system remote-delete flathub
		else
			fp_install=system
		fi
	fi

	# Install base apps
	local -a fp_apps=(flatseal missioncenter)
	if ! flatpak-has -i ${fp_apps}; then
		flatpak --$fp_install --noninteractive -y install ${fp_apps}
	fi
}

# Sets up DE (Desktop Environment)
function setup_de {
	if [[ "$XDG_CURRENT_DESKTOP" == KDE ]]; then
		# Install required packages
		pkg-install kdeconnect
		# FIXME: Set Monospace font to the insalled Meslo Nerd font
		#qt6ct -set monospace_font "MesloLGS Nerd Font Mono"

	fi
	# TODO: Add other DEs
	return 0
}

# Routes Steam launches through conf/home/bin/steam-xdg-wrap.zsh, which runs the
# client in a rootless mount namespace so Steam's XDG-ignoring $HOME writes
# (steamwebhelper hardcodes ~/.pki/nssdb, games scatter ~/.<game> dirs) never hit
# the real $HOME. Symlinks the wrapper into ~/.local/bin, installs a user
# steam.desktop override pointing every Exec= at it (so menu / steam:// launches
# are wrapped too), and retires any live ~/.pki. The wrapper's mode is chosen at
# launch via $STEAM_XDG_MODE (bind|private, default bind); set it in this setup's
# env to bake `env STEAM_XDG_MODE=…` into the desktop Exec. See home-dotfile-cleanup.
function setup_steam_xdg {
	command-has steam || return 0

	local script="$ZDOTDIR/conf/home/bin/steam-xdg-wrap.zsh"
	local bin="$HOME/.local/bin/steam-xdg-wrap.zsh"
	[[ -d "${bin:h}" ]] || mkdir -p "${bin:h}"
	if [[ ! -L "$bin" || "$(readlink -f "$bin")" != "$script" ]]; then
		ln -sfn "$script" "$bin"
		print_fn -s "Steam XDG wrapper linked: $bin -> $script"
	fi

	command-has bwrap || \
		print_fn -w "bwrap not installed — Steam will launch unwrapped until it is (pkg: bubblewrap)."

	# Launch command the override points at: the wrapper, optionally prefixed with
	# `env STEAM_XDG_MODE=<mode> [STEAM_XDG_SHARE=…]` so GUI launches use a
	# non-default mode. For `private`, pre-share the standard user dirs (resolved
	# via xdg-user-dir, existing only — Documents/Pictures may be XDG-relocated)
	# so Steam's file dialogs and games still reach Documents/Downloads/Pictures/
	# Videos; any inherited $STEAM_XDG_SHARE is merged in.
	local launch="$bin"
	if [[ "$STEAM_XDG_MODE" == private ]]; then
		local -a shares=()
		if command-has xdg-user-dir; then
			local key p
			for key in DOCUMENTS DOWNLOAD PICTURES VIDEOS; do
				p=$(xdg-user-dir "$key" 2>/dev/null)
				[[ -n "$p" && -d "$p" && "$p" != "$HOME" ]] && shares+=("$p")
			done
		fi
		[[ -n "$STEAM_XDG_SHARE" ]] && shares+=(${(s.:.)STEAM_XDG_SHARE})
		launch="env STEAM_XDG_MODE=private"
		(( ${#shares} )) && launch+=" STEAM_XDG_SHARE=${(uj.:.)shares}"
		launch+=" $bin"
	elif [[ -n "$STEAM_XDG_MODE" && "$STEAM_XDG_MODE" != bind ]]; then
		launch="env STEAM_XDG_MODE=${STEAM_XDG_MODE} $bin"
	fi

	# User-level steam.desktop override: copy the system entry verbatim and point
	# every Exec= (main action, sub-actions, steam:// handler) at the launch cmd.
	# Regenerate when missing, when the system entry is newer, or when the baked
	# launch command has changed (e.g. mode/share switch).
	local sys=/usr/share/applications/steam.desktop
	local override="${XDG_DATA_HOME:-$HOME/.local/share}/applications/steam.desktop"
	if [[ -r "$sys" ]]; then
		if [[ ! -e "$override" || "$override" -ot "$sys" ]] || \
		   ! grep -qF -- "Exec=$launch " "$override"; then
			sed "s#/usr/bin/steam#$launch#g" "$sys" > "$override"
			command-has update-desktop-database && \
				update-desktop-database "${override:h}" 2>/dev/null
			print_fn -s "Steam desktop override installed: $override"
		fi
	else
		print_fn -w "$sys not found — skipping desktop override (run after Steam is installed)."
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
	if [[ "$STEAM_XDG_MODE" == private && -d "$HOME/.steam" && ! -L "$HOME/.steam" ]]; then
		if pgrep -u "$UID" -x steam >/dev/null; then
			print_fn -w "Steam is running: close it and run this step again to move ~/.steam into the private home."
		else
			xdg-migrate "$HOME/.steam" "${XDG_STATE_HOME:-$HOME/.local/state}/steam/.steam"
		fi
	fi

	return 0
}

# Routes tools that hardcode a dotdir in $HOME through conf/home/bin/xdg-home-wrap.sh,
# which runs them with HOME under $XDG_DATA_HOME (see the mapping there). Links the
# wrapper into ~/.local/bin under each installed tool's name, then retires the
# tool's ~/.<dotdir>: a real dir is migrated to <fake HOME>/.<dotdir>; a symlink
# (the older layout, pointing at the data) is dropped, and data that sat directly
# in the fake HOME is moved one level down into .<dotdir>.
function setup_xdg_home_wrap {
	local script="$ZDOTDIR/conf/home/bin/xdg-home-wrap.sh"
	local bindir="$HOME/.local/bin" data="${XDG_DATA_HOME:-$HOME/.local/share}"
	local android="$data/android"
	# tool -> "dotdir fake-HOME" (keep in sync with the case in xdg-home-wrap.sh)
	local -A tools=(
		[adb]=".android $android"
		[fastboot]=".android $android"
		[emulator]=".android $android"
		[ollama]=".ollama $data/ollama"
		[pymobiledevice3]=".pymobiledevice3 $data/pymobiledevice3"
		[cloudflared]=".cloudflared $data/cloudflared"
		[mega-cmd]=".megaCmd $data/megaCmd"
		[mega-cmd-server]=".megaCmd $data/megaCmd"
		[mega-exec]=".megaCmd $data/megaCmd"
		# No fake HOME: the wrapper points them at the XDG npmrc instead
		[npm]="" [npx]=""
	)
	[[ -d "$bindir" ]] || mkdir -p "$bindir"

	local tool dot home target link
	for tool in ${(k)tools}; do
		# emulator is not in PATH: it lives in the SDK
		if [[ "$tool" == emulator ]]; then
			[[ -x "$android/sdk/emulator/emulator" ]] || continue
		else
			command-has "$tool" || continue
		fi
		# Its state must not move while the server has it open
		if [[ "$tool" == mega-* && -e "$HOME/.megaCmd" ]] && pgrep -x mega-cmd-server &>/dev/null; then
			print_fn -w "mega-cmd-server is running: skipping $tool (run mega-quit, then this step again)"
			continue
		fi
		link="$bindir/$tool"
		if [[ ! -L "$link" || "$(readlink -f "$link")" != "$script" ]]; then
			[[ -e "$link" && ! -L "$link" ]] && { print_fn -w "$link exists and is not a symlink: skipping $tool"; continue; }
			ln -sfn "$script" "$link" && print_fn -s "XDG HOME wrapper linked: $link"
		fi

		[[ -n "${tools[$tool]}" ]] || continue
		dot="${tools[$tool][(w)1]}" home="${tools[$tool][(w)2]}"
		target="$home/$dot"
		if [[ -L "$HOME/$dot" ]]; then
			if [[ "$(readlink -f "$HOME/$dot")" == "$(readlink -f "$home")" && ! -e "$target" ]]; then
				mv "$home" "$home.tmp" && mkdir -p "$home" && mv "$home.tmp" "$target" &&
					print_fn -s "Moved $home into $target"
			fi
			rm -f "$HOME/$dot" && print_fn -s "Removed the ~/$dot symlink"
		elif [[ -d "$HOME/$dot" ]]; then
			xdg-migrate "$HOME/$dot" "$target"
		fi
	done

	# The emulator writes its console token next to .android in the fake HOME.
	[[ -f "$HOME/.emulator_console_auth_token" ]] &&
		mv "$HOME/.emulator_console_auth_token" "$android/" &&
		print_fn -s "Moved ~/.emulator_console_auth_token into $android"
	return 0
}

# Symlinks this repo's borg config into $XDG_CONFIG_HOME/borg so borg-backup.zsh
# (run as root via sudo) finds borg-config.json + excludes/. Per-host settings
# go in borg-config.override.json — gitignored via `*.override.*`.
function setup_borg {
	command-has borg || return 0

	# Repo passphrase: /etc/borg (0700) holds the plaintext passphrase (0400),
	# the source of truth from which a host can derive a systemd-creds encrypted
	# credential. Generate once and never overwrite — clobbering it would orphan
	# any existing repo. SD formatting, the mount unit, the encrypted credential
	# and the per-host override config are deliberately NOT handled here; those
	# are one-shots that vary per machine.
	$SUDO install -d -m 0700 -o root -g root /etc/borg
	if ! $SUDO test -f /etc/borg/passphrase; then
		openssl rand -base64 48 | $SUDO tee /etc/borg/passphrase >/dev/null
		$SUDO chmod 0400 /etc/borg/passphrase
		$SUDO chown root:root /etc/borg/passphrase
		print_fn -s "Generated borg passphrase: /etc/borg/passphrase"
	fi

	local src="$ZDOTDIR/conf/home/borg"
	local dest="${XDG_CONFIG_HOME:-$HOME/.local/config}/borg"

	[[ -L "$dest" && "$(readlink -f "$dest")" == "$src" ]] && return 0

	if [[ -e "$dest" && ! -L "$dest" ]]; then
		mv "$dest" "${dest}.bak"
		print_fn -i "Backed up $dest to ${dest}.bak"
	fi

	mkdir -p "${dest:h}"
	ln -sfn "$src" "$dest"
	print_fn -s "Borg config linked: $dest -> $src"

	# Expose the nightly runner on sudo's secure_path so `sudo borg-backup.zsh`
	# resolves. The target provisioner (conf/tools/borg-target.zsh) is a
	# once-per-host one-shot and is deliberately NOT linked — run it by path.
	local script="$ZDOTDIR/conf/home/bin/borg-backup.zsh"
	local bin="/usr/local/bin/borg-backup.zsh"
	if [[ ! -L "$bin" || "$(readlink -f "$bin")" != "$script" ]]; then
		$SUDO ln -sfn "$script" "$bin"
		print_fn -s "Borg script linked: $bin -> $script"
	fi
}

# Provisions the least-privilege `claude` automation user for Claude Code: its
# restricted sudo policy, the dctl Docker-control wrapper and the SessionStart
# profile hook. Skipped if docker is absent. The provisioner is a once-per-host
# one-shot (it creates a user), so it is run by path rather than auto-applied
# on every login. Re-running is idempotent.
function setup_claude {
	command-has docker || return 0

	local script="$ZDOTDIR/conf/tools/claude-sandbox.zsh"
	[[ -x "$script" ]] || return 0

	if id claude &>/dev/null; then
		print_fn -i "claude automation user already present — re-run $script by hand to refresh policy"
		return 0
	fi

	if ask -B -d n "Provision the least-privilege 'claude' user for Claude Code now?"; then
		"$script" || { print_fn -w "claude-sandbox provisioning failed"; return 1; }
		print_fn -s "claude automation user provisioned."
	fi
}

### Repo-local setup

# Points this repo's git hooksPath at conf/hooks so the pre-commit completion
# drift check runs on commits that touch lib/ or completions/.
function setup_git_hooks {
	(( ${+commands[git]} )) || return 1
	[[ -d "$ZDOTDIR/.git" ]] || return 0

	local current
	current=$(git -C "$ZDOTDIR" config --local --default '' core.hooksPath)
	[[ "$current" == "conf/hooks" ]] && return 0

	if [[ -n "$current" ]]; then
		print_fn -w "core.hooksPath is already set to '$current' — leaving as-is"
		return 0
	fi

	# Only prompt when the remote is cloned over SSH; HTTPS clones are typically
	# read-only mirrors where pushing (and thus the hook) doesn't apply.
	local origin_url
	origin_url=$(git -C "$ZDOTDIR" config --local --default '' remote.origin.url)
	if [[ "$origin_url" != (git@*|ssh://*) ]]; then
		return 0
	fi

	ask -Bd y -p "Enable repo pre-commit hook for completions drift check (sets core.hooksPath=conf/hooks)?" || return 0

	git -C "$ZDOTDIR" config --local core.hooksPath conf/hooks
	print_fn -s "Pre-commit hook enabled."
}

### Function filters

# Base functions for all platforms
typeset -ra BASE_FUNCTIONS=(install_pkgs setup_submodules setup_zsh setup_ssh setup_pass setup_git_hooks)
# Android functions
typeset -ra ANDROID_FUNCTIONS=(setup_termux)
# Linux functions
typeset -ra LINUX_FUNCTIONS=(setup_xdg setup_de setup_pulse setup_steam_xdg setup_xdg_home_wrap setup_syncthing setup_root setup_borg setup_claude)
# Arch Linux functions
typeset -ra ARCH_FUNCTIONS=(setup_pacman)

# What each step does, shown when asking whether to run it
typeset -rA FN_DESCRIPTIONS=(
	[install_pkgs]="Install base packages (git, zsh, rsync, curl, vim, fastfetch…) with the system's package manager"
	[setup_zsh]="Make zsh read this ZDOTDIR system-wide (/etc/zsh/zshenv)"
	[setup_ssh]="Sync the XDG-aware SSH client/server drop-ins into /etc/ssh"
	[setup_termux]="Set up Termux (mirrors, storage, .termux config)"
	[setup_xdg]="Disable xdg-user-dirs-update, move ~/.config, ~/.cache under ~/.local, and set the XDG variables for logins and sudo (pam_env, sudoers.d)"
	[setup_de]="Install desktop extras (KDE: kdeconnect)"
	[setup_steam_xdg]="Wrap Steam so it stops creating ~/.pki and ~/.steam"
	[setup_xdg_home_wrap]="Wrap adb, fastboot, emulator, ollama, pymobiledevice3, cloudflared, MEGAcmd and npm so their dotdirs stay out of \$HOME"
	[setup_root]="Share this zsh environment with root (sparse ZDOTDIR)"
	[setup_borg]="Link this repo's borg config into \$XDG_CONFIG_HOME/borg"
	[setup_flatpak]="Set up the Flatpak user repo and base packages"
	[setup_systemd]="Sync this repo's systemd drop-ins into /etc/systemd"
	[setup_pacman]="Install the pacman hook that rehashes zsh commands"
)
# Steps that already ask before doing anything, so main doesn't ask again
typeset -ra SELF_PROMPTING=(setup_submodules setup_pass setup_pulse setup_syncthing setup_claude setup_git_hooks)

### Main function

function main {
	local -r usage=(
		"Usage: ${SCRIPT_NAME} [OPTION...] [STEP...]"
		"\t[-h|--help]"
		"\t[-l|--list] : List the steps available on this system"
		"\t[-y|--yes]  : Run every step without asking (steps with their own prompts still ask)"
		"\tSTEP...     : Run only these steps, in this order, without asking first"
		"\t             (steps with their own prompts still ask); the record in"
		"\t             conf/.first_init is left as it is"
	)
	local f_help f_list f_yes
	zparseopts -D -F -K -- {h,-help}=f_help {l,-list}=f_list {y,-yes}=f_yes || return 1
	if (( ${#f_help} )); then
		>&2 print -l $usage
		return 0
	fi

	# Gather the steps available on this system
	local -A fn_results
	local -a fn_to_run=($BASE_FUNCTIONS)
	if whatami Android; then
		fn_to_run+=($ANDROID_FUNCTIONS)
	else
		fn_to_run+=($LINUX_FUNCTIONS)
		command-has flatpak && fn_to_run+=(setup_flatpak)
		has_systemd && fn_to_run+=(setup_systemd)
		whatami Arch && fn_to_run+=($ARCH_FUNCTIONS)
	fi

	if (( ${#f_list} )); then
		local fn
		for fn in ${fn_to_run}; do
			print -r -- "${(r:20:)fn}${FN_DESCRIPTIONS[$fn]:-(asks for itself)}"
		done
		return 0
	fi

	# Named steps: run only those, without main's own prompt
	local -i f_named=0
	if (( $# )); then
		local -a unknown=(${@:|fn_to_run})
		if (( ${#unknown} )); then
			print_fn -e "Unknown or unavailable step(s) on this system: ${unknown}"
			>&2 print "Run '${SCRIPT_NAME} --list' to see the available steps."
			return 1
		fi
		fn_to_run=("$@")
		f_named=1
	fi

	local -i fn_completed=0 fn_total=${#fn_to_run}

	# Run all functions
	local fn_current
	local -a fn_skipped=()
	for fn_current in ${fn_to_run}; do
		fn_results[$fn_current]=0
		# Ask first unless told not to; a declined step counts as done so the
		# "not initialized" warning in zstages/rc/00-init.zsh stays quiet.
		if (( ! ${#f_yes} && ! f_named )) && (( ! ${SELF_PROMPTING[(Ie)$fn_current]} )) \
			&& ! ask -B -d y "${FN_DESCRIPTIONS[$fn_current]:-$fn_current}? ($fn_current)"; then
			fn_skipped+=($fn_current)
			fn_results[$fn_current]=1
			continue
		fi
		if $fn_current; then
			(( fn_completed++ ))
			fn_results[$fn_current]=1
		fi
	done
	fn_completed=${(vM)#fn_results:#1}
	local -a fn_failed=(${(k)fn_results[(R)0]})

	# Named steps are a partial run; only a full run updates the record
	if (( f_named )); then
		if (( ${#fn_failed} )); then
			print_fn -e "Failed: ${fn_failed}"
			return 1
		fi
		echo "${SCRIPT_NAME}: Done: ${fn_to_run}"
		return 0
	fi

	echo "$fn_completed/$fn_total" > "$SCRIPT_DIR/.first_init"

	# Mini report
	if (( $fn_completed/$fn_total )); then
		echo "${SCRIPT_NAME}: First-time initialization completed successfully."
		(( ${#fn_skipped} )) && echo "${SCRIPT_NAME}: Skipped by choice: ${fn_skipped}"
		if (( $NEEDS_RESTART )); then
			echo "${SCRIPT_NAME}: Restart your system for changes to take effect."
		fi
		[[ -d "$ZDOTDIR/user" ]] || \
			echo "${SCRIPT_NAME}: For your own settings and overrides, see $ZDOTDIR/conf/user.example/README.md"
	else
		print_fn -w "$fn_completed/$fn_total functions completed."
		echo "${SCRIPT_NAME}: The following functions failed: ${fn_failed}"
		return 1
	fi
}

####################
# Main
####################

main "$@"
