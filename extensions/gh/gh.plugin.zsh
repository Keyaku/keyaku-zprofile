(( ${+commands[gh]} && ${+commands[gpg]} )) || return

# Keep gh's token GPG-encrypted instead of in plaintext.
# Without a system keyring (e.g. Termux, headless boxes) gh stores its token in
# plaintext in hosts.yml. `gh-login-gpg` logs in through a throwaway config dir and
# stores the token encrypted; the `gh` function below then decrypts it per call and
# hands it over via GH_TOKEN, so gh never writes it to disk. Opt-in: with no token
# file, `gh` behaves exactly as usual. github.com only (GH_TOKEN doesn't cover GHES).
#
# Recipient key: zstyle ':zprofile:gh' gpg-recipient KEYID, else git's user.signingkey.
typeset -g ZSH_GH_TOKEN_FILE="${XDG_DATA_HOME:-$HOME/.local/share}/gh/token.gpg"

function gh {
	if [[ -n "$GH_TOKEN" || -n "$GITHUB_TOKEN" || ! -r "$ZSH_GH_TOKEN_FILE" ]]; then
		command gh "$@"
		return
	fi

	# On a terminal pinentry may prompt; otherwise rely on the agent's cached passphrase.
	local -a batch
	[[ -t 0 && -t 2 ]] || batch=(--batch)

	local token
	if ! token=$(gpg --quiet $batch --decrypt "$ZSH_GH_TOKEN_FILE" 2>/dev/null) || [[ -z "$token" ]]; then
		print_fn -e "gh: could not decrypt $ZSH_GH_TOKEN_FILE (GPG key locked?). Unlock with: gpg -d ${(q)ZSH_GH_TOKEN_FILE} >/dev/null"
		return 1
	fi

	GH_TOKEN=$token command gh "$@"
}

function gh-login-gpg {
	local -a usage=(
		"Usage: $0 [-r KEYID] [-- GH_AUTH_LOGIN_ARGS...]"
		"Log in to github.com and store gh's token GPG-encrypted in ${ZSH_GH_TOKEN_FILE/#$HOME/~}."
		"  -r KEYID  GPG recipient (default: zstyle ':zprofile:gh' gpg-recipient, else git user.signingkey)"
		"  -h        Show this help"
	)
	local -a o_help o_recipient
	zparseopts -D -F -K -- h=o_help r:=o_recipient || { >&2 print -l $usage; return 1 }
	if (( $#o_help )); then
		>&2 print -l $usage
		return 0
	fi
	[[ "$1" == "--" ]] && shift

	local recipient=${o_recipient[-1]}
	[[ -n "$recipient" ]] || zstyle -s ':zprofile:gh' gpg-recipient recipient
	[[ -n "$recipient" ]] || recipient=$(git config --global --get user.signingkey 2>/dev/null)
	if [[ -z "$recipient" ]]; then
		print_fn -e "No GPG recipient: pass -r KEYID or set zstyle ':zprofile:gh' gpg-recipient KEYID"
		return 1
	fi

	# Subshell: umask, temp dir and its cleanup stay local.
	(
		umask 077
		local tmp
		tmp=$(mktemp -d "${TMPDIR:-/tmp}/gh-login.XXXXXX") || exit 1
		trap 'find "$tmp" -type f -exec shred -u {} + 2>/dev/null; rm -rf "$tmp"' EXIT
		# Leave through the EXIT trap instead of carrying on without the directory
		trap 'exit 130' INT
		trap 'exit 143' TERM

		GH_TOKEN= GITHUB_TOKEN= GH_CONFIG_DIR=$tmp command gh auth login \
			--hostname github.com --insecure-storage --skip-ssh-key "$@" || exit 1

		mkdir -p "${ZSH_GH_TOKEN_FILE:h}"
		# Checked first: gpg would happily encrypt nothing over a good token
		local token
		token=$(GH_TOKEN= GITHUB_TOKEN= GH_CONFIG_DIR=$tmp command gh auth token --hostname github.com) \
			&& [[ -n "$token" ]] || exit 1
		print -r -- "$token" |
			gpg --quiet --batch --yes --trust-model always --encrypt --recipient "$recipient" \
				--output "$ZSH_GH_TOKEN_FILE.new" || { rm -f "$ZSH_GH_TOKEN_FILE.new"; exit 1 }
		mv -f "$ZSH_GH_TOKEN_FILE.new" "$ZSH_GH_TOKEN_FILE"
	) || { print_fn -e "gh login failed; nothing stored"; return 1 }

	print_fn -s "Token stored encrypted in ${ZSH_GH_TOKEN_FILE/#$HOME/~} (temporary plaintext copy shredded)"
}
