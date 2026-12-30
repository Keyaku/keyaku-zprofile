# ============================================================================
# First-time initialization check
# ============================================================================
if (( $UID >= 1000 )) && [[ "${ZSH_ARGZERO:t}" != first_init.zsh ]] && {
	# It holds "COMPLETED/TOTAL" steps
	local first_init=""
	[[ -f "$ZDOTDIR/conf/.first_init" ]] && first_init="$(<"$ZDOTDIR/conf/.first_init")"
	[[ -z "$first_init" || "${first_init%%/*}" != "${first_init##*/}" ]]
}; then
	print -u2 "Warning: The zsh profile was not initialized. Run the following command to ensure everything works as expected:"
	printf "\t%s\n" "zsh "$ZDOTDIR"/conf/first_init.zsh"
fi

# ============================================================================
# Root's copy (conf/setup/root.zsh): tell when the repo it came from moved on
# ============================================================================
# Its marker holds the commit and the repo. Read without forking, and only ever
# compared: the repo belongs to another user.
if [[ -f "$ZDOTDIR/.synced-from" ]]; then
	() {
		local -r commit=$1 repo=$2
		local head
		[[ -n "$repo" && -f "$repo/.git/HEAD" ]] && head=$(<"$repo/.git/HEAD") || return 0
		if [[ "$head" == "ref: "* ]]; then
			local -r ref=${head#ref: }
			if [[ -f "$repo/.git/$ref" ]]; then
				head=$(<"$repo/.git/$ref")
			elif [[ -f "$repo/.git/packed-refs" ]]; then
				head=${${(M)${(f)"$(<"$repo/.git/packed-refs")"}:#* $ref}%% *}
			fi
			[[ "$head" != "ref: "* && -n "$head" ]] || return 0
		fi
		[[ "$head" == "$commit" ]] || \
			print_fn -w "%s" "This copy of the zsh environment is outdated. As the owner of $repo, review and update it with: zsh $repo/conf/first_init.zsh setup_root"
	} "${(@f)$(<"$ZDOTDIR/.synced-from")}"
else
# ============================================================================
# Fetch vendored repos that are enabled but not cloned yet
# ============================================================================
	# conf/vendor.tsv lists them (see _zvendor_entries); a missing one has no .git.
	local -a reply missing_vendor=()
	local vname vpath vurl vbranch
	if _zvendor_entries; then
		for vname vpath vurl vbranch in $reply; do
			_zsubmodule_enabled "$vname" && [[ ! -e "$ZPROFILE_REPO/$vpath/.git" ]] && missing_vendor+=($vpath)
		done
	fi
	unset vname vpath vurl vbranch
	if (( ${#missing_vendor} )); then
		if [[ "$ZPROFILE_REPO" == "${ZDOTDIR:A}" && -O "$ZDOTDIR" ]]; then
			_zupdate_missing $missing_vendor
		else
			# A ZDOTDIR that's another user's (kept by sudo) must not be cloned into
			print_fn -w "Vendored repos missing in $ZPROFILE_REPO (${missing_vendor}); run 'zupdate --submodules' there as its owner."
		fi
	fi
fi

# ============================================================================
# Setup plugins environment
# ============================================================================
# Declare necessary global variables to be used at each stage of zsh, so that
# they load plugins respectively.
# NOTE: This is NOT the place to store which plugins to load.

typeset -gaU plugins # loaded at .zshrc (by OMZ or otherwise)
