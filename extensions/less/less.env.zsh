# Less (is more)
(( ${+commands[less]} )) || return

export LESSHISTFILE="${XDG_CACHE_HOME}/less/history"
# less doesn't create the directory, and then silently keeps no history
[[ -d "${LESSHISTFILE:h}" ]] || mkdir -p "${LESSHISTFILE:h}"
export LESS='-x4 -R'
