# Bootstrap for bin/ scripts under conf/home/bin/.
#
# Not auto-loaded by any zstage. Scripts source this explicitly after their $0
# plugin-standard dance has set THIS / THIS_NAME, to pull in the same lib/core
# and lib/interactive helpers (print_fn, command-has, ask, ...) that an
# interactive shell has.
#
# Doesn't need .zshenv: scripts that run as root use `zsh -f` and only set ZDOTDIR.

() {
	local lib
	for lib in "${ZDOTDIR}"/lib/{core,interactive}/*.zsh(N.); do source "$lib"; done
}

# The scripts call jaq, which some distros don't package (e.g. Debian 13); jq takes
# the same filters and options for everything they use.
if (( ! ${+commands[jaq]} && ${+commands[jq]} )); then
	function jaq { command jq "$@" }
fi

zmodload zsh/datetime

function now {
	# strftime's `%z` emits `+0100`; splice to ISO-8601 `+01:00` to match `date -Iseconds`.
	local s
	strftime -s s '%FT%T%z' $EPOCHSECONDS
	print -- "${s[1,-3]}:${s[-2,-1]}"
}

# file_replace FILE < data → replace FILE in one step (temp file beside it, then a
# rename), readable by its owner only. Follows a symlinked FILE. Empty input is an
# error and leaves FILE as it was, so a failed producer can't wipe it.
function file_replace {
	local target="${1:A}" tmp
	[[ -d "${target:h}" ]] || mkdir -p "${target:h}" || return 1
	tmp="$(mktemp "${target:h}/.${target:t}.XXXXXX")" || return 1
	cat > "$tmp" && [[ -s "$tmp" ]] && mv -f "$tmp" "$target" && return 0
	rm -f "$tmp"
	return 1
}
