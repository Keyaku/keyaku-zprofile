##############################################################################
# Various utilities
##############################################################################

# ============================================================================
# Output helpers
# ============================================================================
# Print "Current <noun>: <current>" plus the remaining OPTIONs as alternatives.
# Designed for the bare-call branch of CLIs that switch between named modes
# (e.g. termux_pkgmgr), so they don't each re-roll the same loop+join.
function list_options {
	local -ra usage=(
		"Usage: ${funcstack[1]} [-n NOUN] [-c CURRENT] [-H HINT] OPTION..."
		"Print the current value and the remaining OPTIONs as alternatives."
		""
		"  -n, --noun=NOUN     Label for the current value (default: 'value')"
		"  -c, --current=VAL   Current value to exclude from alternatives"
		"  -H, --hint=TEXT     Extra line printed when alternatives exist"
		"  -h, --help          Show this help"
	)
	local -a o_noun o_current o_hint o_help
	zparseopts -D -F -K -- \
		{n,-noun}:=o_noun \
		{c,-current}:=o_current \
		{H,-hint}:=o_hint \
		{h,-help}=o_help \
	|| { >&2 print -l $usage; return 2 }
	zopt_values o_noun o_current o_hint
	if (( ${#o_help} )); then >&2 print -l $usage; return 0; fi
	check_argc $# 1 || { >&2 print -l $usage; return 2 }

	local -r noun="${o_noun[2]:-value}"
	local -r current="${o_current[2]:-}"
	local -r hint="${o_hint[2]:-}"

	print -- "Current ${noun}: ${current:-unknown}"
	local opt
	local -a alternatives=()
	for opt in "$@"; do
		[[ "$opt" == "$current" ]] || alternatives+=("$opt")
	done
	if (( ${#alternatives} )); then
		print -- "Alternatives: ${(j:, :)alternatives}"
		[[ -n "$hint" ]] && print -- "$hint"
	else
		print -- "No alternatives available."
	fi
}

# ============================================================================
# Network tools
# ============================================================================
# Define listen_ports as one of these, in order of preference
function listen_ports {
	if (( ${+commands[netstat]} )); then
		netstat -ltpn
	elif (( ${+commands[lsof]} )); then
		sudo lsof -P 2>/dev/null | sed '1p;/LISTEN/!d'
	else
		print_fn -e "netstat or lsof required but not installed"
	fi
}

### Hardware info
alias get-requested-cpu-clock='cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq'

function gpu-list {
	local -A all_cmds=(
		[lshw]="-C display"
		[lspci]="-kd ::03xx"
	)

	# Check which commands are installed
	local cmd_name cmd_args
	for cmd_name in ${(@k)all_cmds}; do
		if ! command-has $cmd_name; then
			unset "all_cmds[$cmd_name]"
		fi
	done
	cmd_name=""

	local -r usage=(
		"Usage: ${funcstack[1]} [OPTION...] [-t|--tool=]<tool name>"
		"\t[-h|--help]"
		"\t[-t|--tool]"
	)

	## Setup parseopts
	local f_help f_tool
	zparseopts -D -F -K -- \
		{h,-help}=f_help \
		{t,-tool}:=f_tool \
		|| return $?
	zopt_values f_tool

	## Help/usage message
	if { (( ! $# )) && [[ -z "${f_tool}" ]] } || [[ "$f_help" ]]; then
		>&2 print -l $usage
		printf "Available tools are:\n\t%s\n" "${(*k)all_cmds}"
		[[ "$f_help" ]]; return $?
	fi

	#
	[[ "${f_tool}" ]] && cmd_name="${f_tool[-1]}"

	# Set from args
	while (( $# )); do
		if [[ "$cmd_name" ]]; then
			print_fn -e "Arguments discarded: You may pick just 1 tool"
			return 1
		elif array_keys_has all_cmds "$1"; then
			cmd_name="$1"
		else
			print_fn -w "Invalid or unsupported tool: '$1'"
		fi
		shift
	done

	# TODO: If no args, begin interactive selection

	# Error checking
	if [[ -z "$cmd_name" ]]; then
		print_fn -e "No tool provided"
		return 1
	elif ! array_keys_has all_cmds "$cmd_name"; then
		print_fn -e "Invalid or unsupported tool: '$cmd_name'"
		return 2
	fi

	cmd_args=(${(z)all_cmds[$cmd_name]})
	sudo ${cmd_name} ${cmd_args}
}


# ============================================================================
# System tools
# ============================================================================
# Get total size of given directory
function du_hast {
	du -hs $@ | sort -rh
}

function sysbinpath {
	local arg found
	for arg; do
		# Search only system paths, ignoring user paths
		found=$(whence -pa "$arg" 2>/dev/null | grep -m1 '^/usr/')
		if [[ -n "$found" ]]; then
			echo "$found"
		else
			print_fn -e "No system binary found for '$arg'"
			return 1
		fi
	done
}

# ============================================================================
# Memory tools
# ============================================================================
function meminfo {
	local -r usage=("Usage: ${funcstack[1]} [OPTION...]"
		"\t[-h|--help]"
		"\t[-a|--all]   : Prints Usable memory / Total memory (default)"
		"\t[-f|--free]  : Prints Usable memory"
		"\t[-t|--total] : Prints Total memory"
	)

	## Setup func opts
	local f_help f_all f_free f_total
	zparseopts -D -F -K -- \
		{h,-help}=f_help \
		{a,-all}=f_all \
		{f,-free}=f_free \
		{t,-total}=f_total \
		|| return 1

	## Help/usage message
	if [[ "$f_help" ]]; then
		>&2 print -l $usage
		[[ "$f_help" ]]; return $?
	## Default --all flag
	elif [[ -z "$f_free$f_total" ]]; then
		f_all=1
	fi

	## Parse arguments
	[[ "$f_all" ]] && {
		f_free=1
		f_total=1
	}

	local -A meminfo
	local key val
	while IFS=: read -r key val; do
		meminfo[${key// /}]=${val// /}
	done < /proc/meminfo

	local memUsable memTotal
	local memory

	if [[ "$f_free" ]]; then
		# Search for MemAvailable. If non-existant, search for MemFree
		memUsable=$(( ${${meminfo[MemAvailable]:-${meminfo[MemFree]}}%kB} / 1000 ))
		memUsable="$(echo $memUsable | sed ':a;s/\B[0-9]\{3\}\>/ &/;ta') MB"
	fi

	if [[ "$f_total" ]]; then
		memTotal=$(( ${meminfo[MemTotal]%kB} / 1000 ))
		memTotal="$(echo $memTotal | sed ':a;s/\B[0-9]\{3\}\>/ &/;ta') MB"
	fi

	if [[ "$memUsable" ]] && [[ "$memTotal" ]]; then
		memory="$memUsable (Usable) / $memTotal (Total)"
	elif [[ "$memUsable" ]]; then
		memory="$memUsable"
	elif [[ "$memTotal" ]]; then
		memory="$memTotal"
	fi

	## Print result
	[[ "$memory" ]] && echo "$memory"
}

# ============================================================================
# Drive tools
# ============================================================================
function disk_speedtest {
	local dd_params=(bs count oflag conv)
	local dd_line=(
		1G:1:dsync:
		64M:1:dsync:
		1M:256::fdatasync
		8k:10k::
		1M:10k::
		512:1000:dsync:
	)
	local idx_test idx_params tmp_dir
	tmp_dir=$(mktemp -d) || return 1
	for ((idx_test=1; idx_test <= ${#dd_line[@]}; idx_test++)); do
		local line="${dd_line[$idx_test]}"
		local params=("${(@s/:/)line}")
		local args=()

		for ((idx_params=1; idx_params <= ${#dd_params[@]}; idx_params++)); do
			local param_name=${dd_params[$idx_params]}
			local param_value=${params[$idx_params]}
			if [[ "$param_value" ]]; then
				args+=($param_name=$param_value)
			fi
		done

		echo "Testing for ${params[1]} blocks in ${params[2]} iteration(s)"
		dd if=/dev/zero of="$tmp_dir/test${idx_test}.img" ${args[@]}
	done

	rm -rf "${tmp_dir:?}"
}
