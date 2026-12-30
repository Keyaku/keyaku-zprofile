# The least-privilege user for Claude Code.
# Sourced by conf/first_init.zsh; not meant to run on its own.

readonly CLAUDE_PROVISIONER="$ZDOTDIR/conf/tools/claude-sandbox.zsh"

function plan_setup_claude {
	command-has docker || { PLAN_SKIP="Docker isn't installed"; return }
	[[ -x "$CLAUDE_PROVISIONER" ]] || { PLAN_SKIP="$CLAUDE_PROVISIONER is missing"; return }
	# The user comes first and the tools last, so a run that broke off isn't done
	if id claude &>/dev/null && [[ -x /usr/local/bin/claude-run && -x /usr/local/bin/dctl && -x /usr/local/bin/claude-ctx ]] \
		&& { ! can_sudo || sudo -n test -f /etc/sudoers.d/10-claude-run -a -f /etc/sudoers.d/99-claude }; then
		# Set up, but maybe by an older version of the provisioner
		recorded_installed claude-sandbox "$CLAUDE_PROVISIONER" && return 0
		plan_needs_root || return 0
		PLAN=("Refresh the tools and sudo rules of the user 'claude' from this version of the repo (they were installed by another one, or outside this script)")
		PLAN_DEFAULT=n
		return 0
	fi
	plan_needs_root || return 0
	PLAN=(
		"Create the system user 'claude' (groups adm and systemd-journal), which can read the logs, and read and write the Docker project you name through its group"
		"Install claude-run, dctl (limited Docker control) and claude-ctx in /usr/local/bin"
		"Let your account run claude-run as 'claude' without a password (/etc/sudoers.d/10-claude-run)"
		"Let 'claude' run these as root without a password (/etc/sudoers.d/99-claude): dctl (which also runs compose on that project's stacks), docker start/stop/restart on any container, and commands that only read the state of Docker, systemd, the logs, the firewall and the disks"
	)
	PLAN_NOTES=("Whoever controls 'claude' can change that project's stacks and start them with dctl, which can amount to root on this machine")
	PLAN_DEFAULT=n
}

# Provisions the least-privilege `claude` automation user for Claude Code: its
# restricted sudo policy, the dctl Docker-control wrapper and the SessionStart
# profile hook. The provisioner is a once-per-host one-shot (it creates a user);
# naming this step re-runs it, which refreshes the policy.
function setup_claude {
	"$CLAUDE_PROVISIONER" || { print_fn -w "claude-sandbox provisioning failed"; return 1; }
	record_installed claude-sandbox "$CLAUDE_PROVISIONER"
	print_fn -s "claude automation user provisioned."
}
