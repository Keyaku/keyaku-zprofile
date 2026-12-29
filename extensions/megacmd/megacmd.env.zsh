(( ${+commands[mega-cmd]} )) || return

# MEGAcmd honors nothing but $HOME for its state dir (upstream megacmd#966), so
# conf/home/bin/xdg-home-wrap.sh runs it with HOME=$XDG_DATA_HOME/megaCmd
# (setup_xdg_home_wrap links it into ~/.local/bin). Something ran it unwrapped:
# move what it wrote, unless the server is live and has its databases open.
if [[ -d "$HOME"/.megaCmd && ! -L "$HOME"/.megaCmd ]] && ! pgrep -x mega-cmd-server &>/dev/null; then
	xdg-migrate -a "$HOME"/.megaCmd "$XDG_DATA_HOME"/megaCmd/.megaCmd
fi
