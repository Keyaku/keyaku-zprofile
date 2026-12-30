# ssh extension

A rewrite of Oh My Zsh's ssh plugin, adapted to keep `.ssh` in `$SSH_HOME` (`$XDG_CONFIG_HOME/ssh`). It also offers the hosts in `config` and `config.d/*.conf` as completions.

## Functions

- `ssh_rmhkey HOST`: remove the known host key(s) of a host, named as for `ssh`.
- `ssh_load_key KEY`: load an SSH key into the agent; `KEY` is a path under `$SSH_HOME`.
- `ssh_unload_key KEY`: remove an SSH key from the agent.
