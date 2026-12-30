##############################################################################
### Setting Distro-specific profiles
###
### Anything PATH, fpath or related should be added or modified here.
##############################################################################

if whatami Debian; then
	# Debian uses ridiculous tricks to set PATH, PS1 and BASH, and loading /etc/profile.d.
	# We can't have that, so I'll just use the tools from this environment to set things up.
	addpath /usr/local/sbin /usr/local/bin /usr/sbin
	# They're written for sh: as zsh code, a glob without matches ends the script
	# and unquoted variables don't split into words.
	local profile_file
	for profile_file in /etc/profile.d/*.sh(N.); do
		emulate sh -c '_zsh_source_file "$profile_file" profile.d'
	done
	unset profile_file

	# Replicate Arch's /etc/profile.d/flatpak-bindir.sh, missing in Debian
	if [[ ! -f /etc/profile.d/flatpak-bindir.sh ]]; then
		addpath "$XDG_DATA_HOME/flatpak/exports/bin" /var/lib/flatpak/exports/bin
	fi

	# Avoid Debian's compinit at /etc/zsh/zshrc
	skip_global_compinit=1
fi
