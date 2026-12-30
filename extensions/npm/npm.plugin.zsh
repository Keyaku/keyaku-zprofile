(( ${+commands[npm]} )) || return

# Resolve the global prefix directly from the XDG layout. The preset .npmrc
# pins `prefix = ${XDG_DATA_HOME}/npm`, so we don't need to spawn `npm config
# get prefix` (a node fork costs ~100-300ms on cold start).
local _npm_pfx="${XDG_DATA_HOME:-$HOME/.local/share}/npm"

# Add global node_modules to PATH (typeset -U keeps it dedup'd).
addpath 1 "$_npm_pfx/bin"

# Append npm's share/ to MANPATH only when MANPATH is already set (without it
# man(1) falls back to its own default search, which we don't want to clobber).
[[ -n "$MANPATH" ]] && addvar MANPATH "$_npm_pfx/share"

# One-shot: append the lines of the preset .npmrc missing from the user config (the
# last value of a key wins). The substring test short-circuits once synced.
() {
	local -r preset="$ZDOTDIR/conf/home/npm/.npmrc"
	[[ -f "$NPM_CONFIG_USERCONFIG" && -r "$preset" ]] || return
	local -r current="$(<$NPM_CONFIG_USERCONFIG)"
	[[ "$current" == *'prefix = ${XDG_DATA_HOME}/npm'* ]] && return

	local -a have=("${(@f)current}") want=("${(@f)$(<$preset)}")
	want=(${want:|have})
	# Without a final newline, the first line would be glued to the last one there
	[[ -n "$(tail -c1 "$NPM_CONFIG_USERCONFIG")" ]] && want=('' "${want[@]}")
	print -rl -- "${want[@]}" >> "$NPM_CONFIG_USERCONFIG" && \
		print_fn -i "Added this repo's npm defaults to $NPM_CONFIG_USERCONFIG (values further down win)"
}
