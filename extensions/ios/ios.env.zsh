# iOS device tooling (see extensions/android for the Android counterpart)

(( ${+commands[pymobiledevice3]} )) || return

# pymobiledevice3 hardcodes ~/.pymobiledevice3 (pairing records, downloaded
# developer disk images) with no env override. conf/home/bin/xdg-home-wrap.sh runs
# it with HOME=$XDG_DATA_HOME/pymobiledevice3 (setup_xdg_home_wrap links it into
# ~/.local/bin); the pyvenv precedes ~/.local/bin in PATH, so alias it here.
[[ -x "$HOME"/.local/bin/pymobiledevice3 ]] && alias pymobiledevice3="$HOME/.local/bin/pymobiledevice3"
# Something ran it unwrapped: move what it wrote to where the wrapper looks.
if [[ -d "$HOME"/.pymobiledevice3 && ! -L "$HOME"/.pymobiledevice3 ]]; then
	xdg-migrate -a "$HOME"/.pymobiledevice3 "$XDG_DATA_HOME"/pymobiledevice3/.pymobiledevice3
fi
