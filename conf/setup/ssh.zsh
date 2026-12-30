# SSH client and server configuration.
# Sourced by conf/first_init.zsh; not meant to run on its own.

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
			local -a earlier=() list=(sh -c 'cd "$1" && for f in *.conf; do [ "$f" \< 99-user.conf ] && grep -Eils "^[[:space:]]*(PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitRootLogin)[[:space:]]+yes" "$f"; done' sh "$ROOT/etc/ssh/sshd_config.d")
			if can_sudo; then
				earlier=(${(f)"$(sudo -n "${list[@]}" 2>/dev/null)"})
			else
				earlier=(${(f)"$("${list[@]}" 2>/dev/null)"})
				local -a hidden=("$ROOT"/etc/ssh/sshd_config.d/*.conf(N^R))
				hidden=(${(M)hidden:#*/([0-8]*|9[0-8]*)})
				[[ -n "$SUDO" && -d "$ROOT"/etc/ssh/sshd_config.d ]] && { (( ${#hidden} )) || [[ ! -r "$ROOT"/etc/ssh/sshd_config.d ]] } \
					&& PLAN_NOTES+=("Files in $ROOT/etc/ssh/sshd_config.d that only root can read may still allow passwords; check with: sudo sshd -T | grep -iE 'passwordauth|kbdinter'")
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
