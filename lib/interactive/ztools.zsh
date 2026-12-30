# ============================================================================
# Various useful zsh tools
# ============================================================================

# A global sourcing function
function zsource {
	emulate -L zsh
	setopt extendedglob

	local -r usage=(
		"Usage: ${funcstack[1]} [OPTION...] [NAME...]"
		"Extension to shell built-in command 'source'."
		""
		"\t[-h|--help]          : Print this help message"
		"\t[-v] / [-q]          : Increase / Decrease verbosity"
		"\t[-a|--all]           : Reload everything (except plugins)"
		"\t[-L|--libraries]     : Reload \$ZDOTDIR/lib/{core,interactive,login}/"
		"\t[-l|--login]         : Reload zstages/profile/ and zstages/login/"
		"\t[-i|--interactive]   : Reload zstages/rc/"
		"\t[-f|--functions] [NAME...] : Reload all or named functions under \$ZSH_CUSTOM/functions/"
		"\t[-e|--extensions] [NAME...] : Reload all enabled or the named extensions under \$ZDOTDIR/extensions/"
		"\t[-p|--plugin] NAME... : Reload named plugin(s). Can be combined with -a"
	)

	# -------------------------------------------------------------------------
	# Argument parsing
	# -------------------------------------------------------------------------
	local -i f_help=0 f_all=0 f_lib=0 f_login=0 f_interactive=0
	local -i f_func=0 f_ext=0 f_plugin=0
	local -i verbosity=0
	local -A flag_names=([f]="" [e]="" [p]="")
	local current_flag="" arg char

	local -a _args=("$@")
	local -a _expanded=()

	# Expand aggregated flags (e.g. -Lli into -L -l -i)
	for arg in $_args; do
		if [[ "$arg" == -[^-]?* ]]; then
			for char in ${(s::)arg#-}; do
				_expanded+=("-$char")
			done
		else
			_expanded+=("$arg")
		fi
	done

	for arg in $_expanded; do
		case "$arg" in
		-h|--help)        f_help=1;        current_flag="" ;;
		-a|--all)         f_all=1;         current_flag="" ;;
		-L|--libraries)   f_lib=1;         current_flag="" ;;
		-l|--login)       f_login=1;       current_flag="" ;;
		-i|--interactive) f_interactive=1; current_flag="" ;;
		-f|--functions)   f_func=1;        current_flag="f" ;;
		-e|--extensions)  f_ext=1;         current_flag="e" ;;
		-p|--plugin)      f_plugin=1;      current_flag="p" ;;
		-v)               (( verbosity++ )); current_flag="" ;;
		-q)               (( verbosity-- )); current_flag="" ;;
		-*)               print_fn -e "Unknown option: $arg"; return 1 ;;
		*)
			if [[ -n "$current_flag" ]]; then
				flag_names[$current_flag]+="${flag_names[$current_flag]:+ }$arg"
			else
				print_fn -e "Unexpected argument: '$arg'"
				return 1
			fi
		;;
		esac
	done

	# -------------------------------------------------------------------------
	# Check arguments
	# -------------------------------------------------------------------------
	# Help
	if (( f_help )); then
		>&2 print -l $usage
		return 0

	# Check something was requested
	elif (( ! f_all && ! f_lib && ! f_login && ! f_interactive && ! f_func && ! f_ext && ! f_plugin )); then
		print_fn -e "not enough arguments"
		return 1
	fi

	# Expand --all
	if (( f_all )); then
		f_lib=1; f_login=1; f_interactive=1; f_func=1; f_ext=1
	fi

	# Plugin requires names
	if (( f_plugin && ! ${#${(z)flag_names[p]}} )); then
		print_fn -e "[-p|--plugin] requires at least one plugin name"
		return 1
	fi

	# -------------------------------------------------------------------------
	# Collect
	# -------------------------------------------------------------------------
	local -aU _libraries=()
	local -aU _profiles=()
	local -aU _functions=()
	local -aU _extensions=()
	local -aU _plugins=()
	local -aU func_dirs=()  # populated if f_func is set

	# Libraries (lib/script is only for the scripts that source it)
	if (( f_lib )); then
		_libraries=("$ZDOTDIR"/lib/(core|interactive|login)/*.zsh(N-.))
	fi

	# Login and interactive stages, with the user's overlay merged in like
	# _zsh_source_dir does
	local -a _stages=()
	(( f_login )) && _stages+=(profile login)
	(( f_interactive )) && _stages+=(rc)
	local _stage _file
	local -A _stage_files
	for _stage in $_stages; do
		_stage_files=()
		for _file in "$ZDOTDIR"/{zstages,user}/$_stage/*.zsh(N-.); do
			[[ "${_file:t}" == *.sync-conflict-* ]] && continue
			_stage_files[${_file:t}]=$_file
		done
		for _file in ${(ok)_stage_files}; do
			_profiles+=("$_stage_files[$_file]")
		done
	done

	# Functions
	if (( f_func )); then
		func_dirs=("$ZSH_CUSTOM"/functions/**/(-/FDN:a))
		local -a func_names=(${(z)flag_names[f]})
		if (( ${#func_names} )); then
			# Filter out any names starting with '.'
			func_names=(${func_names:#.*})
			(( ${#func_names} )) && _functions=("$ZSH_CUSTOM"/functions/**/(${(j:|:)~func_names})(-.DN:t))
		else
			_functions=(${^func_dirs}/[^.]*(-.DN:t))
		fi
	fi

	# Extensions
	if (( f_ext )); then
		local -a ext_names=(${(z)flag_names[e]})
		if (( ${#ext_names} )); then
			_extensions=("$ZDOTDIR"/extensions/(${(j:|:)~ext_names})/*.(env|plugin).zsh(-.N))
		else
			for _file in "$ZDOTDIR"/extensions/(*~example)/*.(env|plugin).zsh(-.N); do
				zstyle -T ":zprofile:extensions:${_file:h:t}" enabled && _extensions+=("$_file")
			done
		fi
	fi

	# Plugins
	if (( f_plugin )); then
		local -a plugin_paths=("$ZSH_CUSTOM/plugins" "$ZSH/plugins")
		local -a plugin_names=(${(z)flag_names[p]})
		local p name
		for name in $plugin_names; do
			for p in $plugin_paths; do
				if [[ -f "$p/$name/$name.plugin.zsh" ]]; then
					_plugins+=("$p/$name/$name.plugin.zsh")
					break
				fi
			done
		done
	fi

	# Nothing found
	local -i total=$(( ${#_libraries} + ${#_profiles} + ${#_functions} + ${#_extensions} + ${#_plugins} ))
	if (( ! total )); then
		(( verbosity >= 1 )) && print_fn -nw "No valid files found"
		return 1
	fi

	# -------------------------------------------------------------------------
	# Verbosity output
	# -------------------------------------------------------------------------
	if (( verbosity >= 2 )); then
		local -a _all_sources=($_libraries $_profiles $_extensions $_plugins)
		(( ${#_all_sources} )) && printf "%s\n" "Files to source:" ${_all_sources//"$ZDOTDIR"/\$ZDOTDIR}
		(( ${#_functions} )) && printf "%s\n" "Functions to load:" $_functions
	fi

	# -------------------------------------------------------------------------
	# Load
	# -------------------------------------------------------------------------
	_source_guard() {
		local f
		local -i retval=0
		for f; do
			source "$f"
			case $? in
			127 ) print_fn -e "error sourcing '${f//$ZDOTDIR/\$ZDOTDIR}'"
			;&
			126 )
				return 1
			;;
			esac
		done
	}

	# Libraries & Profiles
	_source_guard $_libraries $_profiles

	# Functions
	if (( ${#_functions} )); then
		local -aU func_set=(${fpath:*func_dirs})
		if (( ${#func_dirs} != ${#func_set} )); then
			local -i fc_idx=${fpath[(i)$ZSH_CUSTOM/functions]}
			(( ${#fpath} < fc_idx )) && fc_idx=0
			fpath[${fc_idx}+1,0]=(${func_dirs:|func_set})
		fi
		local fn
		for fn in $_functions; do
			(( ${+functions[$fn]} )) && unfunction "$fn"
		done
		autoload -Uz $_functions
	fi

	# Extensions & Plugins
	_source_guard $_extensions $_plugins

	# -------------------------------------------------------------------------
	# Output
	# -------------------------------------------------------------------------
	if (( verbosity >= 1 )); then
		local -i loaded=$(( ${#_libraries} + ${#_profiles} + ${#_functions} + ${#_extensions} + ${#_plugins} ))
		print_fn -ni "$loaded file(s) loaded"
		if (( verbosity > 1 )); then
			(( ${#_libraries} )) && print_fn -ni "Libraries: ${#_libraries}"
			(( ${#_profiles} )) && print_fn -ni "Profiles: ${#_profiles}"
			(( ${#_functions} )) && print_fn -ni "Functions: ${#_functions}"
			(( ${#_extensions} )) && print_fn -ni "Extensions: ${#_extensions}"
			(( ${#_plugins} )) && print_fn -ni "Plugins: ${#_plugins}"
		fi
	fi

	(( ${+functions[_source_guard]} )) && unfunction _source_guard
	return 0
}

# ============================================================================
# Startup benchmarking
# ============================================================================
# Median of a list of float samples (args). Echoes 0 on empty input.
_zbench_median() {
	local LC_ALL=C
	local -a vals=("${(@f)$(print -l -- "$@" | sort -g)}")
	local -i n=${#vals}
	(( n )) || { print 0; return; }
	if (( n & 1 )); then
		print -- ${vals[(n+1)/2]}
	else
		print -- $(( (vals[n/2] + vals[n/2+1]) / 2.0 ))
	fi
}

# Source-time profile: run `zsh -<case> -c exit` with ZSH_PROFILE_BENCHMARK set,
# $runs times, and aggregate every "<label> took <t>s" / "[TOTAL] … stage" line by
# median. Prints stage TOTALs, their sum, and the heaviest leaf files.
_zbench_profile() {
	local LC_ALL=C
	local -r case=$1
	local -i runs=$2
	local -A samples
	local -i r
	local line label t

	for (( r = 1; r <= runs; r++ )); do
		while IFS= read -r line; do
			[[ "$line" == (#b)*"took "([0-9.eE+-]##)s* ]] || continue
			t=${match[1]}
			label=${line%% took *}
			samples[$label]+=" $t"
		done < <(ZSH_PROFILE_BENCHMARK=1 zsh -${case} -c exit 2>&1)
	done

	(( ${#samples} )) || { print_fn -w "no profile samples for -$case"; return 1; }

	# Stage TOTALs + their sum
	local key
	local -F sum=0 med
	local -a total_lines=() leaf_lines=()
	for key in "${(@k)samples}"; do
		med=$(_zbench_median ${(z)samples[$key]})
		if [[ "$key" == *'[TOTAL]'* ]]; then
			total_lines+=("$(printf '%8.2f  %s' $((med * 1000)) "$key")")
			sum+=$med
		else
			leaf_lines+=("$(printf '%8.2f\t%s' $((med * 1000)) "$key")")
		fi
	done

	print -- "── -$case  (median of $runs runs) ──"
	print -l -- ${(On)total_lines}
	printf '%8.2f  %s\n' $((sum * 1000)) '[SUM of stage TOTALs]'
	print -- "  heaviest leaves (ms):"
	print -l -- ${${(On)leaf_lines}[1,12]} | sed 's/^/  /'
	print --
}

# Echoes the p10k instant-prompt cache file iff instant prompt would engage for
# this user (theme requests it and the warm cache exists). Empty otherwise — the
# environment either isn't on powerlevel10k or has instant prompt off/cold.
_zbench_p10k_instant() {
	[[ "$POWERLEVEL9K_INSTANT_PROMPT" == off ]] && return 1
	local -r f="${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
	[[ -r "$f" ]] && print -r -- "$f"
}

# Wall-clock: end-to-end startup time as actually felt. Uses hyperfine when
# present (best); else a pure-zsh mean over $runs spawns. $2 (instant) selects
# whether p10k instant prompt stays enabled (1, felt latency) or is forced off
# (0, honest full-init cost, matching the profile mode's view). Forcing off is
# done via a function-scoped exported override that the spawned shells inherit.
_zbench_wall() {
	local LC_ALL=C
	local -i runs=$1 instant=$2
	shift 2
	local -a cases=("$@")
	local c
	(( instant )) || local -x POWERLEVEL9K_INSTANT_PROMPT=off
	if (( ${+commands[hyperfine]} )); then
		local -a hf=()
		for c in $cases; do hf+=(-n "zsh -$c" "zsh -$c -c exit"); done
		hyperfine -N --warmup 5 --min-runs $(( runs < 20 ? 20 : runs )) $hf
	else
		print_fn -ni "hyperfine not found — pure-zsh mean fallback"
		local -F t0 t1 acc
		local -i i
		for c in $cases; do
			acc=0
			for (( i = 1; i <= runs; i++ )); do
				t0=$EPOCHREALTIME; zsh -$c -c exit &>/dev/null; t1=$EPOCHREALTIME
				acc+=$(( t1 - t0 ))
			done
			printf '  -%-3s mean %7.2fms  (%d runs)\n' "$c" $(( acc / runs * 1000 )) $runs
		done
	fi
}

# Benchmark this zsh environment's startup.
function zbench {
	emulate -L zsh
	setopt extendedglob
	zmodload zsh/datetime

	local -r usage=(
		"Usage: ${funcstack[1]} [OPTION...] [CASE...]"
		"Benchmark zsh startup. CASE is one or more of: l i li  (default: li)."
		""
		"\t[-h|--help]     : Print this help message"
		"\t[-n N]          : Runs per profile case (default 10)"
		"\t[-w|--wall]     : Wall-clock only (hyperfine end-to-end)"
		"\t[-p|--profile]  : Source-time profile only (ZSH_PROFILE_BENCHMARK)"
		"\t[-z|--zwc]      : A/B compare with vs without *.zwc (toggles & restores)"
		"\t[-I|--instant-prompt] : Keep p10k instant prompt ON for wall runs"
		"\t                  (default: force it OFF for honest full-init timing)"
		""
		"With neither -w nor -p, runs both."
	)

	local f_help f_wall f_profile f_zwc f_instant
	local -a n_runs_opt
	local -i n_runs=10
	zparseopts -D -F -K -- \
		{h,-help}=f_help \
		{w,-wall}=f_wall \
		{p,-profile}=f_profile \
		{z,-zwc}=f_zwc \
		{I,-instant-prompt}=f_instant \
		n:=n_runs_opt \
		|| return 1
	[[ -n "$n_runs_opt" ]] && n_runs=${n_runs_opt[2]}

	if [[ -n "$f_help" ]]; then >&2 print -l $usage; return 0; fi

	# p10k instant prompt skews wall-clock: it paints a prompt early and masks the
	# real init, so an enabled instant prompt makes the shell *feel* fast while the
	# work still happens. Default to forcing it off for wall runs (honest, and
	# consistent with profile mode, where ZSH_PROFILE_BENCHMARK disables it anyway);
	# -I keeps it on to measure felt latency instead. Only meaningful when this env
	# actually has a warm instant-prompt cache.
	local -i instant=0
	[[ -n "$f_instant" ]] && instant=1
	if _zbench_p10k_instant >/dev/null; then
		if (( instant )); then
			print_fn -ni "p10k instant prompt detected — wall runs keep it ON (felt latency)"
		else
			print_fn -ni "p10k instant prompt detected — wall runs force it OFF (honest init cost; -I to include)"
		fi
	fi

	# Remaining args = cases; validate.
	local -a cases=("${@:-li}")
	local c
	for c in $cases; do
		[[ "$c" == (l|i|li) ]] || { print_fn -e "invalid case '$c' (use l, i, li)"; return 1; }
	done

	# Default: do both wall and profile.
	local -i do_wall=0 do_profile=0
	[[ -n "$f_wall" ]] && do_wall=1
	[[ -n "$f_profile" ]] && do_profile=1
	(( do_wall || do_profile )) || { do_wall=1; do_profile=1; }

	# -z runs the whole suite twice (no-zwc, then zwc) and restores original state.
	if [[ -n "$f_zwc" ]]; then
		local -i had_zwc=0
		[[ -n "$ZDOTDIR"/lib/**/*.zwc(#qN) ]] && had_zwc=1

		print_fn -i "A/B: cleaning *.zwc …"
		zupdate -C -q >/dev/null
		print_fn -ni "═══ WITHOUT zwc ═══"
		(( do_wall ))    && _zbench_wall $n_runs $instant $cases
		(( do_profile )) && for c in $cases; do _zbench_profile $c $n_runs; done

		print_fn -i "A/B: recompiling *.zwc …"
		zupdate -c -q >/dev/null
		print_fn -ni "═══ WITH zwc ═══"
		(( do_wall ))    && _zbench_wall $n_runs $instant $cases
		(( do_profile )) && for c in $cases; do _zbench_profile $c $n_runs; done

		# Restore original state.
		(( had_zwc )) || { print_fn -i "A/B: restoring (no zwc) …"; zupdate -C -q >/dev/null; }
		return 0
	fi

	(( do_wall ))    && { print_fn -ni "Wall-clock"; _zbench_wall $n_runs $instant $cases; }
	(( do_profile )) && {
		print_fn -ni "Source-time profile"
		for c in $cases; do _zbench_profile $c $n_runs; done
	}
	return 0
}
