# Keyaku's ZDOTDIR configuration

A whole set of profile and utilities to improve my daily use of zsh.

## Description

**NOTE**: This is an environment for **zsh** _only_. **Do _not_ attempt** to use this with `bash`, `fish` or any other shell.

### Summary

This is a comprehensive list of profile files, loaded at boot, login or interactive shell, filled with auxiliary functions and lifesavers.
Currently, it's not meant to replace anyone's current profile configuration, although it is going to be the case as soon as I make it flexible to anybody who wishes to make use of the myriad of functions I wrote.
If any of the functions I introduce is already reproducible via some POSIX shell or zsh substitution, sometimes even more elegantly or better in performance,
it's very likely that I am not aware of it, or haven't yet updated the function to reflect that.

I'm always willing to learn new tricks; I just haven't researched them all.

### Scope

The intent is to have a zsh session equipped with all sorts of functions, aliases and environment variables to:
- Have lifesavers to be used via command line, and/or to avoid boilerplate in scripts. 
- Prepare the appropriate environment for each installed program (e.g. set `GNUPGHOME` for `gnupg`) without manually specifying which programs to setup.
- Have an initialization code block which prepares (virtually) any new Linux distro installation.
- Attempt to clear the `$HOME` directory from dotfiles as much as possible, so it contains the bare minimum.
In case you'd like to find out which dotfiles currently sit in your home directory, one very quick way is with the following command:
```shell
echo $HOME/.*(:s,$HOME/,,)
```
The lower the number of these files, the better organized is my setup. This is, unfortunately, easier said than done due to principally developers not having adopted the XDG directory specification, or having implemented it poorly (by forcing a path instead of reading it from the environment).
For more info on each entry, I personally use [xdg-ninja](https://github.com/b3nj5m1n/xdg-ninja).

### Contents

This repo contains the fundamental profile files which allow me to use my Unix/Linux system with as little hassle as possible, and even start a fresh system install with a minimum of effort.  
It's structured as follows:
1. [zsh startup profiles](https://wiki.archlinux.org/title/Zsh#Startup/Shutdown_files) under `$ZDOTDIR/`, sorted in order which they are loaded:
	1. `.zshenv` - Used for setting user's environment variables; it should not contain commands that produce output or assume the shell is attached to a TTY. When this file exists it will **_always_** be read.
		1. Defines `_zsh_source_file()` and `_zsh_source_dir()` functions to easily source through files, with benchmarking measurements (only if `$ZSH_PROFILE_BENCHMARK` is set).
		2. Loads every `.zsh` file in `lib/core/`, which also makes the functions in `lib/util/` available (see [Helper functions](#helper-functions)).
		3. Loads every `.zsh` file in `zstages/env/`; the filenames reflect the priority for each file.
	2. `.zprofile` - Used for executing user's commands at start, will be read when starting as a **_login shell_**. Typically used to autostart graphical sessions and to set session-wide environment variables.
		1. Loads every `.zsh` file in `lib/login/`.
		2. Loads every `.zsh` file in `zstages/profile/`; the filenames reflect the priority for each file.
	3. `.zshrc` - Used for setting user's interactive shell configuration and executing commands, will be read when starting as an **_interactive shell_**.
		1. Loads every `.zsh` file in `lib/interactive/`.
		2. Loads every `.zsh` file in `zstages/rc/`; the filenames reflect the priority for each file.
	4. `.zlogin` - Used for executing user's commands at ending of initial progress, will be read when starting as a **_login shell_**. Typically used to autostart command line utilities. Should not be used to autostart graphical sessions, as at this point the session might contain configuration meant only for an interactive shell.
		1. Loads every `.zsh` file in `zstages/login/`; the filenames reflect the priority for each file.
2. My own set of plugins, named `extensions` to differentiate from custom plugins, under `extensions/`. The main points for this over putting them in `custom/plugins/` are:
	* All `extensions/` are loaded by default, while `custom/plugins/` depend on which plugins you insert into `plugins`. Any of them can be turned off with `zext` (see [Customization](#customization)).
	* Every extension contains first lines which serve as guards in case they're not needed to be loaded; for instance, you don't have docker installed, so the `docker` extension will return without doing anything.
	* The above ensure extensions are loaded only if the appropriate conditions are met, minimizing session login times while keeping the environment well equipped.
	* Completion files (`_*`) are not loaded or considered, avoiding `fpath` pollution.
	* They follow the same naming schemes and structure as `plugins`, including the `.plugin.zsh` filename extension.
	* A few extensions also provision host state on first load. For example, `ssh-agent` symlinks its user unit from `conf/home/systemd/user/ssh-agent.service` into `${XDG_CONFIG_HOME}/systemd/user/` (the repo copy is the source of truth, so the unit travels and self-heals across machines) and exports `SSH_AUTH_SOCK` from the agent's deterministic socket. The unit itself publishes `SSH_AUTH_SOCK` into the systemd/D-Bus session environment so graphical and Flatpak apps inherit it, while the extension covers shells that don't descend from the session manager (TTY logins, `--host` shells).
3. zsh completions for `lib/` functions under `completions/`, and for the standalone scripts in `conf/` under `completions/scripts/`. One `_<funcname>` file per public function, prepended to `$fpath` before `compinit` runs. Drift between `lib/` and `completions/` is checked by `conf/check-completions.zsh` (invoked by `zupdate` and by the pre-commit hook at `conf/hooks/pre-commit`); `completions/.skip` lists intentionally uncompleted functions.
4. Your own functions, plugins and themes under `custom/functions/`, `custom/plugins/` and `custom/themes/` (empty by default).
5. Shared helpers for standalone scripts under `lib/script/`, sourced by the scripts themselves rather than at startup.
6. Setup and support files under `conf/`: the setup scripts (`install.zsh`, and `first_init.zsh` with its steps in `setup/`), tests (`tests/`), standalone scripts (`home/bin/` for ones you put on `PATH`, `tools/` for one-shot provisioners), system and home config files (`etc/`, `home/`), Syncthing rules, git hooks and the `user/` template.
7. Vendored repos under `vendor/`, listed in `conf/vendor.tsv` (see [Dependencies](#dependencies)).
8. Your own settings and stage overrides under `user/` (gitignored; template in `conf/user.example/`).

### Dependencies

_Oh My Zsh_, _powerlevel10k_ and _zsh-syntax-highlighting_ are vendored repos, enabled and loaded by default. They're listed in `conf/vendor.tsv` and live under `vendor/` as plain shallow clones, gitignored rather than git submodules, so updating them never shows up as a change in this repo (or as `!N` in the prompt). The first shell clones any that are missing, and `zupdate --submodules` updates them to the latest commit of their branch, skipping one whose tracked files you changed. Each can be turned off with `zsubmod --off <name>` in `user/settings.zsh` (see [Customization](#customization)); a disabled one is neither fetched nor loaded.

Turning off any of them is fully supported. Without _Oh My Zsh_ you get plain zsh: the environment still sets up `fpath`, runs `compinit` and loads plugins from `custom/plugins/`, but nothing replaces OMZ's own settings, plugins or themes.

#### Oh My Zsh

This addon is loaded at the usual `zshrc` stage after disabling auto-updates and having gone through any user configuration, in file `zstages/rc/25-omz-load.zsh`.
Everything around it works without it: `24-fpath.zsh` finds plugins and builds `fpath`, `26-compinit.zsh` runs `compinit` when OMZ didn't, and `27-plugins-load.zsh` loads the plugins. That loader replaces OMZ's own; it's optimized as much as possible and avoids `fpath` pollution, guaranteeing faster load times than OMZ (based on current tests).

#### Powerlevel10k

This theme is set at the usual `zshrc` stage, before OMZ is loaded, with a code block in `zstages/rc/10-setup.zsh` that loads the cached instant prompt file if it's enabled.
The vendored theme file is symlinked into `custom/themes/`, where OMZ finds it; without OMZ, `zstages/rc/90-p10k.zsh` sources it.
When the vendored copy is disabled or not cloned, a copy installed by the system's package manager is used instead (e.g. Arch's `zsh-theme-powerlevel10k`, Homebrew, NixOS). OMZ can't find that one, so `zstages/rc/90-p10k.zsh` sources it right before `.p10k.zsh`. The setup script offers to switch to it when it finds one. To skip powerlevel10k altogether, disable the submodule and set `ZSH_THEME` to another theme in `user/settings.zsh`.

#### zsh-syntax-highlighting

This plugin is sourced last in the `zshrc` stage, by `zstages/rc/95-syntax-highlighting.zsh`, since it wraps every ZLE widget defined before it. It doesn't go through OMZ.
When the vendored copy is disabled or not cloned, a copy installed by the system's package manager is used instead, if there is one. The setup script offers to switch to that copy when it finds one.

#### fastfetch

Although not vendored, the environment currently expects `fastfetch` to be installed, which is run at the `zshrc` stage in `zstages/rc/10-setup.zsh`, printing a one-time only warning in case it is not installed.
In the future, this block should be adapted to any fetch program of your choice.

## Practicality

### Installation

Most of the environment is at an acceptable stage for anyone to pick up and use. It works best with Arch Linux, but it should work with any Linux distro, macOS or Termux; some systems require a bit more tweaking due to differences in file layout. The environment lives in `$HOME/.local/config/zsh`, with `$XDG_CONFIG_HOME` set to `$HOME/.local/config`. zsh gets that from `/etc/zsh/zshenv` (`setup_zsh`); `setup_xdg` also sets `XDG_CONFIG_HOME` and `XDG_CACHE_HOME` for everything else, through `/etc/security/pam_env.conf` for logins and a sudoers `env_file` for commands run as root, since tools like ssh fail when a variable their config uses is missing.

With `zsh` and `git` installed, run:
```shell
zsh -c "$(curl -fsSL https://raw.githubusercontent.com/Keyaku/keyaku-zprofile/main/conf/install.zsh)"
```
It clones this repository into `$HOME/.local/config/zsh`, offers to make zsh your login shell, and runs the setup script `conf/first_init.zsh`. Arguments after the command go to the setup script, e.g. `zsh -c "$(curl …)" install -y` runs every step whose default answer is yes. Running it again on an existing clone skips the clone.

To do it by hand instead:
1. Clone this repository into `$HOME/.local/config/zsh`:
```shell
git clone https://github.com/Keyaku/keyaku-zprofile "$HOME/.local/config/zsh"
```
2. Run the initial setup script:
```shell
zsh "$HOME/.local/config/zsh/conf/first_init.zsh"
```

Then:
1. Answer the script's prompts: before each step it lists exactly what that step would change, and it skips steps that are already set up or don't apply to your system (e.g. the desktop ones on a headless server). Pass `-y` to run every step whose default answer is yes without asking; the riskier ones, like copying the environment to root, setting up backups or wrapping Steam on SteamOS, default to no and only run when you say so or name them. The first step installs the base packages with your system's package manager (pacman, apt, dnf, zypper, apk, xbps, Homebrew or Termux's pkg) through `pkg-install`. Make sure it sets up everything correctly. It records how many steps completed in the file `conf/.first_init`.
2. Log out and log back in.

To run single steps later, name them: `zsh conf/first_init.zsh setup_root` runs only that step without asking first, and leaves `conf/.first_init` as it is. `--list` shows the steps for your system and what each one would still change.


### Customization

Right now, customization is feasible but not yet easy.

#### Your own overlay (`user/`)

Personal settings and overrides go in `$ZDOTDIR/user/`, which is gitignored, so updating the repo never touches it. Start from `conf/user.example/` (its README explains each file):

- `user/settings.zsh` is sourced by `.zshenv` right after `lib/core/`, before every stage, so it applies to every kind of shell. Use it for `zext`, `zsubmod` and plain variables such as `ZSH_THEME`.
- `user/<stage>/` (`env`, `profile`, `rc`, `login`, `logout`) is merged into `zstages/<stage>/`: all files are sourced together in filename order, so the number sets where yours runs. For example, `user/rc/22-omz.zsh` runs after `zstages/rc/21-omz-config.zsh` and before OMZ loads at 25, the place to change OMZ settings or add plugins.
- A file with the same name as a tracked one replaces it. `zupdate` warns when a tracked file you replaced changes upstream, so you can merge the changes in.
- `user/` can be a symlink, e.g. into a synced folder, to share it between machines.

#### Choosing what loads

Two functions, meant for `user/settings.zsh`, set what loads with the same syntax:

- `zext` for extensions: `zext --off docker vscode`, or `zext --off '*' --on git ssh` to load only a few (a name always wins over `'*'`).
- `zsubmod` for the vendored repos (still named after the submodules they used to be): `zsubmod --off powerlevel10k`.

Run either with no arguments to list everything and whether it's on. Both just set zstyles (`':zprofile:extensions:<name>' enabled` and `':zprofile:submodules:<name>' enabled`), so setting those directly works too.

#### Automatic updates

Once a day, a shell checks for updates to this repo and the vendored ones in the background, after its first prompt, so startup never waits for it. The next shell starts with the update in place, and a line for each updated repo shows up before a later prompt. Change it with these zstyles in `user/settings.zsh`:

| Context | Style | Values (default first) |
|---|---|---|
| `':zprofile:update:auto'` | `mode` | `background`, `foreground` (update before the shell loads), `prompt` (ask), `reminder`, `disabled` |
| `':zprofile:update:auto'` | `targets` | `all`, or any of `repo`, `submodules` and a vendored repo's name |
| `':zprofile:update:auto'` | `frequency` | days between checks: `1`; `0` checks in every new shell |
| `':zprofile:update:auto'` | `output` | `summary` (what was updated), `full` (also what changed in each repo), `silent` (nothing) |
| `':zprofile:update:manual'` | `output` | the same, for `zupdate` run by hand; its `-v` and `-q` go up and down from it |

`output` covers every repo, so a silent update prints nothing about _Oh My Zsh_ either. In `prompt` and `reminder` modes the question or reminder itself still shows; `output` applies to the update that follows. Updates only ever fast-forward: a repo with diverged commits or conflicting local changes is left alone, and you're told. Without a network, or with one that doesn't answer, `foreground` mode waits 5 seconds at most, once: retries run in the background, hourly, until one works. The other modes never wait. Git's own messages from the last run are in `$ZSH_CACHE_HOME/autoupdate/`.

#### OMZ configuration, plugins, themes

The defaults from OMZ's `.zshrc` template are set in `zstages/rc/21-omz-config.zsh`, including the plugins and the theme. Adjust them from `user/rc/22-*.zsh`, or replace the file entirely with your own `user/rc/21-omz-config.zsh`.

### Steam

With any kind of Steam installed, the `steam` extension provides `steam-app`, which lists installed games and finds what belongs to them:

```shell
steam-app list                  # installed games; -a adds Proton and runtimes, -j prints JSON
steam-app search final fantasy  # by name; upper or lower case doesn't matter
steam-app info 'system shock'   # everything known about one, by name or app ID
steam-app data 482400           # one thing, for scripts: id, path, library, data or proton
```

It looks through every library of every installation it finds: regular (also when launched through `steam-xdg-wrap.zsh`), Flatpak, Snap, and AppImages with a portable `.home` folder or an AM/AppMan sandbox (`$SANDBOXDIR`). `steam-app --help` shows which ones it found. For a Steam kept anywhere else, or to use a single installation, set `STEAM_LIBRARY` to its folder (the one containing `steamapps`).

### Helper functions

`lib/util/` is a small library of general functions, one per file, loaded the first time you call them. They work at the prompt, in your `user/` files and in scripts. Most explain themselves with `--help`; for the rest, see the comment at the top of the file.

- Checks: `is_num`, `is_ip_address`, `is_hostname`, `is_valid_date`, `check_envvars`, `vercmp`.
- Strings and lists: `str_contains`, `str_starts_with`, `str_join`, `count_occurrences`, `array_keys_has`.
- Variables like `$PATH`: `addvar`, `rmvar`, `hasvar`.
- Waiting: `spin`, `sleep_for`, and `spinner_start` / `spinner_stop` for longer stretches of a script.
- Others: `fastcmp`, `file_contents_in`, `xdg-home-check`, `kill_zombies`.

```zsh
spin "Copying photos" -- rsync -a photos/ /mnt/backup/
```

A script of your own gets them, along with `print_fn`, `ask` and `command-has`, by loading the script helpers first (`print_fn` only works inside a function):

```zsh
#!/usr/bin/env zsh
source "$ZDOTDIR/lib/script/bootstrap.zsh"

function main {
	is_ip_address "$1" || { print_fn -e "Not an IP address: '$1'"; return 1 }
	spin "Waiting for $1" -- ping -c 3 "$1"
}
main "$@"
```

### Root

`zsh conf/first_init.zsh setup_root` gives root a copy of this environment, owned by root. Nothing you or an update change here reaches root until you run the step again: it shows the differences and asks before copying. Root's shell tells you when its copy is outdated. Root's `custom/`, `user/` and `.p10k.zsh` are its own and stay as they are.

### Backups

The optional `setup_borg` step installs a nightly [Borg](https://www.borgbackup.org) backup (`borg-backup.zsh`). Enable `borg-backup.timer` once the target exists (`conf/tools/borg-target.zsh` prepares one).

To get an [ntfy](https://ntfy.sh) message when a backup fails, create `/etc/borg/ntfy.env`, readable by root only (mode `600`):

```
NTFY_URL=https://ntfy.example.com
NTFY_TOPIC=backups
NTFY_TOKEN=tk_…
```

Try it with `sudo systemctl start borg-backup-alert.service`.

### SSH

SSH is set up to follow the XDG Base Directory Specification, and its agent runs as a systemd user service.

#### Configuration layout

- The `setup_ssh` step (in `conf/setup/ssh.zsh`) syncs `conf/etc/ssh/` into `/etc/ssh/`. The client drop-in `ssh_config.d/99-user.conf` points `IdentityFile` and `UserKnownHostsFile` at `${XDG_CONFIG_HOME}/ssh/` and includes `${XDG_CONFIG_HOME}/ssh/config.d/*.conf`. The server drop-in `sshd_config.d/99-user.conf` disables password (also through PAM's keyboard-interactive prompt) and root logins and reads keys from `.local/config/ssh/authorized_keys`, then `.ssh/authorized_keys`. The step also removes group/other write access from the folders leading to those files, since sshd ignores the keys otherwise.
- The `ssh` extension exports `SSH_HOME=${XDG_CONFIG_HOME}/ssh`, migrates a leftover `~/.ssh` into it, and creates the `agent`, `config.d`, `control_paths`, `keys` and `known_hosts.d` subdirectories (mode `700`). `control_paths` must exist for `ControlMaster` sockets, since ssh won't create it and silently falls back to a full handshake.
- Hosts declared in `${SSH_HOME}/config` and `config.d/*.conf` are offered as completions for `ssh`, `scp`, `rsync` and the like (wildcard patterns are skipped).

#### Agent

- The user unit `conf/home/systemd/user/ssh-agent.service` runs `ssh-agent -D -a %t/ssh-agent.socket`, so the socket always lives at `${XDG_RUNTIME_DIR}/ssh-agent.socket`.
- The `ssh-agent` extension symlinks that unit into `${XDG_CONFIG_HOME}/systemd/user/` and enables it (a real file in the way is kept as `.bak`). The repo copy is the source of truth, so the unit travels and self-heals across machines. After it's first linked, restart the agent or log in again for it to take effect.
- On start, the unit publishes `SSH_AUTH_SOCK` into the systemd and D-Bus session environment (`ExecStartPost`), so graphical and Flatpak apps inherit it without per-app overrides. It's removed again when the agent stops. No `environment.d` drop-in is used.
- Shells that don't descend from the session manager (TTY logins, `flatpak-spawn --host` shells) don't inherit it, so the extension exports `SSH_AUTH_SOCK` itself when the variable is unset and the socket exists.
- Keys are loaded passively: put `AddKeysToAgent yes` under `Host *` in `${SSH_HOME}/config.d/user.conf`, and the first successful use of a key adds it to the agent for the rest of the session.

### Syncing between machines

The setup script's `setup_syncthing` step registers the folders this setup defines with [Syncthing](https://syncthing.net/), each under a fixed folder ID so every machine that runs it gets the same folder:

| Folder ID | Path | Syncs | Never syncs |
|---|---|---|---|
| `ssh-config` | `$SSH_HOME` | `config`, `config.d/`, `authorized_keys`, public keys | `keys/`, `id_*` private keys, `known_hosts*`, sockets |
| `gnupg-home` | `$GNUPGHOME` | public keyring, trust database, config | `private-keys-v1.d/`, `openpgp-revocs.d/`, sockets and locks |
| `zsh-user` | `$ZDOTDIR/user` | your [overlay](#your-own-overlay-user) | compiled `*.zwc` |

All three also skip backups, temporary and editor files, logs, shell histories, conflict copies and desktop metadata. Keep SSH private keys in `$SSH_HOME/keys/`; the step warns about any it finds elsewhere.

Syncthing never syncs `.stignore` itself, so the step writes the shared rules (from `conf/syncthing/`) into a `.stglobalignore` that does sync, and a `.stignore` that includes it, followed by any rules only that machine needs. Rules from an existing `.stignore` that the shared ones don't cover are kept as machine-local. It works with a native `syncthing` or the SyncThingy Flatpak, and it doesn't pair devices or share folders with them; do that in the Syncthing GUI. Other configuration (terminal emulators, desktop settings) is out of scope for a zsh setup. A folder that is already a git working copy is left out, since something else syncs it.

### Tasks

Planned work is tracked on the [Issues](https://github.com/Keyaku/keyaku-zprofile/issues) page, grouped by milestone.

### Contributing

I'd highly appreciate it if you'd fork this with the intent of making fixes and improvements that benefits every zsh user.
Particular points of improvements will always be:
* Structuring.
* Optimizations
* Code cleanup and refactor.
* Documentation.
* Testing.
