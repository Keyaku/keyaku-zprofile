# ============================================================================
# Automatic updates of this repo and the vendored ones
# ============================================================================
# See lib/interactive/zupdate.zsh. Runs before 10-setup.zsh, since powerlevel10k's
# instant prompt allows no output or questions after it. Only for shells someone
# is using: not `zsh -i -c CMD`, which IDEs run to read the environment.

[[ -t 0 && -t 1 && -z "$ZSH_EXECUTION_STRING" && -z "$ZSH_PROFILE_BENCHMARK" ]] && _zautoupdate
