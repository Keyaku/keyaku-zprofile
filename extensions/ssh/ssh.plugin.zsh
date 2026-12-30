(( ${+commands[ssh]} )) || return

############################################################
# Take all host sections in config (and config.d/*) and offer them for
# completion as hosts (e.g. for ssh, rsync, scp and the like)
# Filter out wildcard host sections.
local -a _ssh_confs=("${SSH_HOME:-$HOME/.ssh}/config"{,.d/*.conf}(N))
if (( ${#_ssh_confs} )); then
	# Pure-zsh parse of `Host` lines — avoids a grep|awk|sort|grep fork chain on
	# every interactive shell. Collect every non-wildcard host pattern.
	local -aU _ssh_hosts=()
	local _conf _line w
	local -a _words
	for _conf in $_ssh_confs; do
		while IFS= read -r _line; do
			_words=(${(z)_line})
			[[ "${(L)_words[1]}" == host ]] || continue
			for w in ${_words[2,-1]}; do
				[[ "$w" == *[*?!]* ]] || _ssh_hosts+="$w"
			done
		done < $_conf
	done
	(( ${#_ssh_hosts} )) && zstyle ':completion:*:hosts' hosts $_ssh_hosts
fi

############################################################
# Remove the known host key(s) of a host, named as for `ssh`
function ssh_rmhkey {
	check_argc $# 1 1 || return
	# Let ssh resolve it: HostName, Port and the known_hosts file(s) can come from any
	# of its configuration files
	local key val name port
	local -a files
	while read -r key val; do
		case $key in
		hostname )           name=${name:-$val} ;;
		hostkeyalias )       name=$val ;;
		port )               port=$val ;;
		userknownhostsfile ) files=(${=val}) ;;
		esac
	done < <(ssh -G -- "$1")
	if [[ -z "$name" ]]; then
		print_fn -e "ssh can't resolve '$1'"
		return 1
	fi
	files=(${^${files/#\~\//$HOME/}}(N.))
	if (( ! ${#files} )); then
		print_fn -w "No known_hosts file for '$1'"
		return 1
	fi

	local file
	for file in $files; do
		# Another port is part of the name, unless HostKeyAlias replaces both
		ssh-keygen -R "$name" -f "$file"
		[[ "${port:-22}" == 22 ]] || ssh-keygen -R "[$name]:$port" -f "$file"
	done
}
zdefer compinit compdef _hosts ssh_rmhkey

# Whether the key in FILE is in the agent. Compares fingerprints only, since the
# comments can differ; fails with 2 when FILE isn't a key.
function _ssh_key_loaded {
	local -a sig
	sig=(${="$(ssh-keygen -l -f "$1")"}) && (( ${#sig} >= 2 )) || return 2
	ssh-add -l 2>/dev/null | grep -Fq -- " ${sig[2]} "
}

############################################################
# Load SSH key into agent (KEY is a path under $SSH_HOME)
function ssh_load_key {
	check_argc $# 1 1 || return
	local -r keyfile="${SSH_HOME:-$HOME/.ssh}/$1"
	_ssh_key_loaded "$keyfile"
	case $? in
	1 ) ssh-add "$keyfile" ;;
	2 ) return 1 ;;
	esac
}

############################################################
# Remove SSH key from agent (KEY is a path under $SSH_HOME)
function ssh_unload_key {
	check_argc $# 1 1 || return
	local -r keyfile="${SSH_HOME:-$HOME/.ssh}/$1"
	_ssh_key_loaded "$keyfile"
	case $? in
	0 ) ssh-add -d "$keyfile" ;;
	2 ) return 1 ;;
	esac
}
