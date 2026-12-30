# `caddy` may be a wrapper for a container, made by extensions/docker, which then
# sources this file again
(( ${+commands[caddy]} || ${+functions[caddy]} )) || return

local _caddyfile
if [[ "${functions[caddy]}" == *(docker|podman)* ]]; then
	_caddyfile="/etc/caddy/Caddyfile"
else
	_caddyfile="${CADDYFILE:-/etc/caddy/Caddyfile}"
fi

alias caddy-reload="caddy reload --config ${_caddyfile}"
alias caddy-fmt="caddy fmt --overwrite ${_caddyfile}"
