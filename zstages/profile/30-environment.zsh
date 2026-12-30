##############################################################################
### Custom packages locations
###
### Any variable here should be set once at boot.
### If a new one is added, a user re-login is in order.
###
### Variables that point to config files should be set here.
##############################################################################

# Some systems' /etc/profile sets PATH anew, and macOS's /etc/zprofile (path_helper) puts the system directories first again
if whatami macOS || (( ! ${path[(Ie)$HOME/.local/bin]} )); then
	path=("$HOME/.local/bin" ${path:#$HOME/.local/bin})
fi

# Source profile files from extensions
_zsh_source_dir ${ZDOTDIR}/extensions "extensions/*.profile.zsh" '*/*.profile.zsh' ':zprofile:extensions'
