# The repo this environment runs from: this file's real path, since a ZDOTDIR can
# link to one elsewhere. Repo-level files like conf/vendor.tsv live there. Root has
# a copy instead (see conf/setup/root.zsh), which counts as its own repo.
typeset -g ZPROFILE_REPO=${${(%):-%x}:A:h:h:h}

### Systemd
function has_systemd {
	[[ -d /run/systemd/system ]] \
		&& [[ "$(</proc/1/comm)" == "systemd" ]] 2>/dev/null  # hidden with hidepid
}

# True only when the user's own session bus is reachable (i.e. safe to call `systemctl --user`)
function has_user_systemd {
	[[ -n "${XDG_RUNTIME_DIR}" ]] && has_systemd
}

if has_systemd; then
	### Systemd specific
	function systemctl-service-path {
		local out=$(systemctl cat "$@" 2>/dev/null | awk '/^# /{sub(/^# /, ""); print; exit}')
		[[ -n "$out" ]] && echo "$out"
	}

	alias systemctl-show-unitpath='systemctl show -p UnitPath --value'

	### Udev control
	alias udev-reload='sudo udevadm control --reload-rules && sudo udevadm trigger && sudo systemctl restart systemd-udevd.service'
fi

# Reads the vendored repos from conf/vendor.tsv into reply, four fields per repo:
# name, path (relative to the repo), url, branch ("-" for the remote's default).
# They're plain gitignored clones, not git submodules, so updating them never
# shows up as a change in this repo. Pure zsh, no fork.
function _zvendor_entries {
	reply=()
	local manifest="$ZPROFILE_REPO/conf/vendor.tsv" line
	[[ -r "$manifest" ]] || return 1
	for line in "${(@f)$(<$manifest)}"; do
		[[ -z "${line//[[:space:]]}" || "$line" == \#* ]] && continue
		reply+=("${(@ps:\t:)line}")
	done
}

# Whether the vendored repo NAME is enabled. NAME is the last component of its
# path in conf/vendor.tsv (ohmyzsh, powerlevel10k, zsh-syntax-highlighting).
# Enabled unless the user set `zstyle ':zprofile:submodules:NAME' enabled no`
# (e.g. in $ZDOTDIR/user/settings.zsh). A disabled submodule is neither
# fetched by `zupdate --submodules` nor loaded.
function _zsubmodule_enabled {
	zstyle -T ":zprofile:submodules:${1:t}" enabled
}

# Shared implementation of zext and zsubmod. Sets `zstyle "CTX:NAME" enabled
# yes|no` for every NAME after --on/--off; with no arguments, lists each known
# NAME and whether it's enabled. Parsed by hand because zparseopts can't take a
# list of values per flag.
function _ztoggle {
	local -r ctx=$1 kind=$2 known_var=$3
	shift 3
	local -a known=(${(P)known_var})
	local -r usage=(
		"Usage: ${funcstack[2]} [(--on|--off) NAME...]..."
		"\t[-h|--help]     : Print this help message"
		"\t[--on NAME...]  : Enable each ${kind} named"
		"\t[--off NAME...] : Disable each ${kind} named ('*' matches all; a name always wins over '*')"
		"With no arguments, lists each ${kind} and whether it's enabled."
		"Changes apply to shells started afterwards; call it from \$ZDOTDIR/user/settings.zsh to keep them."
	)

	if (( ! $# )); then
		local name
		for name in ${known}; do
			zstyle -T "${ctx}:${name}" enabled && printf '%-28s on\n' "$name" || printf '%-28s off\n' "$name"
		done
		return 0
	fi

	local arg flag state
	local -i pending=0
	for arg; do
		case $arg in
		-h|--help ) >&2 print -l $usage; return 0 ;;
		--on|--off )
			(( pending )) && { print_fn -e "Option $flag needs at least one name"; return 1 }
			flag=$arg; state=${${arg:#--on}:+no}; state=${state:-yes}; pending=1
		;;
		-* ) print_fn -e "Unknown option: $arg"; >&2 print -l $usage; return 1 ;;
		* )
			[[ -z "$flag" ]] && { print_fn -e "'$arg' must follow --on or --off"; return 1 }
			# Silent elsewhere: settings.zsh runs in every shell, and an
			# extension removed upstream would make cron and scp print this
			[[ ! -o interactive || "$arg" == '*' ]] || (( ${known[(Ie)$arg]} )) || print_fn -w "No such ${kind}: $arg"
			zstyle "${ctx}:${arg}" enabled $state
			pending=0
		;;
		esac
	done
	(( pending )) && { print_fn -e "Option $flag needs at least one name"; return 1 }
	return 0
}

# Enables or disables extensions (directories under $ZDOTDIR/extensions).
# See _ztoggle for the arguments; e.g. `zext --off docker vscode --on pass`.
function zext {
	local -a known=("$ZDOTDIR"/extensions/*(N/:t))
	_ztoggle ':zprofile:extensions' extension known "$@"
}

# Enables or disables vendored repos (ohmyzsh, powerlevel10k,
# zsh-syntax-highlighting), still called submodules here for compatibility.
# See _ztoggle and _zsubmodule_enabled.
function zsubmod {
	local -a known reply
	local name vpath url branch
	_zvendor_entries && for name vpath url branch in $reply; do known+=($name); done
	_ztoggle ':zprofile:submodules' submodule known "$@"
}

# Finds a copy of the submodule NAME installed by the system's package manager
# and sets REPLY to its entry file (fails when there's none, or NAME has no
# known locations). Sets REPLY instead of printing so callers don't fork.
function _zsubmodule_system_path {
	local -a candidates=()
	case $1 in
	zsh-syntax-highlighting )
		candidates=(
			/usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh  # Arch
			/usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh  # Debian, Ubuntu, Fedora
			/usr/local/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh  # Homebrew (Intel), BSD
			/opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh  # Homebrew (Apple Silicon)
		)
		[[ -n "$PREFIX" ]] && candidates+=("$PREFIX"/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh)  # Termux
	;;
	powerlevel10k )
		candidates=(
			/usr/share/zsh-theme-powerlevel10k/powerlevel10k.zsh-theme  # Arch (zsh-theme-powerlevel10k)
			/usr/local/share/powerlevel10k/powerlevel10k.zsh-theme  # Homebrew (Intel)
			/opt/homebrew/share/powerlevel10k/powerlevel10k.zsh-theme  # Homebrew (Apple Silicon)
			/run/current-system/sw/share/zsh-powerlevel10k/powerlevel10k.zsh-theme  # NixOS
		)
	;;
	esac
	local -a found=(${^candidates}(N.))
	(( ${#found} )) || return 1
	REPLY="${found[1]}"
}
