# Root's copy of this environment.
# Sourced by conf/first_init.zsh; not meant to run on its own.

# What root's ZDOTDIR gets from this repo. Copies owned by root, never links: the
# updater changes this repo and vendor/ every day, and whoever can write here would
# otherwise run code as root in every root shell.
typeset -ra ROOT_DIRS=(lib extensions zstages vendor conf completions)
typeset -ra ROOT_FILES=(.zshenv .zprofile .zshrc .zlogin .zlogout)
# .zwc files stay out, since zsh prefers a newer one to its source and nobody can
# review it; the rest is state and private data that root has no use for.
typeset -ra ROOT_EXCLUDES=('*.zwc' '.git' '.zcompdump*' '/conf/.first_init' '/conf/home/borg/backup_lists' '/conf/home/borg/security' '/conf/home/borg/keys')
# Marks a ZDOTDIR made by setup_root: the commit it was copied from, and the repo
readonly ROOT_MARKER=.synced-from

function root_zdotdir { print -r -- ~root/.local/config/zsh }

# Runs rsync as root from this repo to DST with the OPTIONs given, removing what's
# no longer in the repo from the directories it copies (and nothing else)
function root_rsync {
	local -r dst=$1
	local dir
	local -a sources=()
	shift
	for dir in ${ROOT_DIRS} ${ROOT_FILES}; do
		[[ -e "$ZDOTDIR/$dir" ]] && sources+=("$ZDOTDIR/./$dir")
	done
	sudo -n true 2>/dev/null || sudo -v || return 1
	sudo rsync -rlpR --checksum --delete --safe-links --chmod=D755,Fu=rwX,Fgo=rX --exclude=${^ROOT_EXCLUDES} "$@" ${sources} "$dst/"
}

# Sets reply to the files that differ between this repo and root's copy TARGET
function root_changes {
	reply=(${${(f)"$(root_rsync "$1" -n --out-format=%n 2>/dev/null)"}:#*/})
}

# True when TARGET was made by setup_root: a copy, or the links of older versions
function root_is_ours {
	sudo test -e "$1/$ROOT_MARKER" || [[ "$(sudo readlink "$1/lib")" == "$ZDOTDIR/lib" ]]
}

function plan_setup_root {
	(( ${+commands[sudo]} )) || { PLAN_SKIP="sudo isn't installed"; return }
	plan_needs_rsync || return 0
	local -r target=$(root_zdotdir)
	local -r head=$(git -C "$ZDOTDIR" rev-parse HEAD 2>/dev/null)
	PLAN_DEFAULT=n
	if ! can_sudo; then
		# Root's directory can't be read, so go by what was recorded
		[[ -n "$head" ]] && \grep -qsxF -- "$target"$'\t'"$head" "$INSTALLED_RECORD" && return 0
		PLAN=("Copy this environment into $target, owned by root, after showing you what changes")
		return 0
	fi
	if ! sudo -n test -e "$target"; then
		PLAN=("Copy this environment into $target, owned by root")
	elif ! root_is_ours "$target"; then
		PLAN=(
			"Keep the existing $target as a backup next to it"
			"Copy this environment into $target, owned by root"
		)
	elif sudo -n test -L "$target/lib"; then
		PLAN=("Replace the links in $target, through which root runs whatever is in this repo, with copies owned by root")
	else
		local -a reply
		root_changes "$target"
		(( ${#reply} )) && PLAN=("Update ${#reply} files in $target, after showing you what changes")
	fi
	return 0
}

# Copies this environment into root's own ZDOTDIR (its custom/, user/ and .p10k.zsh
# stay as they are). It's copied aside first, so that what you review is exactly what
# gets installed, whatever happens to this repo meanwhile. Run again to update it.
function setup_root {
	local -r target=$(root_zdotdir)
	local -r staging="$target.new"
	local -i first=0 links=0
	local dir
	# Before copying: if the repo moves on meanwhile, the mark must be the older commit
	local -r head=$(git -C "$ZDOTDIR" rev-parse HEAD 2>/dev/null)

	sudo rm -rf "$staging" || return 1
	{
		sudo mkdir -p "$staging" && root_rsync "$staging" && sudo chown -R 0:0 "$staging" || return 1

		if ! sudo test -e "$target"; then
			first=1
		elif ! root_is_ours "$target"; then
			first=1
			print_fn -i "The existing $target will be kept as a backup next to it"
		elif sudo test -L "$target/lib"; then
			links=1
			print_fn -i "$target has links into this repo; they'll become copies"
		else
			# As text and without control characters: neither a NUL byte ("Binary files
			# differ") nor a terminal escape may hide a line from the review
			local -r diff="$(for dir in ${ROOT_DIRS} ${ROOT_FILES}; do
				sudo diff -a --no-dereference -ruN -x '*.zwc' "$target/$dir" "$staging/$dir"
			done | LC_ALL=C sed 's/\xc2[\x80-\x9f]/?/g' | LC_ALL=C tr '\000-\010\013-\037\177' '?')"
			local -a reply
			root_changes "$target"
			if [[ -z "$diff" ]] && (( ! ${#reply} )); then
				root_mark "$target" "$head"
				print_fn -s "Root's zsh environment is already up to date"
				return 0
			fi
			if [[ -t 0 && -t 1 ]]; then
				print -r -- "$diff" | ${(z)${PAGER:-less}}
			fi
			print_fn -i "Files with changes: ${#reply}"
			[[ -n "$diff" ]] || print_fn -i "Only their permissions differ: ${reply}"
		fi
		ask -B -d n "Copy this zsh environment to root's $target?" || { print_fn -i "Root's zsh environment wasn't changed"; return 0 }

		if (( first )) && sudo test -e "$target"; then
			local backup="${target}.bak"
			sudo test -e "$backup" && backup+=".$(date +%Y%m%d%H%M%S)"
			sudo mv "$target" "$backup" || return 1
			print_fn -i "Backed up $target to $backup"
		fi

		# Root has its own custom dir and no .p10k.zsh by default. With the theme
		# there, dropping a .p10k.zsh into $target is enough to use powerlevel10k.
		sudo mkdir -p "$target/custom/themes" || return 1
		for dir in ${ROOT_DIRS} ${ROOT_FILES}; do
			sudo rm -rf "$target/$dir" || return 1
			sudo test -e "$staging/$dir" || continue
			sudo mv "$staging/$dir" "$target/$dir" || return 1
		done
		if sudo test -e "$target/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme"; then
			sudo ln -sfn "$target/vendor/themes/powerlevel10k/powerlevel10k.zsh-theme" \
				"$target/custom/themes/powerlevel10k.zsh-theme"
		fi
		root_mark "$target" "$head"
	} always {
		sudo rm -rf "$staging"
	}
	print_fn -s "Root's zsh environment is set up at $target"
}

# Notes in TARGET, and in the record plans can read without sudo, that it was copied from COMMIT
function root_mark {  # TARGET COMMIT
	print -rl -- "${2:-unknown}" "${ZDOTDIR:A}" | sudo tee "$1/$ROOT_MARKER" >/dev/null || return 1
	record_value "$1" "${2:-unknown}"
}
