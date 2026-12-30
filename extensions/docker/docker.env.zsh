# Container stack root, whichever engine is installed
if [[ -z $DOCKER_HOME ]]; then
	local d
	for d in /usr/local/docker $XDG_DATA_HOME/docker; do
		[[ -d $d ]] && { export DOCKER_HOME=$d; break }
	done
fi

(( $+commands[docker] && ! $+commands[podman] )) || return

### Non-root operations
if (( 1000 <= $UID )); then
	### Current non-root docker user
	export DOCKER_USER="${UID}:${GID}"
fi

# Set config directory, regardless of context
[[ -d "${XDG_CONFIG_HOME}/docker" ]] || mkdir -p "${XDG_CONFIG_HOME}/docker"
export DOCKER_CONFIG="${XDG_CONFIG_HOME}/docker"
