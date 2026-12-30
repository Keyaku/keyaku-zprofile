##############################################################################
### Custom packages locations
###
### Any variable here should be set once at boot.
### If a new one is added, a reboot is in order.
###
### Variables that point to config files should be set here.
##############################################################################

# The user's own commands come first, in every shell: `ssh HOST CMD` runs a
# non-login one, and the wrappers in here only work when they're found first.
[[ -d "$HOME/.local/bin" ]] || mkdir -p "$HOME/.local/bin"
haspath "$HOME/.local/bin" || addpath 1 "$HOME/.local/bin"

# Source environment files from extensions
_zsh_source_dir ${ZDOTDIR}/extensions "extensions/*.env.zsh" '*/*.env.zsh' ':zprofile:extensions'
