(( ${+commands[perf]} )) || return

# perf keeps its build-id cache in ~/.debug unless its config names another place.
# (PERF_BUILDID_DIR doesn't: perf only sets it for its own helpers.) The config
# expands neither ~ nor variables, so it is written here with the full path.
export PERF_CONFIG="$XDG_CONFIG_HOME"/perf/config
if [[ ! -e "$PERF_CONFIG" ]]; then
	[[ -d "${PERF_CONFIG:h}" ]] || mkdir -p "${PERF_CONFIG:h}"
	print -r -- $'[buildid]\n\tdir = '"$XDG_CACHE_HOME"/perf/debug > "$PERF_CONFIG"
fi
[[ -d "$HOME"/.debug && ! -L "$HOME"/.debug ]] && xdg-migrate -a "$HOME"/.debug "$XDG_CACHE_HOME"/perf/debug
