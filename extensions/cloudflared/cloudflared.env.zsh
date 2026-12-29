(( ${+commands[cloudflared]} )) || return

# cloudflared hardcodes ~/.cloudflared (Access tokens) with no env override.
# conf/home/bin/xdg-home-wrap.sh runs it with HOME=$XDG_DATA_HOME/cloudflared
# (setup_xdg_home_wrap links it into ~/.local/bin). Something ran it unwrapped:
# move what it wrote.
[[ -d "$HOME"/.cloudflared && ! -L "$HOME"/.cloudflared ]] &&
	xdg-migrate -a "$HOME"/.cloudflared "$XDG_DATA_HOME"/cloudflared/.cloudflared
