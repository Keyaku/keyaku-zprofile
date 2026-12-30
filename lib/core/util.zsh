# Registers the functions in lib/util/, the general-purpose library: one file per
# function, read on its first call, so shells that don't use them only pay for the
# names. By full path, since $fpath can change later. -U: without this shell's aliases.
() {
	local util
	for util; do
		[[ "${util:t}" == *.* ]] && continue  # .zwc files
		# Drop the loaded version, so `zsource -L` picks up changes
		(( ${+functions[${util:t}]} )) && unfunction "${util:t}"
		autoload -Uz "$util"
	done
} "${${(%):-%x}:A:h:h}"/util/*(N-.)
