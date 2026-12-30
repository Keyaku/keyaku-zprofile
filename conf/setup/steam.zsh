# Steam wrapped so it leaves $HOME alone.
# Sourced by conf/first_init.zsh; not meant to run on its own.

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
		if (( ${#shares} )); then
			# Quoted as desktop entries want it, when it has more than plain characters
			local share="STEAM_XDG_SHARE=${(uj.:.)shares}" char
			if [[ "$share" == *[^[:alnum:]_./:=+,@-]* ]]; then
				share=${share//\\/\\\\\\\\}
				for char in '"' '`' '$'; do
					share=${share//$char/\\\\$char}
				done
				share="\"${share//\%/%%}\""
			fi
			REPLY+=" $share"
		fi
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
		# \, & and the delimiter mean something in sed's replacement
		local escaped=${launch//\\/\\\\}
		escaped=${${escaped//&/\\&}//\#/\\#}
		sed "s#/usr/bin/steam#$escaped#g" "$STEAM_DESKTOP" > "$STEAM_OVERRIDE" || return 1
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
