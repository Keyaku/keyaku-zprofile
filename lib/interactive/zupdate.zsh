# ============================================================================
# Updating this repo and the vendored ones: zupdate and the auto-updater
# ============================================================================
#
# Settings, all zstyles (see conf/user.example/settings.zsh):
#   ':zprofile:update:auto'   mode       background|foreground|prompt|reminder|disabled
#   ':zprofile:update:auto'   targets    all | any of: repo submodules <vendored repo>
#   ':zprofile:update:auto'   frequency  days between checks (0: every shell)
#   ':zprofile:update:auto'   output     silent|summary|full
#   ':zprofile:update:manual' output     same, for zupdate run by hand
#
# `output` is one scale, equal to zupdate's verbosity (0, 1, 2), and
# _zupdate_show is the only place that prints what an update did. No repo has
# an output setting of its own, so nothing can talk over a quieter level.
#
# What happened travels as records of five fields: STATUS NAME DIR OLD NEW.
#   updated    OLD and NEW are commits      available  same, not applied yet
#   cloned, current, ahead                  no further fields
#   warn, skip, fail, offline               OLD is the message
# _zupdate_sync appends them to the caller's `zu_records` array.

# State files: last_check, report, pending, lock and the git logs
typeset -g _ZUPDATE_DIR="$ZSH_CACHE_HOME/autoupdate"

# What git exports to hooks, editors and `rebase -x` commands. It outranks `git
# -C`, so a shell started by one of those would update that other repo, and
# write its files here. Everything that runs git drops these first.
typeset -ga _ZUPDATE_GIT_VARS=(
	GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
	GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX
)

# Sets REPLY to the output level (0 silent, 1 summary, 2 full) of context $1
function _zupdate_level {
	local output
	zstyle -s ":zprofile:update:$1" output output
	case $output in
	silent ) REPLY=0 ;;
	full )   REPLY=2 ;;
	* )      REPLY=1 ;;
	esac
}

# Keeps manual and automatic updates from running at once. Waits up to $1
# seconds and sets the caller's zu_lock_fd. The lock dies with its process, so
# it's never stale. Without zsystem's flock there's no locking.
function _zupdate_lock {
	[[ -d "$_ZUPDATE_DIR" ]] || mkdir -p "$_ZUPDATE_DIR" || return 1
	zmodload zsh/system 2>/dev/null && zsystem supports flock || return 0
	: >>| "$_ZUPDATE_DIR/lock"
	zsystem flock -t $1 -f zu_lock_fd "$_ZUPDATE_DIR/lock" 2>/dev/null
}

# Sets REPLY to the reason git gave in log file $1: its first fatal/error line,
# else its last one
function _zupdate_log_reason {
	local -a lines=() errors
	[[ -s "$1" ]] && lines=("${(@f)$(<$1)}")
	errors=(${(M)lines:#(fatal|error): *})
	REPLY=${${errors[1]:-${lines[-1]}}#(fatal|error): }
	: ${REPLY:=no answer}
}

# Runs a git command that uses the network, in the background: a failure is
# marked by the file LOG.failed instead of the exit code, which an interactive
# shell would announce as a finished job. With the caller's zu_timeout set, it's
# stopped after that many seconds, since git itself can wait minutes for a
# network that doesn't answer.
#   _zupdate_net LOG COMMAND...
function _zupdate_net {
	setopt local_options no_monitor no_notify
	local -r log=$1
	shift
	if (( ! ${zu_timeout:-0} )); then
		"$@" &>| "$log"
	elif (( ${+commands[timeout]} )); then
		timeout $zu_timeout "$@" &>| "$log"
	else
		# macOS has no timeout(1)
		"$@" &>| "$log" &
		local -r pid=$!
		( zmodload zsh/zselect && zselect -t $(( zu_timeout * 100 )); kill $pid ) &>/dev/null &
		local -r watchdog=$!
		wait $pid
		local -r st=$?
		kill $watchdog 2>/dev/null
		(( st == 0 ))
	fi && return 0
	[[ -s "$log" ]] || print "error: no answer from the network" >| "$log"
	: >| "$log.failed"
}

# Clones into PART and moves it to DIR once complete, so an interrupted clone
# never leaves a half-made DIR for shells to load or later runs to trip over.
#   _zupdate_clone LOG PART DIR GIT-CLONE-ARG...
function _zupdate_clone {
	local -r log=$1 part=$2 dir=$3
	shift 3
	_zupdate_net "$log" git clone -q "$@" "$part"
	# An earlier run that was interrupted may have finished its own meanwhile
	if [[ ! -e "$log.failed" && ! -e "$dir" ]]; then
		mv "$part" "$dir" 2>| "$log" && return 0
		: >| "$log.failed"
	fi
	rm -rf "${part:?}"
}

# Prints records. $1 is the context (auto|manual), $2 the level, then records.
# Level 0 only lets problems through.
function _zupdate_show {
	emulate -L zsh
	local $_ZUPDATE_GIT_VARS
	unset $_ZUPDATE_GIT_VARS
	local -r context=$1
	local -i level=$2 count
	shift 2
	local st name dir old new
	local -a available=()

	for st name dir old new in "$@"; do
		case $st in
		warn|skip )    print_fn -nw "%s" "${name}: ${old}" ;;
		fail|offline ) print_fn -ne "%s" "${name}: ${old}" ;;
		esac
		(( level )) || continue
		case $st in
		current )   print_fn -ns "%s" "${name}: up-to-date" ;;
		ahead )     print_fn -nw "%s" "${name}: there are unpushed changes" ;;
		cloned )    print_fn -ns "%s" "${name}: cloned" ;;
		available ) available+=($name) ;;
		updated )
			print_fn -ns "%s" "${name}: updated ${old:0:7} → ${new:0:7}"
			(( level > 1 )) || continue
			# Vendored clones are shallow: there's no history between the two
			# commits to list, only the difference
			[[ "$dir" == "$ZDOTDIR" ]] && >&2 git -C "$dir" --no-pager log --oneline --no-decorate "$old..$new"
			>&2 git -C "$dir" --no-pager diff --no-ext-diff --stat "$old" "$new"
		;;
		esac
	done
	(( ${#available} )) && print_fn -ni "%s" "Updates available for ${(j:, :)available}. Run 'zupdate' to install them."
	return 0
}

# Fetches this repo and/or the vendored ones, and installs what's new.
#   _zupdate_sync check|apply FETCH(0|1) TARGET...
# TARGET is all, repo, submodules or a vendored repo's name. `check` changes no
# files. Without FETCH it works from what an earlier run fetched.
#
# This repo only ever fast-forwards. Vendored repos are plain gitignored clones:
# missing ones are cloned, the others get a shallow fetch of their branch and a
# checkout of it tracking origin's (never a detached commit), unless tracked
# files have local changes. Checkouts left by the old git-submodule layout are
# turned into standalone clones in place. All repos are fetched in parallel.
function _zupdate_sync {
	emulate -L zsh
	setopt extendedglob no_monitor no_notify
	local $_ZUPDATE_GIT_VARS
	unset $_ZUPDATE_GIT_VARS
	local -r action=$1
	local -i do_fetch=$2
	shift 2
	local -a targets=("$@") reply
	local REPLY log

	# ---- Vendored repos: prepare, and start fetching in the background
	local name vpath url branch vdir gitdir track
	local -a branch_args part entries=() pids=() fetching=()
	if (( ${targets[(I)^repo]} )); then
		if _zvendor_entries; then
			entries=($reply)
		else
			zu_records+=(fail submodules "" "no vendored repo list at $ZPROFILE_REPO/conf/vendor.tsv" "")
		fi
	fi
	for name vpath url branch in $entries; do
		(( ${targets[(I)(all|submodules|${(b)name})]} )) || continue
		_zsubmodule_enabled "$name" || continue
		vdir="$ZDOTDIR/$vpath"
		log="$_ZUPDATE_DIR/$name.log"
		rm -f "$log.failed"

		# Old submodule checkout: .git is a file pointing into .git/modules/. One
		# pointing elsewhere (a worktree of the user's own clone) isn't ours.
		if [[ -f "$vdir/.git" && "$(<"$vdir/.git")" != *".git/modules/"* ]]; then
			zu_records+=(skip $name "$vdir" "is a worktree of another repo; not updating it" "")
			continue
		elif [[ "$action" == apply && -f "$vdir/.git" ]]; then
			gitdir=$(git -C "$vdir" rev-parse --absolute-git-dir 2>/dev/null)
			if [[ "$gitdir" == "${ZDOTDIR:A}/.git/modules/"* ]]; then
				# core.worktree is relative to the old gitdir and wrong once moved;
				# edit the file directly, since git would chdir into it first
				rm "$vdir/.git" && mv "$gitdir" "$vdir/.git" \
					&& git config -f "$vdir/.git/config" --unset core.worktree \
					&& zu_records+=(warn $name "$vdir" "turned from a git submodule into a plain clone" "")
			elif [[ -n "$gitdir" ]]; then
				zu_records+=(skip $name "$vdir" "is a submodule of another repo; not updating it" "")
				continue
			else
				zu_records+=(warn $name "$vdir" "had a dangling submodule gitdir; cloned again" "")
				rm -rf "${vdir:?}"
			fi
		fi

		if [[ ! -e "$vdir/.git" ]]; then
			[[ "$action" == apply ]] || continue
			# An empty placeholder dir is fine for git clone; anything else isn't
			[[ -d "$vdir" ]] && rmdir "$vdir" 2>/dev/null
			if [[ -e "$vdir" ]]; then
				zu_records+=(fail $name "$vdir" "$vpath exists but isn't a git clone; move it away to fetch it" "")
				continue
			fi
			branch_args=()
			[[ "$branch" != - ]] && branch_args=(-b "$branch")
			# Leftovers of runs that were killed; a recent one may still be in use
			part=("$vdir".part.<->(N/mh+1))
			(( ${#part} )) && rm -rf $part
			GIT_TERMINAL_PROMPT=0 _zupdate_clone "$log" "$vdir.part.$RANDOM" "$vdir" --depth 1 --single-branch $branch_args "$url" &
			pids+=($!)
			fetching+=(clone $name "$vdir" -)
			continue
		fi

		if [[ -n "$(git -C "$vdir" status --porcelain --untracked-files=no)" ]]; then
			zu_records+=(warn $name "$vdir" "has local changes; not updating it" "")
			continue
		fi
		# Stay on a local branch that tracks origin's: "-" means the remote's
		# default branch, known from origin/HEAD (asked from the remote once)
		track=$branch
		if [[ "$track" == - ]]; then
			track=$(git -C "$vdir" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
			if [[ -z "$track" ]]; then
				_zupdate_net "$log" git -C "$vdir" remote set-head origin -a
				rm -f "$log.failed"
				track=$(git -C "$vdir" symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null)
			fi
			track=${track#origin/}
		fi
		if [[ -z "$track" ]]; then
			zu_records+=(offline $name "$vdir" "can't tell which branch to track" "")
			continue
		fi
		if (( do_fetch )); then
			GIT_TERMINAL_PROMPT=0 _zupdate_net "$log" git -C "$vdir" fetch -q --depth 1 origin \
				"+refs/heads/${track}:refs/remotes/origin/${track}" &
			pids+=($!)
		else
			pids+=(0)
		fi
		fetching+=(fetch $name "$vdir" "$track")
	done

	# ---- This repo. By hand it's fetched in the foreground, since ssh may ask for
	# a passphrase; the auto-updater waits instead, which Ctrl-C can interrupt.
	if (( ${targets[(I)(all|repo)]} )); then
		local repo_name=$(git -C "$ZDOTDIR" config remote.origin.url)
		repo_name=${${repo_name:t}%.git}
		: ${repo_name:=zprofile}
		log="$_ZUPDATE_DIR/repo.log"
		rm -f "$log.failed"
		local -a refs
		if ! git -C "$ZDOTDIR" rev-parse -q --verify '@{u}' &>/dev/null; then
			zu_records+=(skip $repo_name "$ZDOTDIR" "the current branch tracks no remote branch; not updating it" "")
		elif (( do_fetch )) && {
			if (( ${zu_timeout:-0} )); then
				_zupdate_net "$log" git -C "$ZDOTDIR" fetch -q &
				wait $!
			else
				_zupdate_net "$log" git -C "$ZDOTDIR" fetch -q
			fi
			[[ -e "$log.failed" ]]
		}; then
			rm -f "$log.failed"
			_zupdate_log_reason "$log"
			zu_records+=(offline $repo_name "$ZDOTDIR" "git fetch failed: $REPLY" "")
		else
			refs=("${(@f)$(git -C "$ZDOTDIR" rev-parse @ '@{u}')}")
			local base=$(git -C "$ZDOTDIR" merge-base @ '@{u}' 2>/dev/null)
			if [[ "$refs[1]" == "$refs[2]" ]]; then
				zu_records+=(current $repo_name "$ZDOTDIR" "" "")
			elif [[ "$refs[2]" == "$base" ]]; then
				zu_records+=(ahead $repo_name "$ZDOTDIR" "" "")
			elif [[ "$refs[1]" != "$base" ]]; then
				zu_records+=(warn $repo_name "$ZDOTDIR" "the current branch has diverged from its remote; not updating it" diverged)
			elif [[ "$action" == check ]]; then
				zu_records+=(available $repo_name "$ZDOTDIR" $refs)
			elif git -C "$ZDOTDIR" merge -q --ff-only "$refs[2]" &>| "$log"; then
				zu_records+=(updated $repo_name "$ZDOTDIR" $refs)
				# compinit only rebuilds its dump when the number of completion files
				# changes, so one renamed or given another #compdef would be missed
				[[ -z "$ZSH_COMPDUMP" ]] || git -C "$ZDOTDIR" diff --quiet $refs -- completions \
					|| rm -f "$ZSH_COMPDUMP"{,.zwc}
				# Tracked stage files the user's overlay replaces don't run, so their
				# upstream changes would be missed silently: point them out.
				local changed
				for changed in ${(f)"$(git -C "$ZDOTDIR" diff --name-only $refs -- zstages)"}; do
					[[ -f "$ZDOTDIR/user/${changed#zstages/}" ]] || continue
					zu_records+=(warn $repo_name "$ZDOTDIR" "${changed} changed upstream, and your user/${changed#zstages/} replaces it. Review: git -C \"\$ZDOTDIR\" diff ${refs[1]:0:7}.. -- ${changed}" "")
				done
			else
				zu_records+=(fail $repo_name "$ZDOTDIR" "couldn't fast-forward, probably because of local changes; see $log" "")
			fi
		fi
	fi

	# ---- Vendored repos: install what was fetched
	local kind old new
	local -i i=0
	for kind name vdir track in $fetching; do
		(( i++ ))
		log="$_ZUPDATE_DIR/$name.log"
		(( pids[i] )) && wait $pids[i]
		if [[ -e "$log.failed" ]]; then
			rm -f "$log.failed"
			_zupdate_log_reason "$log"
			zu_records+=(offline $name "$vdir" "git $kind failed: $REPLY" "")
			continue
		fi
		[[ "$kind" == clone ]] && { zu_records+=(cloned $name "$vdir" "" ""); continue }

		old=$(git -C "$vdir" rev-parse HEAD 2>/dev/null)
		new=$(git -C "$vdir" rev-parse "refs/remotes/origin/$track" 2>/dev/null)
		if [[ "$action" == check ]]; then
			[[ "$old" == "$new" ]] || zu_records+=(available $name "$vdir" "$old" "$new")
		elif ! git -C "$vdir" checkout -q -B "$track" --track "origin/$track" &>| "$log"; then
			_zupdate_log_reason "$log"
			zu_records+=(fail $name "$vdir" "git checkout failed: $REPLY" "")
		elif [[ "$old" == "$new" ]]; then
			zu_records+=(current $name "$vdir" "" "")
		else
			zu_records+=(updated $name "$vdir" "$old" "$new")
		fi
	done

	# Drop what's left of the submodule wiring, once no .gitmodules exists
	if [[ "$action" == apply && ${#entries} -gt 0 && ! -e "$ZDOTDIR/.gitmodules" ]]; then
		local key
		for key in ${(f)"$(git -C "$ZDOTDIR" config --local --name-only --get-regexp '^submodule\.' 2>/dev/null)"}; do
			git -C "$ZDOTDIR" config --local --remove-section "${key%.*}" 2>/dev/null
		done
		[[ -d "$ZDOTDIR/.git/modules" ]] && find "$ZDOTDIR/.git/modules" -depth -type d -empty -delete 2>/dev/null
	fi
	return 0
}

# Compiles file $1 if its .zwc is missing or older. $2: verbosity
# -U, or the aliases of the shell that happens to run this would be compiled into
# the functions of every shell. Written aside first, since a shell starting
# meanwhile would read a half-written .zwc.
function _zcompile_file {
	local f="$1"
	local -i verbosity="${2:-0}"
	local filepath="${${f:h}#$ZDOTDIR/}"
	local tmp="$f.$$.zwc"

	# If checking for test files, leave early
	[[ "$filepath" == */test* ]] && return

	(( $verbosity > 2 )) && print_fn -nd "Checking $filepath/${f:t}..."
	if [[ ! -f "${f}.zwc" || "$f" -nt "${f}.zwc" ]]; then
		(( $verbosity > 1 )) && print_fn -ni "Compiling $filepath/${f:t}..."
		zcompile -U "$tmp" "$f" && mv -f "$tmp" "$f.zwc" || { rm -f "$tmp"; return 1 }
	fi
}

# Compiles lib/ and the loaded plugins where the source is newer. $1: verbosity
function _zupdate_compile {
	local f
	local -a plugin_dirs=("$ZSH_CUSTOM") p_results
	[[ -n "$ZSH" ]] && plugin_dirs+=("$ZSH")
	for f in "$ZDOTDIR"/lib/{**/*.zsh,util/*}(N.); do
		[[ "$f" == *.zwc ]] && continue
		_zcompile_file "$f" $1
	done
	local plugin
	for plugin in $plugins; do
		# If results were found, pick the first one
		p_results=(${^plugin_dirs}/plugins/$plugin(N))
		(( ${#p_results} )) || continue
		for f in "${p_results[1]}"/**/*.zsh(N.); do
			_zcompile_file "$f" $1
		done
	done
	return 0
}

function zupdate {
	if [[ -d "${ZDOTDIR}/.git" ]]; then
		(( ${+commands[git]} )) || return 1
	else
		print_fn -e "No git repo found in ZDOTDIR (${ZDOTDIR}). This function does nothing."
		return 1
	fi

	local -r usage=(
		"Usage: ${funcstack[1]} [OPTION...]"
		"\t[-h|--help] : Print this help message"
		"\t[-v] / [-q] : Increase / Decrease verbosity. -v also shows what changed in each updated repo"
		"\t[-a|--all]  : Update all steps. Overrides options -r, -s, -c"
		"\t[-r|--repo] : Update repo"
		"\t[-s|--submodules] : Clone or update the vendored repos (conf/vendor.tsv)"
		"\t[-c|--compile] : Compile .zsh in lib/ and plugins/"
		"\t[-C|--clean] : Clean .zwc files from lib/ and plugins/"
		"The starting verbosity is set by: zstyle ':zprofile:update:manual' output silent|summary|full"
		"Automatic updates are set up in \$ZDOTDIR/user/settings.zsh; see conf/user.example/settings.zsh"
	)

	## Setup parseopts
	local f_help f_verbosity
	local -aU f_steps
	zparseopts -D -F -K -- \
		{h,-help}=f_help \
		v+=f_verbosity q+=f_verbosity \
		{a,-all}=f_steps \
		{r,-repo}=f_steps \
		{s,-submodules}=f_steps \
		{c,-compile}=f_steps \
		{C,-clean}=f_steps \
		|| return 1

	## Help/usage message
	if [[ "$f_help" ]]; then
		>&2 print -l $usage
		[[ "$f_help" ]]; return $?
	fi

	### Arg parsing
	# Verbosity
	local REPLY
	_zupdate_level manual
	local -i verbosity=$REPLY
	f_verbosity="${(j::)f_verbosity//-}"
	(( verbosity += (${#f_verbosity//q} - ${#${f_verbosity//v}}) ))
	(( verbosity < 0 )) && verbosity=0

	# Steps
	if [[ -z "$f_steps" ]] || (( ${f_steps[(I)(-a|--all)]} ));	then
		f_steps=(-r -s -c)
	fi

	local -a targets=()
	(( ${f_steps[(I)(-r|--repo)]} )) && targets+=(repo)
	(( ${f_steps[(I)(-s|--submodules)]} )) && targets+=(submodules)

	# Locked throughout: a file compiled while an update replaces it would get a
	# .zwc with the old code that's newer than the source, and so never replaced
	local -i retval=0
	local zu_lock_fd
	if ! _zupdate_lock 0; then
		(( verbosity )) && print_fn -ni "Waiting for a running update to finish..."
		_zupdate_lock ${zu_timeout:-120} || { print_fn -e "Another update is still running"; return 1 }
	fi
	{
		if (( ${#targets} )); then
			local -a zu_records=()
			(( verbosity )) && [[ -t 2 ]] && >&2 printf "Checking for updates..."
			_zupdate_sync apply 1 $targets
			(( verbosity )) && [[ -t 2 ]] && >&2 printf '\r\033[0K'
			_zupdate_show manual $verbosity "${(@)zu_records}"

			local st name dir old new
			for st name dir old new in "${(@)zu_records}"; do
				case $st in
				fail|offline ) retval=1 ;;
				ahead ) (( retval )) || retval=2 ;;
				warn ) [[ "$new" == diverged ]] && (( ! retval )) && retval=3 ;;
				esac
			done
			# What the auto-updater had left to say or ask is settled now
			if (( ${#targets} == 2 && retval != 1 )); then
				rm -f "$_ZUPDATE_DIR"/{report,pending}
				_zautoupdate_stamp 0
			fi
		fi

		# Clean up .zwc files
		if (( ${f_steps[(I)(-C|--clean)]} )); then
			local -a plugin_dirs=("$ZSH_CUSTOM")
			[[ -n "$ZSH" ]] && plugin_dirs+=("$ZSH")
			(( $verbosity )) && print "Cleaning up *.zwc files in lib/ and plugins..."
			rm -f "${ZDOTDIR}"/{extensions,lib}/**/*.zwc(.N) ${^plugin_dirs}/plugins/*/**/*.zwc(.N)
		fi

		# (Re)compile libraries and plugins
		if (( ${f_steps[(I)(-c|--compile)]} )); then
			(( $verbosity )) && print "Recompiling libraries and plugins..."
			_zupdate_compile $verbosity
		fi
	} always {
		[[ -n "$zu_lock_fd" ]] && zsystem flock -u $zu_lock_fd
	}

	if (( ${f_steps[(I)(-c|--compile)]} )); then
		(( $verbosity )) && print "Reloading freshly recompiled libraries..."
		zsource -L
	fi

	# Warn on completion drift between lib/ functions and completions/_<name>.
	# Silent on success; non-zero exit is informational, not fatal.
	# Invoked via `zsh` rather than its shebang: Termux has no /usr/bin/env.
	if [[ -r "${ZDOTDIR}/conf/check-completions.zsh" ]]; then
		zsh "${ZDOTDIR}/conf/check-completions.zsh" -q || \
			print_fn -w "completion drift detected — see above; run conf/check-completions.zsh for details"
	fi
	return $retval
}

# Clones the vendored repos in $@ (paths, for the message) while a shell starts,
# which can't do without them. A failure is only retried here an hour later, so
# a missing or unresponsive network doesn't hold up every shell meanwhile.
function _zupdate_missing {
	zmodload zsh/datetime
	local -r stamp="$_ZUPDATE_DIR/clone_failed"
	local -i zu_timeout=60 last=0
	[[ -r "$stamp" ]] && last=$(<"$stamp")
	if (( EPOCHSECONDS - last < 3600 && last <= EPOCHSECONDS )); then
		print_fn -nw "%s" "Vendored repos not cloned yet: $*. Run 'zupdate --submodules' to try again."
		return 1
	fi
	# Give up on a silent connection sooner than on a slow one
	local -x GIT_HTTP_LOW_SPEED_LIMIT=${GIT_HTTP_LOW_SPEED_LIMIT:-1} GIT_HTTP_LOW_SPEED_TIME=${GIT_HTTP_LOW_SPEED_TIME:-10}
	# Stamped first, so Ctrl-C counts as a failure too
	[[ -d "$_ZUPDATE_DIR" ]] || mkdir -p "$_ZUPDATE_DIR"
	print -r -- $EPOCHSECONDS >| "$stamp"
	# Ctrl-C stops the wait, not the shell that's starting
	setopt local_options local_traps
	trap ':' INT
	( trap 'exit 130' INT; zupdate --submodules ) && rm -f "$stamp"
}

# ============================================================================
# Auto-updater
# ============================================================================
# Started by zstages/rc/05-autoupdate.zsh. When no check is due it only reads
# one small file, without forking. Network access never holds up a shell except
# in foreground mode.

# Sets REPLY to the days between checks
function _zautoupdate_frequency {
	zstyle -s ':zprofile:update:auto' frequency REPLY && [[ "$REPLY" == <-> ]] || REPLY=1
}

# Records a check made now. $1: how many checks in a row have failed; after a
# failed one the next is due in an hour (or sooner, if checks are that frequent).
function _zautoupdate_stamp {
	zmodload zsh/datetime
	local REPLY
	local -i when=$EPOCHSECONDS
	if (( $1 )); then
		_zautoupdate_frequency
		(( REPLY )) && (( when += 3600 - REPLY * 86400 ))
	fi
	print -r -- "$when $1" >| "$_ZUPDATE_DIR/last_check"
}

# Whether it's time to check again. Sets the caller's zu_fails.
function _zautoupdate_due {
	zmodload zsh/datetime
	local REPLY
	local -a last=(0 0)
	[[ -r "$_ZUPDATE_DIR/last_check" ]] && last=(${=$(<"$_ZUPDATE_DIR/last_check")})
	[[ "$last[1]" == <-> && "$last[2]" == <-> ]] || last=(0 0)
	zu_fails=$last[2]
	_zautoupdate_frequency
	# A time in the future means the clock was set back
	(( EPOCHSECONDS - last[1] >= REPLY * 86400 || last[1] > EPOCHSECONDS ))
}

# Does one run and leaves what's worth telling in the report file. Always runs
# in a subshell: it changes the environment, and its exit frees the lock.
#   _zautoupdate_worker check|apply FETCH(0|1) TIMEOUT
function _zautoupdate_worker {
	emulate -L zsh
	local -r action=$1
	local -i do_fetch=$2 zu_timeout=$3 zu_fails=0
	local zu_lock_fd REPLY
	_zupdate_lock 0 || return 0
	# Another shell may have finished a check since this one decided to
	_zautoupdate_due || (( ! do_fetch )) || return 0

	unset $_ZUPDATE_GIT_VARS
	# Nothing here may ask for a password
	local ssh_cmd=${GIT_SSH_COMMAND:-$(git -C "$ZDOTDIR" config core.sshCommand)}
	export GIT_SSH_COMMAND="${ssh_cmd:-${GIT_SSH:-ssh}} -o BatchMode=yes -o ConnectTimeout=10"
	export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS= SSH_ASKPASS_REQUIRE=never

	local -a targets zu_records=() report=()
	zstyle -a ':zprofile:update:auto' targets targets && (( ${#targets} )) || targets=(all)
	_zupdate_sync $action $do_fetch $targets

	local st name dir old new
	local -i offline=0 updated=0 available=0
	for st name dir old new in "${(@)zu_records}"; do
		case $st in
		offline ) offline=1 ;;
		updated|cloned ) updated=1 ;;
		available ) available=1 ;;
		esac
	done
	if (( do_fetch )); then
		(( zu_fails = offline ? zu_fails + 1 : 0 ))
		_zautoupdate_stamp $zu_fails
	fi

	# Being offline is normal, so failed fetches are only told once they add up
	_zupdate_level auto
	local -i tell_offline=$(( REPLY > 1 || zu_fails == 5 ))
	for st name dir old new in "${(@)zu_records}"; do
		case $st in
		current|ahead|skip ) continue ;;
		offline ) (( tell_offline )) || continue ;;
		esac
		report+=("$st" "$name" "$dir" "$old" "$new")
	done

	local mode
	zstyle -s ':zprofile:update:auto' mode mode
	if [[ "$action" == check && "$mode" == prompt ]]; then
		(( available )) && : >| "$_ZUPDATE_DIR/pending"
	elif (( ${#report} )) && { (( REPLY )) || [[ "$action" == check ]] }; then
		print -rl -- "${(@qq)report}" >| "$_ZUPDATE_DIR/report.new" \
			&& mv -f "$_ZUPDATE_DIR/report.new" "$_ZUPDATE_DIR/report"
	fi

	(( updated )) && _zupdate_compile 0
	return 0
}

# Prints and removes the report, if there's one. $1 is 1 when this shell was
# already running the old files. Sets the caller's zu_restart to 1 when this
# repo itself was updated.
function _zautoupdate_report {
	emulate -L zsh
	[[ -e "$_ZUPDATE_DIR/report" ]] || return 1
	# Renaming it first means only one shell gets to print it
	local -r mine="$_ZUPDATE_DIR/report.$$"
	mv "$_ZUPDATE_DIR/report" "$mine" 2>/dev/null || return 1
	local -a records=("${(@Q)${(@f)$(<$mine)}}")
	rm -f "$mine"

	local REPLY st name dir old new
	for st name dir old new in "${(@)records}"; do
		[[ "$st" == updated && "$dir" == "$ZDOTDIR" ]] && zu_restart=1
	done
	_zupdate_level auto
	# Silent means silent, even for a report written before it was set; only
	# reminder mode's reminder still shows
	if (( ! REPLY )); then
		local -a kept=()
		for st name dir old new in "${(@)records}"; do
			[[ "$st" == available ]] && kept+=("$st" "$name" "$dir" "$old" "$new")
		done
		records=("${(@)kept}")
		(( ${#records} )) || return 0
		REPLY=1
	fi
	_zupdate_show auto $REPLY "${(@)records}"
	(( $1 && zu_restart )) && print_fn -ni "New shells use the update; run 'exec zsh' to load it in this one."
	return 0
}

# precmd hook, run once: by the first prompt the shell has read all its files,
# so replacing them can't mix two versions in it.
function _zautoupdate_start {
	add-zsh-hook -d precmd _zautoupdate_start
	( trap '' HUP; _zautoupdate_worker $_ZAUTOUPDATE_ACTION 1 120 ) </dev/null &>/dev/null &|
	typeset -g _ZAUTOUPDATE_PID=$!
	add-zsh-hook precmd _zautoupdate_notify
}

# precmd hook: tells the result before the first prompt after it's known
function _zautoupdate_notify {
	local -i running=0 zu_restart=0
	kill -0 $_ZAUTOUPDATE_PID 2>/dev/null && running=1
	_zautoupdate_report 1 || (( ! running )) || return 0
	add-zsh-hook -d precmd _zautoupdate_notify
	unset _ZAUTOUPDATE_PID _ZAUTOUPDATE_ACTION
}

# Whether keys were typed before the prompt mode's question could show up
function _zautoupdate_typed_ahead {
	zmodload zsh/zselect || return 1
	local termios
	termios=$(stty -g 2>/dev/null) || return 1
	{
		stty -icanon
		zselect -t 0 -r 0
	} always {
		stty $termios
	}
}

# Runs an update now, prints it, and starts the shell over if its own files
# changed: lib/core and the env stage were already read from the old ones.
#   _zautoupdate_now FETCH(0|1)
function _zautoupdate_now {
	setopt local_options local_traps
	local -r before=$(unset $_ZUPDATE_GIT_VARS; git -C "$ZDOTDIR" rev-parse HEAD 2>/dev/null)
	# Ctrl-C stops the update, not the shell that's starting
	trap ':' INT
	( trap 'exit 130' INT; _zautoupdate_worker apply $1 5 ) </dev/null &>/dev/null
	(( $? == 130 )) && _zautoupdate_stamp 1
	>&2 printf '\r\033[0K'
	_zautoupdate_report 0
	[[ "$(unset $_ZUPDATE_GIT_VARS; git -C "$ZDOTDIR" rev-parse HEAD 2>/dev/null)" == "$before" ]] && return 0
	local -a args=()
	[[ -o login ]] && args+=(-l)
	exec zsh $args
}

function _zautoupdate {
	emulate -L zsh
	local mode
	zstyle -s ':zprofile:update:auto' mode mode || mode=background
	case $mode in
	disabled ) return 0 ;;
	background|foreground|prompt|reminder ) ;;
	* )
		print_fn -w "Unknown auto-update mode '%s'; use background, foreground, prompt, reminder or disabled" "$mode"
		return 1
	;;
	esac
	# Only the repo's owner updates it: root's shared ZDOTDIR has no .git
	(( ${+commands[git]} )) && [[ -d "$ZDOTDIR/.git" && -O "$ZDOTDIR" && "$ZPROFILE_REPO" == "${ZDOTDIR:A}" ]] || return 0

	local -i zu_restart=0 zu_fails=0
	# Left by a background run whose shell closed before it could tell
	_zautoupdate_report 0

	local REPLY
	if [[ "$mode" == prompt && -e "$_ZUPDATE_DIR/pending" ]]; then
		_zautoupdate_typed_ahead && return 0
		rm -f "$_ZUPDATE_DIR/pending"
		# Already fetched, so this and the update itself need no network. Look
		# again, since the repos may have been updated by hand meanwhile.
		local -a targets zu_records=() names=()
		zstyle -a ':zprofile:update:auto' targets targets && (( ${#targets} )) || targets=(all)
		_zupdate_sync check 0 $targets
		local st name dir old new
		for st name dir old new in "${(@)zu_records}"; do
			[[ "$st" == available ]] && names+=($name)
		done
		if (( ${#names} )); then
			local answer
			>&2 printf '%s' "Updates available for ${(j:, :)names}. Install them now? [Y/n] "
			read -rs -k 1 answer
			>&2 print
			if [[ "$answer" == [yY$'\n'] ]]; then
				_zautoupdate_now 0
			else
				print_fn -ni "Run 'zupdate' to install them later."
			fi
			return 0
		fi
	fi

	_zautoupdate_due || return 0
	# After a failed check, foreground mode retries in the background until one
	# works, so a network that doesn't answer holds up a single shell
	[[ "$mode" == foreground ]] && (( zu_fails )) && mode=background
	case $mode in
	foreground )
		_zupdate_level auto
		(( REPLY )) && >&2 printf 'Checking for updates...'
		_zautoupdate_now 1
	;;
	* )
		typeset -g _ZAUTOUPDATE_ACTION=check
		[[ "$mode" == background ]] && _ZAUTOUPDATE_ACTION=apply
		autoload -Uz add-zsh-hook
		add-zsh-hook precmd _zautoupdate_start
	;;
	esac
}
