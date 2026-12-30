(( ${+commands[svn]} )) || return

### Personal configuration

alias svn="svn --config-dir ${XDG_CONFIG_HOME}/subversion"
export SVN_STASH="$XDG_CONFIG_HOME/subversion/stash"
[[ -d "$SVN_STASH" ]] || mkdir -p "$SVN_STASH"

function svn_root {
	svn info --show-item wc-root "$@"
}

function svn_path {
	svn info --show-item relative-url "$@" | sed 's/^\^//'
}

# Sets REPLY to the folder with the stashes of the current working copy's repository
function _svn_stash_dir {
	local root
	root="$(svn info --show-item repos-root-url)" && [[ -n "$root" ]] || return 1
	REPLY="$SVN_STASH/${root:t}"
}

function svn_ls_stash {
	local -i all=0 pretty=0
	while (( $# )); do
		case $1 in
		-a | --all ) all=1 ;;
		-p | --pretty-print ) pretty=1 ;;
		* ) print_fn -w "Invalid argument: '%s'" "$1" ;;
		esac
		shift
	done

	local dir REPLY
	local -a stashes
	if (( all )); then
		for dir in "$SVN_STASH"/*(N/); do
			stashes=("$dir"/*.patch(N.oc:t))
			print -r -- "${dir:t}:"
			(( ${#stashes} )) && print -rl -- "L--- "${^stashes}
		done
		return 0
	fi

	# Assume current work directory
	_svn_stash_dir || return 1
	dir=$REPLY
	stashes=("$dir"/*.patch(N.oc:t))
	if (( ! ${#stashes} )); then
		echo "No stashes found for ${dir:t}"
		return 0
	fi
	print -r -- "${dir:t}:"
	(( pretty )) && print -rl -- "L--- "${^stashes} || print -r -- "$stashes"
}

function svn_stash {
	local REPLY
	_svn_stash_dir || return 1
	local -r stash_dir=$REPLY

	# Check if there are changes to be done
	local changes
	changes="$(LC_ALL=C svn diff)" || return 1
	if [[ -z "$changes" ]]; then
		echo "There are no changes to be stashed"
		return 0
	elif [[ "$changes" == *$'\nCannot display: file marked as a binary type.'* ]]; then
		print_fn -e "There are changes to binary files, which a patch can't hold; reverting would lose them. Nothing was stashed"
		return 1
	fi

	mkdir -p "$stash_dir" || return 1

	# Pick the patch's name
	local stash_patch
	while [[ -z "$stash_patch" ]]; do
		ask "Name for stash?" -d "stash-$(date +%y%m%d-%H%M%S)" || return 1
		REPLY=${REPLY%.patch}
		if [[ -z "$REPLY" || "$REPLY" == */* ]]; then
			echo "Not a valid name: '$REPLY'"
		elif [[ -e "$stash_dir/$REPLY.patch" ]]; then
			echo "$REPLY already exists. Pick another name."
		else
			stash_patch="$stash_dir/$REPLY.patch"
		fi
	done

	# Stash changes, then revert changes
	if ! svn diff > "$stash_patch" || [[ ! -s "$stash_patch" ]]; then
		rm -f "$stash_patch"
		print_fn -e "Couldn't save the changes; nothing was reverted"
		return 1
	fi
	svn revert -R . && echo "Changes were stashed to $stash_patch"
}

function svn_unstash {
	local REPLY
	_svn_stash_dir || return 1
	local -r stash_dir=$REPLY

	# Args parsing
	local -i keep=0 retval=0
	local name
	local -a to_unstash
	while (( $# )); do
		case $1 in
		-k | --keep ) keep=1 ;;
		* )
			# Check if value is a patch file stashed
			name=${${1:t}%.patch}
			if [[ ! -f "$stash_dir/$name.patch" ]]; then
				print_fn -e "No such stash: '%s'" "$1"
				return 1
			fi
			to_unstash+=("$name")
		;;
		esac
		shift
	done

	if (( ! ${#to_unstash} )); then
		# Fetch list of stashes, sorted by creation/modification date
		local -a stashes=("$stash_dir"/*.patch(N.oc:t:r))
		local -i idx=1
		if (( ! ${#stashes} )); then
			echo "No stashes found for ${stash_dir:t}"
			return 1
		elif (( 1 < ${#stashes} )); then
			# Let user pick which stash to apply
			echo "Which one would you like to apply?"
			for (( idx=1; idx <= ${#stashes}; idx++ )); do
				print -r -- "$idx. ${stashes[idx]}"
			done
			ask -k || return 1
			if [[ "$REPLY" != <-> ]] || (( REPLY < 1 || REPLY > ${#stashes} )); then
				echo "Invalid value. Try again"
				return 1
			fi
			idx=$REPLY
		fi
		to_unstash=("${stashes[idx]}")
	fi

	local stash_patch output
	for name in "${to_unstash[@]}"; do
		stash_patch="$stash_dir/$name.patch"
		echo "Applying stash \"$name\"..."
		if ! output="$(LC_ALL=C svn patch "$stash_patch")"; then
			print -r -- "$output"
			retval=1
			continue
		fi
		print -r -- "$output"
		# svn succeeds even when parts of the patch were rejected
		if [[ "$output" == *"Summary of conflicts:"* ]]; then
			print_fn -w "Parts of the stash didn't apply; patch file kept: %s" "$stash_patch"
			retval=1
		elif (( keep )); then
			echo "Stash successful; patch file kept."
		else
			rm -f "$stash_patch"
			echo "Stash successful; patch file deleted."
		fi
	done
	return $retval
}

# function svn_revert {
# 	svn merge -c -$1 .
# }

function svn_ignore_unversioned {
	local FILE_ignore="ignoring.txt"
	# The path starts at the 9th column
	svn status | grep '^?' | cut -c9- >| $FILE_ignore
	echo "File '$FILE_ignore' created. After making your changes, apply the ignore with the following command:"
	echo "svn propset svn:ignore -F ignoring.txt ."
}

function svn_changes {
	local retval=0 args=()
	local BOOL_diff=false
	local BOOL_multi=false
	local svn_dir svn_list=()
	local -r modified='^[[:space:]]*M'
	local gexp=$modified

	local opt OPTARG OPTIND=1
	while getopts ":admE:" opt; do
		case "$opt" in
		a) args+=("--all") ;;
		d) args+=("--diff") ;;
		m) args+=("--multi") ;;
		E) args+=("--regex" "$OPTARG") ;;
		\?) echo "Unknown option: '$OPTARG'"
		esac
	done
	set -- "${args[@]}"

	while (( $# )); do
		case $1 in
		--all ) gexp="" ;;
		--diff ) BOOL_diff=true ;;
		--multi ) BOOL_multi=true ;;
		--regex )
			gexp="$2"
			shift
		;;
		esac
		shift
	done

	# If multiproject option was given, search current directory for svn repos instead of treating current directoy as a repo
	if [[ $BOOL_multi == false ]]; then
		svn_list=(.)
	else
		svn_list=(*(ND/))
	fi

	echo >| changed.txt

	for svn_dir in "${svn_list[@]}"; do
		# Check if the given directory is an svn working copy
		# svn status "$svn_dir" --depth=empty 2>/dev/null || continue
		[[ ! -d "$svn_dir/.svn" ]] && continue
		# TODO: filter directories
		echo "Checking changes for $svn_dir"
		svn status "$svn_dir" --ignore-externals | grep -E -- "$gexp"
		svn status "$svn_dir" --ignore-externals | grep -E "$modified" | cut -c9- >> changed.txt
	done

	if [[ $BOOL_diff == true ]]; then
		echo >| changed.patch
		while IFS= read -r line; do
			[[ -f "$line" ]] && svn diff "$line" >> changed.patch
		done < changed.txt
	fi

	return $retval
}
