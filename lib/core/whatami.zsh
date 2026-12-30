# Machine identifiers (Linux, WSL, distro...), filled on whatami's first call in
# each shell. Not kept on disk: detecting takes no process, and a file under $HOME
# would be wrong in containers that share it (distrobox, toolbox).
typeset -agU WHATAMI_LIST=()

function whatami {
	if (( ${@[(I)-*]} )); then
		local -ra usage=("Usage: ${funcstack[1]} [-f|--force] [DISTRO...]")
		if (( ${@[(I)-h|--help]} )); then
			>&2 print -l $usage
			return 0
		elif (( ${@[(I)-f|--force]} )); then
			WHATAMI_LIST=()
			set -- "${@:#(-f|--force)}"
		else
			print -u2 "Error: Unknown option: ${@[(r)-*|--*]}"
			return 1
		fi
	fi

	# Compile list of possible identifiers for this machine
	if (( ! ${#WHATAMI_LIST} )); then
		case "${OSTYPE}" in
		solaris*)        WHATAMI_LIST+=("Solaris") ;;
		darwin*)         WHATAMI_LIST+=("macOS") ;;
		*android)        WHATAMI_LIST+=("Android") ;;
		linux*)
			WHATAMI_LIST+=("Linux")
			[[ -r /proc/version && "${(L)$(</proc/version)}" == *microsoft* ]] && WHATAMI_LIST+=("WSL")
		;;
		*bsd*)           WHATAMI_LIST+=("BSD") ;;
		msys* | cygwin*) WHATAMI_LIST+=("Windows") ;;
		*)               WHATAMI_LIST+=("${OSTYPE}") ;;
		esac

		# Distribution detection - only if Linux
		if (( ${WHATAMI_LIST[(I)Linux]} )); then
			# ID plus every ID_LIKE entry, so a derivative (e.g. EndeavourOS,
			# ID_LIKE=arch) also answers to its base.
			local line val distro
			local -a distro_like
			local -a os_release=(/etc/os-release(N) /usr/lib/os-release(N))
			if (( ${#os_release} )); then
				for line in "${(@f)$(<${os_release[1]})}"; do
					val="${${line#*=}//[\"\']/}"
					case $line in
					ID=* ) distro="${(C)val}" ;;
					ID_LIKE=* ) distro_like=(${(C)${=val}}) ;;
					esac
				done
				[[ "$distro" ]] && WHATAMI_LIST+=(${distro})
				WHATAMI_LIST+=(${distro_like:#$distro})
			fi

			# Raspberry Pi. Not from /proc/cpuinfo, which no longer names the chip
			# on 64-bit kernels
			[[ -r /proc/device-tree/model && "$(</proc/device-tree/model)" == *"Raspberry Pi"* ]] \
				&& WHATAMI_LIST+=("pi")
		fi
	fi

	if (( $# )); then
		(( ${${(@L)WHATAMI_LIST}[(I)(${(j:|:)@:l})]} ))
		return $?
	fi

	echo ${WHATAMI_LIST}
}
