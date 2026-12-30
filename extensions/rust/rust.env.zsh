# rustup puts cargo in $CARGO_HOME/bin, which is only in PATH once this file adds it
(( ${+commands[rustc]} || ${+commands[rustup]} || ${+commands[cargo]} )) \
	|| [[ -d "$HOME"/.cargo || -d "$XDG_DATA_HOME"/cargo ]] || return

export CARGO_HOME="$XDG_DATA_HOME"/cargo
[[ -d "$HOME"/.cargo ]] && xdg-migrate -e CARGO_HOME "$HOME"/.cargo "$CARGO_HOME"
addpath "${CARGO_HOME:-$HOME/.cargo}"/bin

export RUSTUP_HOME="$XDG_DATA_HOME"/rustup
[[ -d "$HOME"/.rustup ]] && xdg-migrate -e RUSTUP_HOME "$HOME"/.rustup "$RUSTUP_HOME"
