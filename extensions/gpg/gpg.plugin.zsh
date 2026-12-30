(( ${+commands[gpg]} || ${+commands[gpgconf]} )) || return

# Fix permissions of gpg homedir
function gpg-fix-perms {
	local homedir=${1:-${GNUPGHOME:-$HOME/.gnupg}}
	if [[ ! -d "$homedir" ]]; then
		print_fn -e "Unable to fix permissions due to invalid path: '$homedir'"
		return 1
	fi
	local -a files=("$homedir"/**/*(D.N)) dirs=("$homedir"/**/(D/N))
	(( ! ${#files} )) || chmod 600 -- $files
	chmod 700 -- "$homedir" $dirs
}
