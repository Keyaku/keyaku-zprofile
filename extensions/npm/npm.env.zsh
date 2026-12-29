(( ${+commands[npm]} )) || return

# Set the npm user config envvar to the XDG specification
export NPM_CONFIG_USERCONFIG="${XDG_CONFIG_HOME}"/npm/.npmrc
[[ -d "${XDG_CONFIG_HOME}"/npm ]] || mkdir -p "${XDG_CONFIG_HOME}"/npm
[[ -f "$NPM_CONFIG_USERCONFIG" ]] || touch "$NPM_CONFIG_USERCONFIG"

# Callers without this environment go through conf/home/bin/xdg-home-wrap.sh
# (setup_xdg_home_wrap). Something ran npm past both: move what it wrote.
[[ -d "$HOME"/.npm && ! -L "$HOME"/.npm ]] && xdg-migrate -a "$HOME"/.npm "$XDG_CACHE_HOME"/npm
