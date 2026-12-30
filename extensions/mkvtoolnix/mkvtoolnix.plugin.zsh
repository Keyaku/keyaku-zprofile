(( ${+commands[org.bunkus.mkvtoolnix-gui]} )) || return

# Alias the mkv- commands from the Flatpak package
local _mkvcmd
for _mkvcmd in mkvextract mkvinfo mkvmerge mkvpropedit mkvtoolnix; do
	alias ${_mkvcmd}="flatpak run --command=${_mkvcmd} org.bunkus.mkvtoolnix-gui"
done
