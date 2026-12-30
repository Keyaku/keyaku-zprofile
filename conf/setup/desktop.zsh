# PulseAudio, Flatpak and desktop extras.
# Sourced by conf/first_init.zsh; not meant to run on its own.

function plan_setup_pulse {
	(( ${+commands[pulseaudio]} || ${+commands[pactl]} )) || { PLAN_SKIP="PulseAudio's tools aren't installed"; return }
	local -r conf="$XDG_CONFIG_HOME/pulse/client.conf"
	[[ -f "$conf" ]] && \grep -Eq '^[[:space:]]*cookie-file[[:space:]]*=' "$conf" && return 0
	PLAN=("Set cookie-file to $XDG_CONFIG_HOME/pulse/cookie in $conf")
}

# Points PulseAudio clients at the XDG cookie path (PULSE_COOKIE from the
# pulseaudio extension) through the per-user client.conf, for clients that start
# without the session environment. Per-user because the path is this user's.
function setup_pulse {
	local -r conf="$XDG_CONFIG_HOME/pulse/client.conf"
	local -r cookie="$XDG_CONFIG_HOME/pulse/cookie"
	[[ -f "$conf" ]] && \grep -Eq '^[[:space:]]*cookie-file[[:space:]]*=' "$conf" && return 0
	mkdir -p "${conf:h}" && append_line "$conf" "cookie-file = $cookie" || return 1
	print_fn -s "PulseAudio clients now read their cookie from $cookie"
}

# Base Flatpak apps, all graphical
typeset -ra FLATPAK_APPS=(com.github.tchx84.Flatseal io.missioncenter.MissionCenter)

# True when the system-wide flathub remote can go: nothing was installed from it,
# and the system doesn't come with it on purpose
function system_flathub_unused {
	is_steamos && return 1
	flatpak remotes --system --columns=name 2>/dev/null | \grep -qx flathub || return 1
	! flatpak list --system --all --columns=origin 2>/dev/null | \grep -qx flathub
}

function plan_setup_flatpak {
	command-has flatpak || { PLAN_SKIP="Flatpak isn't installed"; return }
	has_desktop || { PLAN_SKIP="no desktop environment installed"; return }
	flatpak remotes --user --columns=name 2>/dev/null | \grep -qx flathub || PLAN+=("Add the flathub remote for your user")
	local app
	for app in ${FLATPAK_APPS}; do
		flatpak info "$app" &>/dev/null || PLAN+=("Install $app for your user")
	done
	return 0
}

# Sets up the per-user Flatpak remote and base apps
function setup_flatpak {
	flatpak --user remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || return 1
	local app
	local -a missing=()
	for app in ${FLATPAK_APPS}; do
		flatpak info "$app" &>/dev/null || missing+=($app)
	done
	(( ${#missing} )) || return 0
	flatpak --user --noninteractive -y install flathub ${missing}
}

function plan_remove_system_flathub {
	command-has flatpak || { PLAN_SKIP="Flatpak isn't installed"; return }
	system_flathub_unused || return 0
	flatpak remotes --user --columns=name 2>/dev/null | \grep -qx flathub \
		|| { PLAN_SKIP="it's your only flathub remote (see setup_flatpak)"; return }
	PLAN=("Remove the system-wide flathub remote, which no installed app uses, so apps install for your user only")
	# Distros other than Arch may ship it for their app store
	whatami Arch || PLAN_DEFAULT=n
	plan_needs_root
}

function remove_system_flathub {
	system_flathub_unused || return 0
	$SUDO flatpak --system remote-delete flathub \
		&& print_fn -i "Removed the system-wide flathub remote (undo with: sudo flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo)"
}

# Sets reply to the extra packages for the installed desktop environment
function de_pkgs {
	reply=()
	has_kde && reply+=(kdeconnect)
	# TODO: Add other DEs
	return 0
}

function plan_setup_de {
	has_desktop || { PLAN_SKIP="no desktop environment installed"; return }
	local -a reply missing
	de_pkgs
	(( ${#reply} )) || { PLAN_SKIP="nothing to add for this desktop environment"; return }
	pkg-install --which &>/dev/null || { PLAN_SKIP="no supported package manager found"; return }
	missing=(${(f)"$(pkg-install --missing ${reply})"})
	(( ${#missing} )) || return 0
	plan_needs_root || return 0
	PLAN=("Install: ${missing}")
	plan_image_default
}

# Sets up DE (Desktop Environment)
function setup_de {
	local -a reply
	de_pkgs
	(( ${#reply} )) || return 0
	pkg-install -y ${reply}
	# FIXME: Set Monospace font to the installed Meslo Nerd font
	#qt6ct -set monospace_font "MesloLGS Nerd Font Mono"
}
