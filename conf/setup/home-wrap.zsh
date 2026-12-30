# Tools that insist on dotdirs in $HOME.
# Sourced by conf/first_init.zsh; not meant to run on its own.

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
		dot=${tools[$tool]%% *} home=${tools[$tool]#* }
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
