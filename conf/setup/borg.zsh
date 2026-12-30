# Borg backups.
# Sourced by conf/first_init.zsh; not meant to run on its own.

readonly BORG_CONFIG="$XDG_CONFIG_HOME/borg"
readonly BORG_BIN=/usr/local/bin/borg-backup.zsh
readonly BORG_ALERT_NOTE="To be told on ntfy when a backup fails, put NTFY_URL, NTFY_TOPIC and NTFY_TOKEN (one KEY=VALUE per line) in /etc/borg/ntfy.env, readable by root only"
# Where borg-target.zsh keeps the passphrase for the service, encrypted
readonly BORG_CRED=/etc/credstore.encrypted/borg-passphrase.cred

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

# Sets reply to the borg units and drop-ins this system lacks. Existing ones are never replaced:
# hosts adapt them (another script, sandboxing...).
function missing_borg_units {
	reply=()
	has_systemd || return 0
	local -r src="$ZDOTDIR/conf/etc/systemd/system"
	local unit
	for unit in "$src"/borg-*(.N) "$src"/borg-*.d/*.conf(.N); do
		unit=${unit#$src/}
		[[ -e "/etc/systemd/system/$unit" ]] || reply+=($unit)
	done
}

function plan_setup_borg {
	command-has borg || { PLAN_SKIP="Borg isn't installed"; return }
	# Having borg doesn't mean wanting these backups, and a passphrase made here has to be kept
	PLAN_DEFAULT=n
	local -a reply
	local -r passphrase_plan="Generate a repository passphrase in /etc/borg/passphrase, readable by root only"
	local REPLY
	if [[ ! -d /etc/borg ]]; then
		PLAN+=("$passphrase_plan")
	elif can_sudo; then
		if ! sudo -n test -f /etc/borg/passphrase; then
			if sudo -n test -f "$BORG_CRED"; then
				PLAN_NOTES+=("/etc/borg/passphrase is missing, but $BORG_CRED has it. Restore it with: sudo systemd-creds decrypt --name=borg-passphrase $BORG_CRED /etc/borg/passphrase")
			else
				PLAN+=("$passphrase_plan")
			fi
		fi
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
	# A new one wouldn't match the credential the service uses
	if ! $SUDO test -f /etc/borg/passphrase && $SUDO test -f "$BORG_CRED"; then
		print_fn -w "/etc/borg/passphrase is missing, but $BORG_CRED has it. Restore it with: sudo systemd-creds decrypt --name=borg-passphrase $BORG_CRED /etc/borg/passphrase"
	elif ! $SUDO test -f /etc/borg/passphrase; then
		local passphrase
		passphrase=$(openssl rand -base64 48) && [[ -n "$passphrase" ]] \
			|| { print_fn -e "Couldn't generate a passphrase with openssl"; return 1 }
		# Renamed into place once it's whole: a run that broke off must not leave an
		# empty passphrase that later runs would keep
		print -r -- "$passphrase" | $SUDO tee /etc/borg/passphrase.new >/dev/null \
			&& $SUDO chmod 0400 /etc/borg/passphrase.new \
			&& $SUDO mv /etc/borg/passphrase.new /etc/borg/passphrase || return 1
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
		[[ "$unit" != */* ]] || as_root mkdir -p "/etc/systemd/system/${unit:h}" || return 1
		sed "s/@USER@/$USER/g" "$ZDOTDIR/conf/etc/systemd/system/$unit" \
			| as_root tee "/etc/systemd/system/$unit" >/dev/null || return 1
	done
	$SUDO systemctl daemon-reload
	print_fn -s "Installed in /etc/systemd/system: ${reply}"
	print_fn -i "Once the backup target and its credential exist, turn the backups on with: sudo systemctl enable --now borg-backup.timer"
	$SUDO test -f /etc/borg/ntfy.env || print_fn -i "$BORG_ALERT_NOTE"
}
