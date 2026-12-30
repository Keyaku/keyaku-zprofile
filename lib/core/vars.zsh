##############################################
### PATH variable environment control
##############################################

# Checks if any of the arguments exists in $path
function haspath {
	(( 0 < ${#${@%/}:*path} ))
}

# Adds argument(s) to $path if not set and if they're existing directories. Returns false if no path was set
function addpath {
	local -i mode=0  # 0: append; 1: prepend
	[[ "$1" == (0|1) ]] && { mode=$1; shift; }

	local -a added_paths=(${^${@:|path}}(N/))

	# Add new paths using zsh expansion trickery
	(( ${#added_paths} )) && {
		local -i numpaths=${#path}
		if (( $mode )); then
			path=(${added_paths} ${path})
		else
			path+=(${added_paths})
		fi
		(( ${#path} != $numpaths ))
	}
}

# Remove argument from $path. Returns false if no value was removed
function rmpath {
	local -a removal=("$@")
	local -a tmp=(${path})

	# Use zsh array filtering with parameter expansion
	path=(${path:|removal})

	# return true if at least one argument removed
	(( 0 != ($#tmp - $#path) ))
}
