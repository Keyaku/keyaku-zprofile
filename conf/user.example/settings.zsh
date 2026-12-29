##############################################################################
# Personal settings for this ZDOTDIR
#
# Copy to $ZDOTDIR/user/settings.zsh. It's sourced by .zshenv right after
# lib/core, before any stage, so it affects every kind of shell. Keep it to
# settings: no output, no slow commands.
##############################################################################

# Extensions (directories under $ZDOTDIR/extensions). All load by default.
# Run `zext` at the prompt to list them and their state.
# zext --off docker vscode
# Or load only a chosen few (a name always wins over '*'):
# zext --off '*' --on git ssh ssh-agent gpg pass

# Vendored repos (conf/vendor.tsv): ohmyzsh, powerlevel10k, zsh-syntax-highlighting.
# A disabled one is neither fetched by `zupdate --submodules` nor loaded.
# - powerlevel10k or zsh-syntax-highlighting off: a distro-installed copy is used
#   if present; otherwise the prompt falls back to robbyrussell (or the theme
#   set below) and there's no highlighting.
# - To skip powerlevel10k even with a distro copy installed, pick another theme:
# ZSH_THEME=robbyrussell
# - ohmyzsh off: plain zsh plus compinit; only plugins under custom/plugins
#   load, and the only ZSH_THEME honoured is powerlevel10k (else zsh's prompt).
# zsubmod --off powerlevel10k

# Automatic updates. The values shown are the defaults.
# When to update:
#   background  after the first prompt, without holding up the shell; the next
#               shell starts with the update in place
#   foreground  before the shell loads, which waits for the network, 5 seconds
#               at most; after a failure it retries in the background
#   prompt      look in the background, and ask when a later shell starts
#   reminder    look in the background, and only say there are updates
#   disabled    never; run `zupdate` yourself
# zstyle ':zprofile:update:auto' mode background
# What to update: all, or any of repo (this environment), submodules (all the
# vendored repos) and a vendored repo's name, e.g. `targets repo ohmyzsh`:
# zstyle ':zprofile:update:auto' targets all
# Days between checks; 0 checks in every new shell:
# zstyle ':zprofile:update:auto' frequency 1
# What to print about it, for every repo alike:
#   silent   nothing, not even problems (git's logs stay in $ZSH_CACHE_HOME/autoupdate/)
#   summary  a line for each repo updated, and problems
#   full     also what changed in each
# zstyle ':zprofile:update:auto' output summary
# The same for `zupdate` run by hand (its -v and -q go up and down from here;
# problems always show). Use ':zprofile:update:*' to set both at once.
# zstyle ':zprofile:update:manual' output summary
