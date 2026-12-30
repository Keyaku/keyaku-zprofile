(( ${+commands[git]} )) || return

# Set sshCommand if not set in gitconfig. Reading the global config files
# directly skips a `git config` fork on every shell once the key is there.
# `ssh -F` fails outright when its file is missing, so only point git at a config
# that exists, and drop the setting when that file is gone.
() {
	local -r ssh_config="${SSH_HOME:-$HOME/.ssh}/config"
	local -r xdg_gitconfig="${XDG_CONFIG_HOME:-$HOME/.config}/git/config"
	local f contents
	for f in "$xdg_gitconfig" "$HOME/.gitconfig"; do
		[[ -f "$f" ]] || continue
		contents="$(<$f)"
		[[ "${(L)contents}" == *sshcommand*=*ssh* ]] || continue
		if [[ ! -f "$ssh_config" && "$contents" == *"ssh -F $ssh_config"* ]]; then
			git config --file "$f" --unset core.sshCommand \
				&& print_fn -i "Removed core.sshCommand from $f: it points to $ssh_config, which doesn't exist (set again once it does)"
		fi
		return
	done
	[[ -f "$ssh_config" ]] || return

	# Set in an included file, or to something other than ssh: the user's choice
	[[ -z "$(git config --global --includes --get core.sshCommand)" ]] || return
	# git only writes to the XDG file if it exists; otherwise it creates ~/.gitconfig
	[[ -e "$HOME/.gitconfig" || -e "$xdg_gitconfig" ]] \
		|| { mkdir -p "${xdg_gitconfig:h}" && : > "$xdg_gitconfig" }
	git config --global core.sshCommand "ssh -F $ssh_config" \
		&& print_fn -i "Set git's core.sshCommand to use $ssh_config (undo: git config --global --unset core.sshCommand, and zext --off git)"
}
