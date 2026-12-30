##############################################
### Argument functions
##############################################

# Check if argument is an integer
function is_int {
	local arg
	(( $# )) && for arg; do
		[[ $arg == <-> ]] || return $?
	done
}

# Check if arguments are names of arrays. No locals here: one would hide the
# caller's variable of the same name
function is_array {
	(( $# )) || return 1
	while (( $# )); do
		[[ -v "$1" && ${(Pt)1} == *array* ]] || return 1
		shift
	done
}

##############################################
### Array functions
##############################################

# Check if defined array $1 contains value(s) ${@:2}
function array_has {
	if ! is_array "$1"; then
		print -u2 "not an array: '$1'"
		return 1
	fi

	# Read before any other local exists, which could hide the caller's variable
	local -a _array_has_values=("${(@P)1}")
	local -a args=("${@:2}")
	# result is any element(s) left subtracted from the following operation
	args=("${(@)args:|_array_has_values}")
	(( 0 == ${#args} ))
}
