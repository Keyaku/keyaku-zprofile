
# ============================================================================
# Terminal prompts
# ============================================================================

# Prompt via read. Incorporates question and looping until non-empty REPLY
function ask {
	local -r usage=(
		"Usage: $(get_funcname) [OPTION...] [(-p|--prompt) message] [-- \`read\` opts]"
		"\t[-h|--help]"
		"\t[-B|--yn|--yesno] : Prompt for a binary yes/no answer. This overrides -o|--opts with '-o y -o n'"
		"\t[-k|--non-empty] : Prohibit empty answers"
		"\t[-p|--prompt] : Defines question for the prompt"
		"\t[-o|--opts] : Add possible answer(s)"
		"\t[-d|--default] : Make argument the default answer if empty"
	)

	local -a valid_y=(yes ye y)
	local -a valid_n=(no n)
	local -a valid_yn=(${valid_y[@]} ${valid_n[@]})
	local -a valid_yn_short=(y n)

	## Setup parseopts
	local f_help f_yesno f_nonEmpty f_prompt f_options f_default
	zparseopts -D -E -K -- \
		{h,-help}=f_help \
		{B,-yn,-yesno}=f_yesno \
		{k,-non-empty}=f_nonEmpty \
		{p,-prompt}:=f_prompt \
		{o,-opts}+:=f_options \
		{d,-default}:=f_default
	zopt_values f_prompt f_options f_default

	## Help/usage message
	if (( ${#f_help} )); then
		>&2 print -l $usage
		return ${#f_help}
	fi

	## Parse arguments
	local v_prompt v_default v_options=()
	(( ${#f_prompt} )) && v_prompt="${f_prompt[-1]}"

	[[ "${f_options}" ]] && {
		local i
		for (( i=2; i<=${#f_options}; i+=2 )); do
			v_options+=("${f_options[$i]}")
		done
	}
	# If yesno was requested, override options
	(( ${#f_yesno} )) && v_options=(${valid_yn})
	local -a printed_opts=(${v_options})
	(( ${#f_yesno} )) && printed_opts=(${valid_yn_short})

	[[ "${f_default}" ]] && {
		# If default was defined but nonEmpty is set to true, throw error
		if [[ "$f_nonEmpty" ]]; then
			print_fn -e "'-k' and '-d' are mutually exclusive"
			return 1
		fi
		v_default="${f_default[-1]}"
		# Options match in any case, but a free-form default is kept as it is
		(( ${#f_yesno} )) || array_has v_options "${v_default:l}" && v_default="${v_default:l}"
		# If going for yes/no, make sure the default is valid
		if (( ${#f_yesno} )) && ! array_has valid_yn "$v_default"; then
			print_fn -e "Invalid default value: '$v_default'"
			return 1
		fi

		## Uppercase default option
		if array_has printed_opts "$v_default"; then
			local idx=${printed_opts[(ie)$v_default]}
			printed_opts[$idx]=("${v_default:u}")
		elif (( ${#printed_opts} )); then
			printed_opts=("${v_default:u}" ${printed_opts})
		else
			printed_opts=("$v_default")
		fi
	}

	## Read extra arguments
	local -a extra_args=()
	while (( $# )); do
		case $1 in
		-- )
			shift
			extra_args=($@)
		;;
		-* ) print_fn -w "Invalid argument: '$1'"
		;;
		* )
			# if a number, consider it a time amount
			if [[ -z "$v_prompt" ]]; then
				v_prompt="${1}"
			else
				print_fn -w "Discarded argument: '%s'\n\t%s\n" "$1" "Prompt message already defined"
			fi
		;;
		esac
		shift
	done

	## Prepare prompt message
	v_prompt="${v_prompt:+$v_prompt }${printed_opts:+[${(j:/:)printed_opts}]}"
	[[ "${v_prompt}" ]] && v_prompt="${v_prompt}"$'\n'

	## Begin prompting
	local -i retval=0
	local v_answer
	REPLY=""
	while [[ -z "${v_answer}" ]]; do
		printf '%s> ' "${v_prompt}"
		read -r ${extra_args} || return 1

		if [[ -z "${REPLY}" ]]; then
			if [[ "$f_nonEmpty" ]]; then
				echo "Answer cannot be empty."
			elif [[ "${v_default}" ]]; then
				v_answer="${v_default}"
			fi
		elif (( 0 < ${#v_options} )) && ! array_has v_options "${REPLY:l}" && ! array_has v_options "$REPLY"; then
			printf "Invalid answer: '%s'\n" "${REPLY}"
		else
			v_answer="$REPLY"
		fi
	done
	REPLY="$v_answer"

	if (( ${#f_yesno} )); then
		REPLY="${REPLY:l}"
		array_has valid_y "$REPLY"
		retval=$?
	fi

	return $retval
}


# ============================================================================
# Dialog prompts
# ============================================================================

# Get the first installed dialog prompt from list
function get-prompt {
	local PROMPT_TYPES=(kdialog dialog zenity)
	local ptype

	for ptype in ${PROMPT_TYPES[@]}; do
		(( ${+commands[$ptype]} )) && {
			echo "$ptype"
			return 0
		}
	done

	return 1
}

function prompt-user {
	check_argc $# 1 1 || return 1
	local message="$1"

	case $(get-prompt) in
	kdialog ) kdialog --msgbox "$message" &>/dev/null
	;;
	dialog ) dialog --msgbox "$message" 10 60
	;;
	zenity ) zenity --info --text="$message" &>/dev/null
	;;
	esac
}

# Prints the number (from 1) of the option picked
function prompt-radio {
	check_argc $# 2 || return 1
	local title="$1"
	shift
	local -a rows=() zenity_rows=()

	local -i idx=1
	local opt
	for opt in "$@"; do
		rows+=($idx "$opt" off)
		zenity_rows+=(FALSE $idx "$opt")
		((idx++))
	done

	case $(get-prompt) in
	kdialog ) kdialog --radiolist "$title" "${(@)rows}"
	;;
	dialog ) dialog --stdout --radiolist "$title" 0 0 0 "${(@)rows}"
	;;
	zenity )
		zenity --title="$title" --list --radiolist --column="" --column="#" --column="Option" \
			--print-column=2 "${(@)zenity_rows}"
	;;
	esac
}

function prompt-yesno {
	check_argc $# 1 1 || return 1
	local message="$1"

	case $(get-prompt) in
	kdialog ) kdialog --yesno "$message" &>/dev/null
	;;
	dialog ) dialog --yesno "$message" 10 60
	;;
	zenity ) zenity --question --text="$message" &>/dev/null
	;;
	esac
}

function prompt-dir {
	check_argc $# 1 2 || return 1
	local title="$1"
	local startdir="${2:-$HOME}"

	case $(get-prompt) in
	kdialog ) kdialog --title "$title" --getexistingdirectory "$startdir"
	;;
	dialog ) dialog --stdout --title "$title" --dselect "${startdir%/}/" 10 60
	;;
	zenity ) zenity --title="$title" --file-selection --directory --filename="${startdir%/}/"
	;;
	esac
}
