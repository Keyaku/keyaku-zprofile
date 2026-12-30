# XDG directories for logins, sudo, systemd and leftover dotdirs.
# Sourced by conf/first_init.zsh; not meant to run on its own.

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
	local -r root_home=~root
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
	# An app may have created SRC again meanwhile: ln would then put the link inside it
	if ! ln -s "$dst" "$src" || [[ ! -L "$src" ]]; then
		[[ -L "$src/${dst:t}" ]] && rm -f "$src/${dst:t}"
		print_fn -e "Moved $src into $dst, but something created $src again; run this step again to link it"
		return 1
	fi
	print_fn -i "Moved $src into $dst and linked it"
}

# Sets up XDG configuration and dotdirs locations
function setup_xdg {
	# Disable xdg-user-dirs-update from firing on every login
	if user_dirs_enabled; then
		local -r user_dirs="$XDG_CONFIG_HOME/user-dirs.conf"
		if \grep -Eq '^enabled=' "$user_dirs" 2>/dev/null; then
			sed -i 's;^enabled=.*;enabled=False;' "$user_dirs"
		else
			append_line "$user_dirs" "enabled=False"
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
		mkdir -p "${GNUPG_CONF:h}" \
			&& print -l -- '[Manager]' "ManagerEnvironment=\"GNUPGHOME=${GNUPG_DATA/#$HOME/%h}\"" > "$GNUPG_CONF" || return 1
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
		append_line "$pam_env" "${name} DEFAULT=@{HOME}/.local/${dir}" $SUDO \
			&& print_fn -i "Added ${name} to ${pam_env} (remove that line to undo)" || return 1
	done

	sudo_env_missing || return 0
	local -r tmp_env=$(mktemp) tmp_sudoers=$(mktemp)
	local -i retval=0
	sudo_env_contents > "$tmp_env"
	sudoers_contents > "$tmp_sudoers"
	# Never install a sudoers file visudo rejects: a broken one locks sudo out
	if visudo -cqf "$tmp_sudoers"; then
		# Renamed into place, so sudo never reads half a file; it ignores names with a
		# dot. Group 0, since it isn't called root everywhere (macOS)
		$SUDO install -m 0644 -o root -g 0 "$tmp_env" "$SUDO_ENV_FILE" \
			&& $SUDO install -m 0440 -o root -g 0 "$tmp_sudoers" "$SUDOERS_FILE.new" \
			&& $SUDO mv -f "$SUDOERS_FILE.new" "$SUDOERS_FILE" \
			&& print_fn -i "Set the XDG variables for sudo as root in ${SUDO_ENV_FILE} via ${SUDOERS_FILE} (delete both to undo)"
		retval=$?
	else
		print_fn -e "visudo rejected the generated ${SUDOERS_FILE:t}; skipped the sudo part"
		retval=1
	fi
	rm -f "$tmp_env" "$tmp_sudoers"
	return retval
}
