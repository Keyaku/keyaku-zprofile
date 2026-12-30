(( ${+commands[dotnet]} )) || [[ -x "$XDG_DATA_HOME/dotnet/dotnet" ]] || return

# User installation, and what the CLI writes (in its .dotnet/)
local _dotnet_home="${XDG_DATA_HOME}/dotnet"

# ~/.dotnet is an installation by dotnet-install.sh, or just the CLI's own data
export DOTNET_CLI_HOME="$_dotnet_home"
if [[ -x "$HOME"/.dotnet/dotnet ]]; then
	xdg-migrate -a "$HOME"/.dotnet "$_dotnet_home"
	# The CLI looks for its global tools a level lower than they were
	if [[ -d "$_dotnet_home"/tools && ! -e "$_dotnet_home"/.dotnet/tools ]]; then
		mkdir -p "$_dotnet_home"/.dotnet && mv "$_dotnet_home"/tools "$_dotnet_home"/.dotnet/tools
	fi
elif [[ -d "$HOME"/.dotnet ]]; then
	xdg-migrate -e DOTNET_CLI_HOME "$HOME"/.dotnet "$_dotnet_home"/.dotnet
fi

# Whatever put ~/.dotnet in the path doesn't know that it moved
if [[ -x "$_dotnet_home"/dotnet && ! -x "${commands[dotnet]}" ]]; then
	addpath "$_dotnet_home"
fi

# Set DOTNET_ROOT if it's not already set. A system installation needs none, and
# breaks with one that has no runtime in it.
if (( ! ${+DOTNET_ROOT} )); then
	# Use Homebrew's .NET installation
	if (( ${+HOMEBREW_PREFIX} )) && [[ -d "$HOMEBREW_CELLAR/dotnet" ]]; then
		export DOTNET_ROOT="${HOMEBREW_PREFIX}/opt/dotnet/libexec"
	# Use user installation
	elif [[ -x "$_dotnet_home"/dotnet ]]; then
		export DOTNET_ROOT="$_dotnet_home"
	fi
fi

export DOTNET_INSTALL_DIR="$_dotnet_home"
addpath "$_dotnet_home"/.dotnet/tools
export DOTNET_CLI_TELEMETRY_OPTOUT=true
export NUGET_PACKAGES="${XDG_CACHE_HOME}/NuGetPackages"
