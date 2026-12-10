(( ${+commands[ollama]} )) || return

# The ollama CLI hardcodes ~/.ollama (key pair, config.json, history); the server
# unit uses its own HOME. conf/home/bin/xdg-home-wrap.sh runs the CLI with
# HOME=$XDG_DATA_HOME/ollama (setup_xdg_home_wrap links it into ~/.local/bin).
# Something ran it unwrapped: move what it wrote to where the wrapper looks.
if [[ -d "$HOME"/.ollama && ! -L "$HOME"/.ollama ]]; then
	xdg-migrate -a "$HOME"/.ollama "$XDG_DATA_HOME"/ollama/.ollama
fi
