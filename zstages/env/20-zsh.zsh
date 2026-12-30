#######################################
### zsh profile
#######################################

export ZDOTDIR="$XDG_CONFIG_HOME/zsh"
export ZSH_CUSTOM="$ZDOTDIR/custom"

export ZSH_CACHE_HOME="$XDG_CACHE_HOME/zsh"
[[ -d "$ZSH_CACHE_HOME" ]] || mkdir -p "$ZSH_CACHE_HOME"
export ZSH_CACHE_DIR="$ZSH_CACHE_HOME" # compatibility variable
export ZSH_COMPDUMP="$ZSH_CACHE_HOME/zcompdump-${SHORT_HOST}-${ZSH_VERSION}"

# Not exported (+x also undoes an inherited export): bash would take it for its
# own history file, cut it to 500 lines and append to it.
typeset -g +x HISTFILE="$ZSH_CACHE_HOME/zsh_history"
export HISTCONTROL=ignoredups:erasedups
