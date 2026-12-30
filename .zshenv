##############################################################################
#                            .zshenv
#
# File loaded 1st.
#
# Used for setting user's environment variables;
# it should not contain commands that produce output
# or assume the shell is attached to a TTY.
# When this file exists, it will _always_ be read.
##############################################################################

# Uncomment the following lines to enable the benchmark or debug flags
# ZSH_PROFILE_BENCHMARK=1
# ZSH_PROFILE_DEBUG=1

# A script started as `zsh -eu` (or with a `#!/bin/zsh -eu` shebang) already has
# those options on here, where an unset variable or a failing check is normal and
# would abort this file or the script. Held back until the end of this file.
typeset -a _zenv_strict=()
[[ -o errexit ]] && _zenv_strict+=(errexit)
[[ -o nounset ]] && _zenv_strict+=(nounset)
unsetopt errexit nounset

# Enable debug mode if ZSH_PROFILE_DEBUG is set
[[ -n "${ZSH_PROFILE_DEBUG}" ]] && setopt XTRACE

# ============================================================================
# Benchmark Setup
# ============================================================================
# Track loading time if ZSH_PROFILE_BENCHMARK is set
if (( ${ZSH_PROFILE_BENCHMARK} )); then
	zmodload zsh/datetime
	local t_zsh_start=$EPOCHREALTIME
fi

# ============================================================================
# Helper functions
# ============================================================================

# Helper function for safe sourcing with error handling
_zsh_source_file() {
	local zsh_file=$1
	local stage=${2:-${1:t}}

	[[ -f "$zsh_file" ]] || { print -u2 "Warning: File not found: $zsh_file"; return 1; }
	[[ -r "$zsh_file" ]] || { print -u2 "Warning: File not readable: $zsh_file"; return 1; }

	local t_start
	(( ${ZSH_PROFILE_BENCHMARK} )) && t_start=$EPOCHREALTIME
	source "$zsh_file"
	(( ${ZSH_PROFILE_BENCHMARK} )) && print -u2 "[$stage] ${zsh_file:t} took $(( EPOCHREALTIME - t_start ))s"
	return 0
}

# Helper function for sourcing directories.
# With a 4th argument (a zstyle context prefix, e.g. ':zprofile:extensions'),
# each file is skipped when `zstyle -T "<prefix>:<parent dir name>" enabled` is
# false, so `zstyle ':zprofile:extensions:docker' enabled no` turns one
# extension off and `zstyle ':zprofile:extensions:*' enabled no` all of them.
_zsh_source_dir() {
	local target_dir=$1
	local stage=${2:-unknown}
	local pattern=${3:-"*.zsh"}
	local ctx=$4

	[[ -d "$target_dir" ]] || return 1

	# Stage dirs (zstages/<stage>) are overlaid with the user's untracked
	# user/<stage>: both sets are sourced together in filename order, and a user
	# file with the same name as a tracked one replaces it. Syncthing's conflict
	# copies (user/ may be synced) also end in .zsh, and would run a second time.
	local user_dir
	[[ "$target_dir" == "${ZDOTDIR}/zstages/"* ]] && user_dir="${ZDOTDIR}/user/${target_dir:t}"

	local zsh_file
	if [[ -z "$user_dir" || ! -d "$user_dir" ]]; then
		# Glob qualifiers: N (null_glob), -. (regular files, also through symlinks), on (by name)
		for zsh_file in "${target_dir}"/${~pattern}(N-.on); do
			[[ -n "$ctx" ]] && ! zstyle -T "${ctx}:${zsh_file:h:t}" enabled && continue
			_zsh_source_file "$zsh_file" "$stage"
		done
		return 0
	fi

	local -A stage_files
	for zsh_file in "${target_dir}"/${~pattern}(N-.) "${user_dir}"/${~pattern}(N-.); do
		[[ "${zsh_file:t}" == *.sync-conflict-* ]] && continue
		stage_files[${zsh_file:t}]=$zsh_file
	done
	local name
	for name in ${(ok)stage_files}; do
		_zsh_source_file "${stage_files[$name]}" "$stage"
	done
}

# ============================================================================
# Stage 1: Load core library functions
# ============================================================================
# These are fundamental utilities needed everywhere.

_zsh_source_dir "${ZDOTDIR}/lib/core" "lib/core"

# ============================================================================
# User settings
# ============================================================================
# The user's own choices, e.g. which extensions or submodules to load (`zext`,
# `zsubmod`), in the gitignored user/ overlay. Sourced after lib/core, so those
# functions exist, and before every stage, so all of them see the result.
# See conf/user.example/.

[[ -r "${ZDOTDIR}/user/settings.zsh" ]] && _zsh_source_file "${ZDOTDIR}/user/settings.zsh" "settings"

# ============================================================================
# Stage 2: Load zshenv stage files
# ============================================================================

_zsh_source_dir "${ZDOTDIR}/zstages/env" "env"

# ============================================================================
# Benchmark Output
# ============================================================================
# Benchmark output for this stage
if (( ${ZSH_PROFILE_BENCHMARK} )); then
	local t_end=$EPOCHREALTIME
	local t_total=$(( t_end - t_zsh_start ))
	print -u2 "========================================="
	print -u2 "[TOTAL] $(is_sourced_by) stage took ${t_total}s"
	print -u2 "========================================="
	print -u2 ""
	unset t_start t_end t_total
fi

(( ${#_zenv_strict} )) && setopt $_zenv_strict
unset _zenv_strict

# vim: ft=zsh ts=4 sw=4 et
