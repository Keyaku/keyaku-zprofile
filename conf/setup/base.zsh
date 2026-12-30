# Packages, zsh itself, vendored repos, the password store, Termux, pacman and this repo's git hooks.
# Sourced by conf/first_init.zsh; not meant to run on its own.

# Sets reply to the base packages for this system
function base_pkgs {
	reply=(rsync patch git zsh wget curl vim fastfetch)
	if whatami Android; then
		reply+=(getconf mount-utils)
	elif whatami Arch && has_desktop; then
		reply+=(ttf-meslo-nerd flatpak plymouth power-profiles-daemon)
	fi
}

function plan_install_pkgs {
	local -a reply missing
	local manager
	manager=$(pkg-install --which 2>/dev/null) || { PLAN_SKIP="no supported package manager found"; return }
	base_pkgs
	missing=(${(f)"$(pkg-install --missing ${reply})"})
	(( ${#missing} )) || return 0
	[[ "$manager" == brew ]] || plan_needs_root || return 0
	PLAN=("Refresh and upgrade the whole system first" "Install with $manager: ${missing}")
	plan_image_default
}

# Installs system packages through pkg-install (lib/interactive/packages.zsh),
# which picks the package manager and skips what's already installed. The
# system is only refreshed and upgraded when something is actually missing.
function install_pkgs {
	local -a reply
	base_pkgs
	pkg-install -u -y ${reply}
}

# Sets REPLY to the system-wide zshenv: the existing one, else where this
# system's zsh keeps its files
function system_zshenv {
	local -a found=("$ROOT"/etc/zsh/zshenv(N) "$ROOT"/etc/zshenv(N))
	if (( ${#found} )); then
		REPLY=$found[1]
	elif [[ -d "$ROOT"/etc/zsh ]]; then
		REPLY="$ROOT"/etc/zsh/zshenv
	else
		REPLY="$ROOT"/etc/zshenv
	fi
}

function plan_setup_zsh {
	local REPLY
	system_zshenv
	sys_file_has "$ZDOTDIR/conf/etc/zsh/zshenv" "$REPLY" && return 0
	PLAN=("Set XDG_CONFIG_HOME, XDG_CACHE_HOME and ZDOTDIR in $REPLY, for every user: zsh then reads its files from ~/.local/config/zsh instead of ~")
	local -a own=("$HOME"/.{zshenv,zprofile,zshrc,zlogin,zlogout}(N))
	(( ${#own} )) && PLAN_NOTES+=("zsh won't read these anymore; move what you need from them into $ZDOTDIR/user: ${own}")
	plan_needs_root
}

# Sets up zsh system-wide to follow the XDG Base Directory Specification
function setup_zsh {
	local REPLY
	system_zshenv
	local -r zshenv=$REPLY
	sys_file_has "$ZDOTDIR/conf/etc/zsh/zshenv" "$zshenv" && return 0

	# Appended, so the distro's own lines stay and ours win
	{ [[ -s "$zshenv" ]] && print; cat "$ZDOTDIR/conf/etc/zsh/zshenv" } | as_root tee -a "$zshenv" >/dev/null || return 1
	NEEDS_RESTART=1
	print_fn -s "Added the zsh variables to $zshenv"
}

# Sets reply to the vendored repos that are also installed system-wide and that
# the user hasn't switched on or off yet
function system_submodules {
	local name REPLY
	reply=()
	for name in zsh-syntax-highlighting powerlevel10k; do
		zstyle -s ":zprofile:submodules:$name" enabled REPLY && continue
		_zsubmodule_system_path $name && reply+=($name)
	done
}

function plan_setup_submodules {
	local -a reply
	system_submodules
	(( ${#reply} )) && PLAN=("Choose between the system-wide and the vendored copy of: ${reply}")
}

# Offers to use distro-installed copies of zsh-syntax-highlighting and
# powerlevel10k instead of their vendored clones, recording each choice in
# $ZDOTDIR/user/settings.zsh.
function setup_submodules {
	local name choice
	local -a reply
	local -A sm_paths=(
		[zsh-syntax-highlighting]=vendor/plugins/zsh-syntax-highlighting
		[powerlevel10k]=vendor/themes/powerlevel10k
	)
	system_submodules
	for name in ${reply}; do
		_zsubmodule_system_path $name || continue
		choice=--on
		ask -B -d y "$name is installed system-wide ($REPLY). Use it instead of the vendored copy?" && choice=--off

		mkdir -p "$ZDOTDIR/user" && append_line "$ZDOTDIR/user/settings.zsh" "zsubmod $choice $name" || return 1
		zsubmod $choice $name
		if [[ "$choice" == --off ]]; then
			print_fn -s "Disabled the vendored $name in $ZDOTDIR/user/settings.zsh"
			print_fn -i "To free its disk space: rm -rf \"\$ZDOTDIR/$sm_paths[$name]\""
		else
			print_fn -i "Keeping the vendored $name (recorded in $ZDOTDIR/user/settings.zsh)"
		fi
	done
	return 0
}

function plan_setup_pass {
	command-has -a pass gpg || { PLAN_SKIP="pass or gpg isn't installed"; return }
	local -r store="${PASSWORD_STORE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/password-store}"
	[[ -f "$store/.gpg-id" ]] && return 0
	[[ -n "$(gpg --list-secret-keys --with-colons 2>/dev/null)" ]] \
		|| { PLAN_SKIP="no GPG secret key found (create one with 'gpg --full-generate-key')"; return }
	PLAN=("Initialize the password store at $store with one of your GPG keys")
}

# Initializes the password store with one of the user's existing GPG secret keys
# (key creation is left to the user: `gpg --full-generate-key`).
function setup_pass {
	local -r store="${PASSWORD_STORE_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/password-store}"
	if [[ -f "$store/.gpg-id" ]]; then
		print_fn -i "Password store already initialized at $store"
		return 0
	fi

	# Collect each secret key's fingerprint and first user ID from the colon
	# listing: `sec` opens a key, its first `fpr` is the primary fingerprint,
	# its first `uid` field 10 is the user ID.
	local -a fprs uids
	local line in_sec=0 want_fpr=0 want_uid=0
	local -a fields
	while IFS= read -r line; do
		fields=("${(@s.:.)line}")
		case $fields[1] in
		sec ) in_sec=1 want_fpr=1 want_uid=1 ;;
		ssb ) in_sec=0 ;;
		fpr ) (( in_sec && want_fpr )) && { fprs+=("$fields[10]"); want_fpr=0 } ;;
		uid ) (( in_sec && want_uid )) && { uids+=("$fields[10]"); want_uid=0 } ;;
		esac
	done < <(gpg --list-secret-keys --with-colons 2>/dev/null)

	if (( ! ${#fprs} )); then
		print_fn -w "No GPG secret key found; skipping password store setup (create one with 'gpg --full-generate-key')"
		return 0
	fi

	print_fn -i "Available GPG secret keys:"
	local -i i
	local -a choice_opts=()
	for (( i=1; i<=${#fprs}; i++ )); do
		printf '  %d) %s  %s\n' $i "$fprs[$i]" "$uids[$i]"
		choice_opts+=(-o $i)
	done

	ask -d s ${choice_opts} -o s \
		-p "Initialize the password store at $store with which key? (s to skip)" || return 1
	[[ "$REPLY" == s ]] && return 0

	pass init "$fprs[$REPLY]" || { print_fn -e "pass init failed"; return 1; }
	print_fn -s "Password store initialized with key $fprs[$REPLY]"
}

function plan_setup_termux {
	local -a reply
	[[ -L "$ROOT"/etc/termux/chosen_mirrors ]] || PLAN+=("Choose the package mirrors and upgrade the packages")
	[[ -d ~/storage ]] || PLAN+=("Ask Android for access to the shared storage (~/storage)")
	sys_dir_missing "$ZDOTDIR/conf/home/termux" "$HOME/.termux"
	if (( ! ${#reply} )); then
		return 0
	elif (( ${+commands[rsync]} )); then
		PLAN+=("Copy into ~/.termux, keeping any you have as .bak: ${reply}")
	else
		PLAN_NOTES+=("Copying ${reply} into ~/.termux needs rsync (see install_pkgs)")
		(( ${#PLAN} )) || PLAN_SKIP=$PLAN_NOTES
	fi
	return 0
}

# Sets up Termux
function setup_termux {
	# Setup pkg mirrors
	if [[ ! -L "$ROOT"/etc/termux/chosen_mirrors ]]; then
		termux-change-repo
		pkg upgrade -y
	fi

	# Setup Termux storage
	[[ -d ~/storage ]] || termux-setup-storage

	# Add .termux configuration and scripts
	local -a reply
	sys_dir_missing "$ZDOTDIR/conf/home/termux" "$HOME/.termux"
	(( ! ${#reply} || ! ${+commands[rsync]} )) || sys_install "$ZDOTDIR/conf/home/termux" "$HOME/.termux" ${reply} || return 1
	local -a boot_scripts=("$HOME"/.termux/boot/**/*.sh(-.N))
	(( ${#boot_scripts} )) && chmod ug+x ${boot_scripts}

	# TODO: Install rish and add it to path
	return 0
}

function plan_setup_pacman {
	(( ${+commands[pacman]} )) || { PLAN_SKIP="pacman isn't installed"; return }
	sys_file_has "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook && return 0
	local REPLY
	replaces_note /etc/pacman.d/hooks/zsh.hook
	PLAN=("/etc/pacman.d/hooks/zsh.hook: open shells find newly installed commands after each pacman transaction$REPLY")
	plan_needs_root || return 0
	plan_image_default
}

# Installs the pacman hook that works with this repo's pacman plugin
function setup_pacman {
	sys_file_has "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook && return 0
	$SUDO install -Dm644 --backup=simple --suffix=.bak "$ZDOTDIR/conf/etc/pacman/hooks/zsh.hook" /etc/pacman.d/hooks/zsh.hook \
		&& print_fn -s "Installed /etc/pacman.d/hooks/zsh.hook"
}

### Repo-local setup

function plan_setup_git_hooks {
	(( ${+commands[git]} )) || { PLAN_SKIP="git isn't installed"; return }
	[[ -d "$ZDOTDIR/.git" ]] || { PLAN_SKIP="$ZDOTDIR isn't a git clone"; return }

	local -r current=$(git -C "$ZDOTDIR" config --local --default '' core.hooksPath)
	[[ "$current" == "conf/hooks" ]] && return 0
	[[ -n "$current" ]] && { PLAN_SKIP="core.hooksPath is already set to '$current'"; return }

	# HTTPS clones are typically read-only mirrors where pushing (and thus the
	# hook) doesn't apply.
	local -r origin_url=$(git -C "$ZDOTDIR" config --local --default '' remote.origin.url)
	[[ "$origin_url" == (git@*|ssh://*) ]] || { PLAN_SKIP="only for clones you push from (over SSH)"; return }

	PLAN=("Set core.hooksPath=conf/hooks in this repo: commits check that lib/ and completions/ match")
}

# Points this repo's git hooksPath at conf/hooks so the pre-commit completion
# drift check runs on commits that touch lib/ or completions/.
function setup_git_hooks {
	git -C "$ZDOTDIR" config --local core.hooksPath conf/hooks \
		&& print_fn -s "Pre-commit hook enabled."
}
