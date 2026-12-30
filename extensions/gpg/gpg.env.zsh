(( ${+commands[gpg]} || ${+commands[gpgconf]} )) || return

export GNUPGHOME="${XDG_DATA_HOME:-$HOME/.local/share}"/gnupg
# Existing keys move along the first time; until then gpg keeps using ~/.gnupg
if [[ -d "$HOME"/.gnupg && ! -L "$HOME"/.gnupg && ! -e "$GNUPGHOME" ]]; then
	xdg-migrate -e GNUPGHOME "$HOME"/.gnupg "$GNUPGHOME"
	(( ${+GNUPGHOME} )) || return 0
fi
# gpg warns about a home that others can read
[[ -d "$GNUPGHOME" ]] || mkdir -p -m 700 "$GNUPGHOME"
