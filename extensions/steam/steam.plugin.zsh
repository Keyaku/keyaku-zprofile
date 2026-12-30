(( $UID >= 1000 )) || return
# Any kind of Steam will do: a `steam` command, the Flatpak, or just its data
# (an AppImage doesn't always come with a command)
(( ${+commands[steam]} || ${+commands[com.valvesoftware.Steam]} )) || \
	[[ -n "$STEAM_LIBRARY" || -d "${XDG_DATA_HOME:-$HOME/.local/share}/Steam" ]] || return

# ============================================================================
# Internals of steam-app. They fill arrays declared by their caller:
#   roots   Steam installations, as KIND HOME DIR triplets
#   libs    library folders, as paths valid outside any sandbox
#   boxes   library folder -> home directory its Steam runs with
#   absent  library folders Steam knows of that aren't there (unmounted drive)
#   apps    one tab-separated record per app, fields in _STEAM_FIELDS order
# ============================================================================

typeset -ga _STEAM_FIELDS=(appid name type state size updated played buildid dir library)

# Fills `roots` with every Steam installation found, or only $STEAM_LIBRARY when set
function _steam_find_roots {
	local -r data=${XDG_DATA_HOME:-$HOME/.local/share} state=${XDG_STATE_HOME:-$HOME/.local/state}
	local kind box dir
	local -A seen
	roots=()

	if [[ -n "$STEAM_LIBRARY" ]]; then
		dir=${${STEAM_LIBRARY%/}%/steamapps}
		[[ -d "$dir/steamapps" ]] || return 1
		box=${${dir%/.local/share/Steam}%/data/Steam}
		[[ "$box" == "$dir" || "$dir" == "$data/Steam" ]] && box=$HOME
		roots=('$STEAM_LIBRARY' "$box" "${dir:A}")
		return 0
	fi

	# Homes Steam may run with: the real one, steam-xdg-wrap.zsh's private one,
	# and those of the Flatpak, the Snap and AppImages (portable `.home` folders
	# and AM/AppMan sandboxes)
	local -a homes=(
		regular  "$HOME"
		wrapper  "$state/steam"
		Flatpak  "$HOME/.var/app/com.valvesoftware.Steam"
		Snap     "$HOME/snap/steam/common"
	)
	for box in ${commands[steam]:+${commands[steam]:A}.home}(N/) \
		$HOME/{Applications,.local/bin}/*.home(N/) \
		${SANDBOXDIR:-$HOME/.local/am-sandboxes}/*(N/)
	do
		homes+=(AppImage "$box")
	done

	for kind box in "${homes[@]}"; do
		for dir in ${${(M)kind:#regular}:+"$data/Steam"} "$box"/{.local/share/Steam,data/Steam,.steam/root,.steam/steam}; do
			[[ -d "$dir/steamapps" ]] || continue
			dir=${dir:A}
			(( ${+seen[$dir]} )) && continue
			seen[$dir]=1
			roots+=("$kind" "$box" "$dir")
		done
	done
	(( ${#roots} ))
}

# Sets REPLY to where PATH, as seen by a Steam whose home is BOX, really is. Sandboxes
# mount BOX over $HOME, so the same path may mean another folder outside. MARKER is
# something PATH must contain, to tell it from an empty mountpoint.
function _steam_real_path {
	local -r target=$1 box=$2 marker=$3
	REPLY=$target
	[[ "$box" != "$HOME" && "$target" == $HOME/* && -e "$box/${target#$HOME/}/$marker" ]] && \
		REPLY="$box/${target#$HOME/}"
	[[ -e "$REPLY/$marker" ]]
}

# Fills `libs`, `boxes` and `absent` from the installations in `roots`
function _steam_find_libs {
	local kind box root file line REPLY
	local -a match mbegin mend
	libs=() boxes=() absent=()
	for kind box root in "${roots[@]}"; do
		libs+=("$root")
		boxes[$root]=$box
		for file in "$root"/{steamapps,config}/libraryfolders.vdf; do
			[[ -r "$file" ]] && break
		done
		[[ -r "$file" ]] || continue
		for line in "${(@f)$(<"$file")}"; do
			# "path" "/dir", or "1" "/dir" in files from before 2021
			[[ "$line" =~ '^[[:space:]]*"(path|[0-9]+)"[[:space:]]+"(/.*)"' ]] || continue
			if _steam_real_path "${match[2]//\\\\/\\}" "$box" steamapps; then
				REPLY=${REPLY:A}
				(( ${+boxes[$REPLY]} )) && continue
				libs+=("$REPLY")
				boxes[$REPLY]=$box
			else
				absent+=("$REPLY")
			fi
		done
	done
	absent=(${(u)absent})
}

# Fills `apps` from the manifests in `libs`
function _steam_find_apps {
	local lib line dir
	local -a manifests f
	apps=()
	for lib in $libs; do
		manifests+=("$lib"/steamapps/appmanifest_<->.acf(N.))
	done
	(( ${#manifests} )) || return 0

	for line in "${(@f)$(awk '
		# Digits only: these end up in zsh arithmetic, which runs $(...) in a value
		function num(key) { gsub(/[^0-9]/, "", v[key]); return v[key] }
		function flush() {
			if (num("appid") != "")
				print v["appid"] "\t" v["name"] "\t" num("StateFlags") "\t" num("SizeOnDisk") "\t" \
					num("LastUpdated") "\t" num("LastPlayed") "\t" v["buildid"] "\t" v["installdir"] "\t" lib
			split("", v)
			depth = 0
		}
		FNR == 1 { flush(); lib = FILENAME; sub(/\/steamapps\/[^\/]*$/, "", lib) }
		{ sub(/\r$/, ""); gsub(/^[ \t]+|[ \t]+$/, "") }
		$0 == "{" { depth++; next }
		$0 == "}" { depth--; next }
		depth == 1 && /^"[^"]*"[ \t]+".*"$/ {
			key = $0; sub(/^"/, "", key); sub(/".*/, "", key)
			val = $0; sub(/^"[^"]*"[ \t]+"/, "", val); sub(/"$/, "", val)
			gsub(/\t/, " ", val); gsub(/\\"/, "\"", val)
			v[key] = val
		}
		END { flush() }
	' $manifests)}"; do
		f=("${(@ps:\t:)line}")
		(( ${#f} == 9 )) || continue
		dir="$f[9]/steamapps/common/$f[8]"

		# Proton and the Linux runtimes carry a tool manifest; 228980 is the
		# "Steamworks Common Redistributables"
		local type=game state=partial
		[[ "$f[1]" == 228980 || -e "$dir/toolmanifest.vdf" ]] && type=tool
		# StateFlags is a bit field: 4 = fully installed, 2 = update required
		(( ${f[3]:-0} & 4 )) && state=installed
		(( (${f[3]:-0} & 6) == 6 )) && state=outdated

		apps+=("${(pj:\t:)${(@)f[1,2]}}"$'\t'"$type"$'\t'"$state"$'\t'"${f[4]:-0}"$'\t'"${f[5]:-0}"$'\t'"${f[6]:-0}"$'\t'"$f[7]"$'\t'"$dir"$'\t'"$f[9]")
	done
	# Sort by name
	apps=("${(@f)$(print -rl -- "${apps[@]}" | sort -f -t $'\t' -k2,2)}")
	apps=(${apps:#})
}

# Sets REPLY to NAME reduced to lowercase letters and digits, so that neither case,
# punctuation nor symbols like ™ matter when matching
function _steam_normalize {
	REPLY=${(L)1//[^[:alnum:]]/}
}

# Sets `app` to the record of APP, an app ID or a name: a whole name wins over a part
# of one, which must match a single app. IDs of apps without a manifest (non-Steam
# games, uninstalled ones) give a record holding just the ID, if they have a prefix.
function _steam_resolve {
	local query rec REPLY
	local -a f exact partial
	_steam_normalize "$1"; query=$REPLY
	if [[ -z "$query" ]]; then
		print_fn -en "Not an app ID or name: '%s'" "$1"
		return 1
	fi

	for rec in "${apps[@]}"; do
		f=("${(@ps:\t:)rec}")
		if [[ "$1" == "$f[1]" ]]; then
			app=("${f[@]}")
			return 0
		fi
		_steam_normalize "$f[2]"
		if [[ "$REPLY" == "$query" ]]; then
			exact+=("$rec")
		elif [[ "$1" != <-> && "$REPLY" == *$query* ]]; then
			partial+=("$rec")
		fi
	done
	(( ${#exact} )) && partial=("${exact[1]}")

	case ${#partial} in
	1 )
		app=("${(@ps:\t:)partial[1]}")
		return 0 ;;
	0 )
		if [[ "$1" == <-> ]] && _steam_prefix "$1"; then
			app=("$1" '' '' '' '' '' '' '' '' '')
			return 0
		fi
		print_fn -en "No installed app matches '%s'" "$1"
		(( ${#absent} )) && print_fn -wn "Library not available (unmounted?): %s" "${(j:, :)absent}" ;;
	* )
		print_fn -en "'%s' matches several apps, use an ID or more of the name:" "$1"
		for rec in "${partial[@]}"; do
			f=("${(@ps:\t:)rec}")
			>&2 print -r -- "  $f[1]  $f[2]"
		done ;;
	esac
	return 1
}

# Sets REPLY to the compatdata folder of ID, looking in LIBRARY before the others
function _steam_prefix {
	local lib
	for lib in ${2:+"$2"} $libs; do
		REPLY="$lib/steamapps/compatdata/$1"
		[[ -d "$REPLY" ]] && return 0
	done
	REPLY=''
	return 1
}

# Sets REPLY to the Proton folder that compatdata folder PREFIX was last run with.
# Fails when that's unknown (REPLY empty) or it was since removed (REPLY set).
function _steam_proton {
	local -r prefix=$1
	local -a info
	REPLY=''
	[[ -r "$prefix/config_info" ]] || return 1
	# The second line is <Proton folder>/files/share/fonts/ (dist in older ones)
	info=("${(@f)$(<"$prefix/config_info")}")
	[[ "$info[2]" == */(files|dist)/* ]] || return 1
	_steam_real_path "${info[2]%/(files|dist)/*}" "${boxes[${prefix:h:h:h}]}" proton
}

# Prints records from stdin (fields + prefix + proton) as a JSON array
function _steam_json {
	jq -Rn --args '
		[inputs | split("\t") | [$ARGS.positional, .] | transpose | map({key: .[0], value: .[1]}) | from_entries
		| map_values(if . == "" then null else . end)
		| (.appid, .size, .updated, .played) |= (if . == null then null else tonumber end)
		| if .played == 0 then .played = null else . end]
	' -- $_STEAM_FIELDS prefix proton
}

# Sets REPLY to a readable size / date
function _steam_size {
	if (( $1 >= 1e9 )); then printf -v REPLY '%.1f GB' $(( $1 / 1e9 ))
	else printf -v REPLY '%.0f MB' $(( $1 / 1e6 )); fi
}
function _steam_date {
	REPLY=never
	(( $1 )) && strftime -s REPLY '%Y-%m-%d' $1
}

# ============================================================================

# Lists installed Steam apps and prints what's known about them
function steam-app {
	emulate -L zsh
	zmodload zsh/datetime

	local -r usage=(
		"Usage: steam-app COMMAND [OPTION...] [APP...]"
		"Commands:"
		"\tlist [WORD...]  : List installed games, optionally only those with every WORD in their name"
		"\tsearch WORD...  : Same as list, but needs a WORD"
		"\tinfo APP...     : Print everything known about each app"
		"\tid APP...       : Print its app ID"
		"\tpath APP...     : Print its install folder"
		"\tlibrary APP...  : Print the library folder it's installed in"
		"\tdata APP...     : Print its Proton data folder (compatdata; the Wine prefix is pfx/ in it)"
		"\tproton APP...   : Print the folder of the Proton it last ran with"
		"Options:"
		"\t[-h|--help]     : Print this help message, and the Steam installations found"
		"\t[-a|--all]      : (list, search) Include Proton, runtimes and unfinished installs"
		"\t[-j|--json]     : (list, search, info) Print JSON"
		"APP is an app ID, or a name or part of one."
		"Upper or lower case, punctuation and symbols never matter in names."
		"data and proton also take the ID of a non-Steam or uninstalled game that still has its data."
		"Examples:"
		"\tsteam-app list"
		"\tsteam-app search final fantasy"
		"\tsteam-app info 'system shock'"
		"\tcd \"\$(steam-app data 482400)/pfx/drive_c\""
	)

	local f_help f_all f_json
	zparseopts -D -E -F -K -- \
		{h,-help}=f_help \
		{a,-all}=f_all \
		{j,-json}=f_json \
		|| return 1
	[[ "$1" == (-|--) ]] && shift

	local REPLY kind box dir
	local -a roots libs absent apps app
	local -A boxes
	_steam_find_roots

	if [[ -n "$f_help" ]] || (( ! $# )); then
		>&2 print -l $usage
		if (( ${#roots} )); then
			>&2 print "Steam found in:"
			for kind box dir in "${roots[@]}"; do
				[[ $kind == regular && "${aliases[steam]}" == *steam-xdg-wrap* ]] && kind+=", launched through steam-xdg-wrap.zsh"
				>&2 print -r -- "  $dir ($kind)"
			done
		else
			>&2 print "No Steam installation found."
		fi
		[[ -n "$f_help" ]]; return
	fi

	local cmd=$1; shift
	case $cmd in
	list ) ;;
	search | info | id | path | library | data | proton )
		if (( ! $# )); then
			print_fn -en "Missing app ID or name. Usage: steam-app %s APP..." "$cmd"
			return 1
		fi
		[[ $cmd == search ]] && cmd=list ;;
	* )
		print_fn -en "Unknown command '%s'. See steam-app --help" "$cmd"
		return 1 ;;
	esac
	if [[ -n "$f_all" && $cmd != list ]]; then
		print_fn -en "Only list and search take --all"
		return 1
	fi
	if [[ -n "$f_json" ]]; then
		if [[ $cmd != (list|info) ]]; then
			print_fn -en "Only list, search and info take --json"
			return 1
		elif (( ! ${+commands[jq]} )); then
			print_fn -en "jq is needed for --json"
			return 1
		fi
	fi

	if (( ! ${#roots} )); then
		if [[ -n "$STEAM_LIBRARY" ]]; then
			print_fn -en "STEAM_LIBRARY is not a Steam folder (no steamapps in it): %s" "$STEAM_LIBRARY"
		else
			print_fn -en "No Steam installation found (regular, Flatpak, Snap or AppImage). Set STEAM_LIBRARY to its folder, the one containing steamapps."
		fi
		return 1
	fi
	_steam_find_libs
	_steam_find_apps

	# Pick the apps to work on
	local arg rec
	local -a picked
	local -i retval=0
	if [[ $cmd == list ]]; then
		local -a names
		for arg; do
			_steam_normalize "$arg"
			if [[ -z "$REPLY" ]]; then
				print_fn -en "Not a name to look for: '%s'" "$arg"
				return 1
			fi
			names+=("$REPLY")
		done
		for rec in "${apps[@]}"; do
			app=("${(@ps:\t:)rec}")
			[[ -z "$f_all" && ( "$app[3]" == tool || "$app[4]" == partial ) ]] && continue
			_steam_normalize "$app[2]"
			# Every word has to be in the name
			for arg in $names; do
				[[ "$REPLY" == *$arg* ]] || continue 2
			done
			picked+=("$rec")
		done
		(( ${#absent} )) && print_fn -wn "Library not available (unmounted?): %s" "${(j:, :)absent}"
		if (( ! ${#picked} )); then
			[[ -n "$f_json" ]] && print '[]'
			local hint=''
			[[ -z "$f_all" ]] && hint=" (--all also looks at Proton, runtimes and unfinished installs)"
			print_fn -en "No installed games%s%s" "${names:+ matching that name}" "$hint"
			return 1
		fi
	else
		for arg; do
			if _steam_resolve "$arg"; then
				picked+=("${(pj:\t:)app}")
			else
				retval=1
			fi
		done
		(( ${#picked} )) || return 1
	fi

	# Print them
	local prefix proton label
	local -a rows
	for rec in "${picked[@]}"; do
		app=("${(@ps:\t:)rec}")
		label=${app[2]:-$app[1]}

		if [[ $cmd == list && -z "$f_json" ]]; then
			_steam_size $app[5]; rows+=("$app[1]"$'\t'"$REPLY")
			_steam_date $app[7]; rows[-1]+=$'\t'"$REPLY"$'\t'"$app[2]"
			continue
		fi

		if [[ $cmd == (id|path|library) ]]; then
			case $cmd in
			id )      REPLY=$app[1] ;;
			path )    REPLY=$app[9] ;;
			library ) REPLY=$app[10] ;;
			esac
			if [[ -z "$REPLY" ]]; then
				print_fn -en "%s is not installed, or is a non-Steam game" "$label"
				retval=1
			elif [[ $cmd != id && ! -d "$REPLY" ]]; then
				print_fn -en "Folder of %s is missing: %s" "$label" "$REPLY"
				retval=1
			else
				print -r -- "$REPLY"
			fi
			continue
		fi

		_steam_prefix "$app[1]" "$app[10]"
		prefix=$REPLY proton=''
		if [[ $cmd == (data|proton) && -z "$prefix" ]]; then
			print_fn -en "%s has no Proton data: it's a native game or hasn't run yet" "$label"
			retval=1
			continue
		elif [[ $cmd == data ]]; then
			print -r -- "$prefix"
			continue
		fi

		local -i found=0
		[[ -n "$prefix" ]] && _steam_proton "$prefix" && found=1
		[[ -n "$prefix" ]] && proton=$REPLY
		if [[ $cmd == proton ]]; then
			if (( found )); then
				print -r -- "$proton"
			else
				if [[ -n "$proton" ]]; then
					print_fn -en "%s last ran with a Proton that's gone: %s" "$label" "$proton"
				else
					print_fn -en "Couldn't tell which Proton %s runs with" "$label"
				fi
				retval=1
			fi
		elif [[ -n "$f_json" ]]; then
			rows+=("$rec"$'\t'"$prefix"$'\t'"$proton")
		else
			(( ${#rows} )) && rows+=('')
			rows+=("${app[2]:-(not installed, or a non-Steam game)}" "  App ID:      $app[1]")
			if [[ -n "$app[2]" ]]; then
				rows+=("  Type:        $app[3]" "  State:       $app[4]")
				_steam_size $app[5]; rows+=("  Size:        $REPLY")
				_steam_date $app[6]; rows+=("  Updated:     $REPLY")
				_steam_date $app[7]; rows+=("  Last played: $REPLY")
				rows+=("  Build:       $app[8]" "  Path:        $app[9]" "  Library:     $app[10]")
			fi
			[[ -n "$prefix" ]] && rows+=("  Data:        $prefix")
			[[ -n "$proton" ]] && rows+=("  Proton:      $proton${${(M)found:#0}:+ (gone)}")
		fi
	done

	(( ${#rows} )) || return $retval
	if [[ -n "$f_json" ]]; then
		print -rl -- "${rows[@]}" | _steam_json || return 1
	elif [[ $cmd == list ]]; then
		(( ${+functions[print_tsv_table]} )) || source "$ZDOTDIR/lib/script/table.zsh"
		print -rl -- $'APPID\tSIZE\tPLAYED\tNAME' "${rows[@]}" | print_tsv_table
	else
		print -rl -- "${rows[@]}"
	fi
	return $retval
}

# The separate functions steam-app replaced
alias steam-app-id='steam-app id'
alias steam-app-library='steam-app library'
alias steam-app-data='steam-app data'
alias steam-app-proton='steam-app proton'

### Launching
if (( ${+commands[steam]} )); then
	# Same wrapped command as the desktop entry (setup_steam_xdg bakes it there), so a
	# launch from the shell also stays out of the real $HOME
	() {
		local -r entry="${XDG_DATA_HOME:-$HOME/.local/share}/applications/steam.desktop"
		[[ -r "$entry" ]] || return
		local -a execs=(${(M)${(f)"$(<"$entry")"}:#Exec=*steam-xdg-wrap* %U})
		(( ${#execs} )) && alias steam="${${execs[1]#Exec=}% %U}"
	}
elif (( ${+commands[com.valvesoftware.Steam]} )); then
	alias steam='com.valvesoftware.Steam'
fi
