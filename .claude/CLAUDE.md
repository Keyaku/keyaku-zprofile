# keyaku-zprofile — ZDOTDIR Configuration

A personal zsh environment managed as `$ZDOTDIR` (typically `$XDG_CONFIG_HOME/zsh`). This is **zsh only** — never bash/fish/sh.

## Repository Layout

```
.zshenv / .zprofile / .zshrc / .zlogin / .zlogout   # zsh startup files (entry points)
lib/core/         # Fundamental utilities, loaded in .zshenv for every shell
lib/util/         # General-purpose library: one autoloaded function per file, available in
                  # every shell and script that loads lib/core/ (registered by lib/core/util.zsh)
lib/interactive/  # Interactive-shell helpers, loaded in .zshrc
lib/login/        # Login-shell helpers
lib/script/       # Shared helpers for standalone scripts under conf/home/bin/.
                  # NOT auto-loaded by any zstage — scripts source these explicitly.
zstages/env/      # Loaded by .zshenv, numbered by priority (00-, 10-, …)
zstages/profile/  # Loaded by .zprofile
zstages/rc/       # Loaded by .zshrc (OMZ loaded at 25-omz-load.zsh)
zstages/login/    # Loaded by .zlogin
extensions/       # Own plugins (unconditionally sourced but self-guard via command checks)
completions/      # zsh `_<funcname>` completions for lib/ functions (prepended to $fpath)
completions/scripts/  # Completions for the standalone scripts in conf/home/bin/ and conf/tools/
custom/           # User plugins/themes/functions (only .gitkeeps and the p10k symlink are tracked)
user/             # The user's own overlay (gitignored; template conf/user.example/):
                  # settings.zsh + user/<stage>/ merged into zstages/<stage>/
vendor/           # Vendored repos (ohmyzsh, p10k, zsh-syntax-highlighting): gitignored shallow
                  # clones listed in conf/vendor.tsv, NOT git submodules (see below)
conf/             # Setup scripts and config files
conf/setup/       # The steps of conf/first_init.zsh, one file per subject (lib.zsh: shared helpers)
conf/tests/       # Tests for lib/util/ and lib/core/ (run by the pre-commit hook)
conf/home/bin/    # Standalone zsh scripts symlinked into $HOME/.local/bin/
                  # (e.g. owrt-config.zsh, wol-manager.zsh). Source lib/script/*.zsh.
```

## Key Conventions

### Loading order
`lib/core/` → `zstages/env/` → `lib/login/` → `zstages/profile/` → `lib/interactive/` → `zstages/rc/` → `zstages/login/`

Numbers in filenames control load order within each stage (lower = earlier).

### Core utilities (lib/core/)
- `print_fn` — styled stderr printer with levels `-s/-e/-w/-i/-d`, optional callstack (`-c`), timestamp (`-T`), no-header (`-n`). **Always use this instead of `echo`/`print` for user-facing messages.**
- `check_argc` — validates argument counts; call at the top of functions.
- `is_sourced` / `is_sourced_by` — check if a file is being sourced and by which profile.
- `whatami` — detects OS/distro (Linux, macOS, Android, WSL, Arch, etc.) remembered per shell, never on disk (containers may share `$HOME`).
- `addpath` / `rmpath` / `haspath` — manipulate `$path` (zsh array tied to `$PATH`).
- `is_int` / `is_array` / `array_has` — value checks.
- `command-has` — check for command/function/alias existence with `-a` (AND) / `-o` (OR). It lives in `lib/interactive/commands.zsh`, so `.env.zsh` and `.profile.zsh` files must use `(( $+commands[...] ))`.
- `whatami` lists `ID` plus every `ID_LIKE` entry of `/etc/os-release`, so `whatami Arch` is also true on Arch-based distros.

### General-purpose library (lib/util/)
Small functions for daily use at the prompt, for this repo's own files, and for scripts. **Use them instead of writing the same thing again**, in new code and when touching old code:
- Values: `is_num`, `is_ip_address [-4|-6]`, `is_hostname`, `is_valid_date`, `is_associative_array`, `array_keys_has`, `check_envvars`, `vercmp A B` (0 equal, 1 A newer, 2 B newer, 3 not dotted numbers).
- Strings: `str_contains`, `str_starts_with`, `str_join -d DELIM`, `count_occurrences`.
- Variables: `addvar` / `rmvar` / `hasvar` for colon-delimited ones (`addvar 1 VAR VALUE` prepends), `assign`.
- Options: `zopt_values NAME...` right after `zparseopts`, for every array of a long option with a value: `zparseopts` leaves the `=` of `--option=VALUE` on it.
- Files: `append_line CONF LINE [CMD...]` (copes with a missing final newline), `fastcmp` (compare without forking), `file_contents_in`, `xdg-home-check`.
- Progress and waiting: `spin MESSAGE -- CMD...`, `spinner_start` / `spinner_print` / `spinner_stop`, `sleep_for`; all are safe without a terminal. `kill_zombies`.

Each function is a file of the same name without extension, holding `function NAME { … }`, read on its first call: adding one costs startup nothing but its name. What every shell needs while starting (`print_fn`, `addpath`, `is_int`, …) belongs in `lib/core/`. A new function needs a test in `conf/tests/util.zsh` and a completion or a line in `completions/.skip`. Standalone scripts get the library through `lib/script/bootstrap.zsh`.

### Installing packages (lib/interactive/packages.zsh)
`pkg-install [-n] [-y] [-u] [-m] PKG...` installs through the system's package manager, detected by binary (`pkg` on Termux, then pacman, apt-get, dnf, zypper, apk, xbps-install, brew), never by distro name. It skips installed packages, uses sudo where needed, and maps names that differ per manager through `conf/packages.tsv` ("=" same name, "-" unavailable). Setup steps use it instead of calling a package manager directly; extensions never install packages.

### Setup steps (conf/first_init.zsh, conf/setup/)
`first_init.zsh` holds the lists of steps, their descriptions and `main`; the steps are in `conf/setup/<subject>.zsh`, sourced after `conf/setup/lib.zsh`. Without a terminal it stops, unless given `-y`. Every step `NAME` needs a `plan_NAME` next to it, which inspects the system without changing it, asking anything or needing a sudo password (`can_sudo` guards root-only checks), and sets `PLAN` (one line per pending change; empty means already set up), `PLAN_SKIP` (why the step doesn't apply here), `PLAN_DEFAULT` (`n` for anything risky or opt-in) and `PLAN_NOTES` (warnings). `main` builds the question from it and asks nothing when there's nothing to do, so steps don't ask again; the ones in `SELF_PROMPTING` ask their own questions instead. Keep lists of files, tools or packages in `PLAN`, never in `FN_DESCRIPTIONS`. Share the check between plan and step through a helper instead of writing it twice. `has_desktop`, `has_kde`, `is_steamos` and `is_image_based` cover headless, non-KDE, SteamOS-like and image-based systems.

### Script helpers (lib/script/)
Sourced à la carte by standalone scripts under [conf/home/bin/](conf/home/bin/) — never by `.zshenv`/`.zshrc`/zstages. After the script does its `$0` plugin-standard dance and sets `THIS` / `THIS_NAME`, it sources whichever of these it needs:
- [lib/script/bootstrap.zsh](lib/script/bootstrap.zsh) — loads `lib/core` + `lib/interactive` so `print_fn`, `command-has`, `ask` etc. are available; also defines `now` (`date -Iseconds`). It also defines `file_replace FILE` (stdin replaces FILE atomically, owner-only; empty input is an error). Source this first. It doesn't need `.zshenv`: scripts that run as root start with `#!/usr/bin/zsh -f` and only set `ZDOTDIR`.
- [lib/script/table.zsh](lib/script/table.zsh) — `print_tsv_table` (TSV-in, column-aligned-out).
- [lib/script/config.zsh](lib/script/config.zsh) — `config_value FILE FILTER` and `config_ensure FILE DEFAULT_FN COERCE_FN` for managing `$XDG_CONFIG_HOME/<tool>/config.json`. Caller defines two functions: `DEFAULT_FN` emits the initial JSON (`jq -n …`); `COERCE_FN` reads existing JSON on stdin and emits migrated JSON on stdout (used to backfill new defaults).
- [lib/script/json-store.zsh](lib/script/json-store.zsh) — `jstore_empty`, `jstore_decrypt`, `jstore_encrypt`, `jstore_read`, `jstore_write` for versioned `{version: 1, <key>: […]}` stores, transparently gpg-wrapped when the path ends in `.gpg`. `jstore_read PATH KEY [COERCE_FILTER]` validates shape and applies an optional jq coerce filter for per-record migration; legacy-format migration is the caller's responsibility (use `jstore_decrypt` for the raw read). `json_edit JSON CONDITION` opens JSON in `$EDITOR` and leaves the checked result in `REPLY`.

**Footgun**: never name a local `path` — it's tied to `$PATH` in zsh and `local path=…` silently destroys PATH inside the function. Prefer `store_path`, `config_path`, `target_dir`, etc. Same caution for `file` (shadows the `file(1)` command).

### User settings
Personal config lives in the gitignored overlay `$ZDOTDIR/user/` (template `conf/user.example/`), never in tracked files. `_zsh_source_dir` merges `user/<stage>/` into `zstages/<stage>/` by filename (sorted together; a same-named user file replaces the tracked one), and `zupdate` warns when a replaced tracked file changes upstream. Tracked stage files therefore hold defaults only; don't add `*-user.zsh` files to `zstages/`. `user/settings.zsh` is sourced by `.zshenv` right after `lib/core`, before every stage. It holds the user's choices via `zext --off/--on NAME...` (extensions) and `zsubmod --off/--on NAME...` (submodules), both thin wrappers over `_ztoggle` in `lib/core/system.zsh` that set the zstyles `':zprofile:extensions:<name>' enabled` / `':zprofile:submodules:<name>' enabled` (default on). `_zsh_source_dir`'s optional 4th argument is the zstyle context it checks per extension directory; `_zvendor_entries` reads `conf/vendor.tsv` (name, path, url, branch) into `reply`; `_zupdate_sync` (in `lib/interactive/zupdate.zsh`, run by `zupdate`, the auto-updater, and `00-init.zsh` when one is missing) clones or shallow-updates them, and converts checkouts left from the old git-submodule layout. They stopped being submodules because p10k's gitstatusd ignores `submodule.*.ignore` and showed every upstream update as `!N`; the `zsubmod`/`:zprofile:submodules:` names stayed for compatibility. `_zsubmodule_enabled NAME` is the on/off check, honoured by `00-init.zsh`, `zupdate --submodules`, `20-omz-setup.zsh` (OMZ), `10-setup.zsh` (p10k) and `95-syntax-highlighting.zsh`. `_zsubmodule_system_path NAME` sets `REPLY` to a distro-installed copy (zsh-syntax-highlighting, powerlevel10k). A distro powerlevel10k sits outside OMZ's theme dirs, so `10-setup.zsh` records it in `ZPROFILE_P10K_THEME` (leaving `ZSH_THEME` empty) and `90-p10k.zsh` sources it before `.p10k.zsh`; a user-set `ZSH_THEME` wins over it.

### Updates (lib/interactive/zupdate.zsh)
`zupdate` and the auto-updater (`_zautoupdate`, called by `zstages/rc/05-autoupdate.zsh`) share `_zupdate_sync`, which prints nothing: it appends records (`STATUS NAME DIR OLD NEW`) to the caller's `zu_records`, and `_zupdate_show` is the only function that prints them, at a single level (`output` silent/summary/full = verbosity 0/1/2). Keep it that way: no per-repo output settings, and no printing from the sync. Settings are the zstyles `':zprofile:update:auto'` (`mode`, `targets`, `frequency`, `output`) and `':zprofile:update:manual'` (`output`), documented in `conf/user.example/settings.zsh`. Background runs start from the first `precmd`, once all files are read, so a shell never mixes old and new ones; `zsh -i -c` shells never update. State and git logs are in `$ZSH_CACHE_HOME/autoupdate/`. The gate must stay fork-free while no check is due.

### Extensions
Each extension in `extensions/` starts with guard lines that `return` early if the relevant tool is not installed — this is intentional and must be preserved. Guards use `command-has` or direct `(( $+commands[...] ))` checks.

No silent side effects outside a tool's own XDG dir (plain `mkdir` of that dir is fine): moving data, linking, editing other apps' files or enabling units must print one `print_fn -i` line when it actually happens, saying what changed and how to undo it. System files (`/etc`) are never edited from an extension; that belongs in a `first_init.zsh` step that asks. Relocating a stray `~/.foo` uses `xdg-migrate -e VAR ~/.foo "$VAR"` (or `-a` when there's no variable): it moves only in interactive shells, unsets `VAR` while the data isn't in place yet so the tool keeps its default, and warns from the 3rd time the same path is migrated (counts in `$ZSH_CACHE_HOME/xdg-migrate/`), since that means something keeps recreating it.

### Regex
Use **POSIX ERE** patterns, not PCRE. Termux (Android) `zsh` builds without PCRE support, so patterns like `\d`, `\s`, `\w` will fail with "trailing backslash" or similar errors. Use `[[:digit:]]`, `[[:space:]]`, `[[:alnum:]]` etc. instead. zsh glob-style patterns (`<->` for integers, `(#b)` groups) are fine in their appropriate contexts.

### Style
- Write the shell's name as `zsh`, lowercase everywhere, also at the start of a sentence; the framework is `Oh My Zsh`.
- Tabs for indentation (not spaces).
- `zparseopts -D -F -K` for option parsing in every function that accepts flags.
- Usage arrays named `usage`, printed with `>&2 print -l $usage`.
- `local -r`, `local -i`, `local -a`, etc. — use typed locals.
- No ANSI codes by hand; use `${fg_bold[color]}` / `${fg_no_bold[color]}` / `${reset_color}` from `colors`.
- Compiled (`.zwc`) files are gitignored; run `zcompile` or `zupdate` to refresh them.
- Function definition forms carry meaning: `function NAME { … }` for top-level (public) functions, `name() { … }` for nested locals. The completions drift checker uses this distinction.

### Completions (`completions/`)
- One `_<funcname>` file per user-facing function in `lib/core/`, `lib/util/`, `lib/interactive/` and `lib/login/` (the checker scans those; `lib/script/` and `extensions/` are out of scope). Files start with `#compdef NAME` and use `_arguments -s -S`. Style reference: [completions/scripts/_owrt-config](completions/scripts/_owrt-config).
- Completions for standalone scripts (`conf/home/bin/`, `conf/tools/`) and for extension functions (e.g. `steam-app`) go in `completions/scripts/`, which is also on `$fpath`; the checker only scans the top level, so they never count as orphans. Don't put tracked completions in `custom/`.
- `completions/.skip` lists `lib/` functions that intentionally have no completion (internal helpers, free-value checkers). Underscore-prefixed names are auto-skipped.
- Drift between `lib/` and `completions/` is caught by [conf/check-completions.zsh](conf/check-completions.zsh) — invoked at the tail of `zupdate` (warn-only) and by the pre-commit hook at [conf/hooks/pre-commit](conf/hooks/pre-commit) (blocking; bypass with `--no-verify`), which also runs `conf/tests/util.zsh` when `lib/` or `conf/tests/` change. Hook is enabled by the `setup_git_hooks` step via `git config core.hooksPath conf/hooks`. The hook is POSIX sh and re-execs the checker through `flatpak-spawn --host` when `/.flatpak-info` is present, so it works from Flatpak-sandboxed git clients (e.g. VSCode-in-Flatpak).

## Root / Elevated-User Sharing

Root gets its own copy of this environment at `~root/.local/config/zsh`, owned by root, made and updated by the `setup_root` step (`conf/setup/root.zsh`). It's never linked to this repo: the updater changes the repo and `vendor/` every day, and anyone able to write there would run code as root in each root shell. The step copies aside first, shows the diff, asks, then installs exactly what was shown.

- Copied: `lib/ extensions/ zstages/ vendor/ conf/ completions/` and the startup files, without `.zwc`, `.git` or private state. A new top-level directory that shells need must be added to `ROOT_DIRS`.
- Root's own, never touched: `custom/`, `user/`, `.p10k.zsh`.
- `.synced-from` marks the copy: the commit on line 1, this repo's path on line 2. `00-init.zsh` compares it with the repo (without forking) and says when the copy is outdated. Copies never update or clone anything themselves.

Because entry points and stage files use `$ZDOTDIR` at runtime (which expands to root's own dir), and `$HOME` for XDG paths, each user's cache, state, and user config (`.p10k.zsh`, etc.) stay fully independent.

### Root hardening (EUID guards)

- **`ZSH_DISABLE_COMPFIX=true`** is set in `20-omz-setup.zsh` when `EUID == 0`, suppressing OMZ's insecure-completion-directory warnings.
- **fastfetch is skipped** (`10-setup.zsh`) — cosmetic, not needed for root.
- Root has no `.p10k.zsh` by default → falls back to the theme set in `21-omz-config.zsh`. The powerlevel10k theme file itself is linked into root's `custom/themes/` by `setup_root`, so dropping a `.p10k.zsh` into root's `$ZDOTDIR` is enough to opt in.
- Pattern for new EUID guards: `(( EUID != 0 ))` wrapping the body, or `(( EUID == 0 )) && return` at the top of something that should never run as root.

### Security note

The copy only stops changes from reaching root unseen. A compromised account with sudo rights still has other paths to root, so review the diff that `setup_root` shows.

## Known Cross-Platform Concern
Code must work on both Arch Linux (primary) and **Termux (Android)**. Termux has a reduced/different zsh build:
- No PCRE regex support → use POSIX ERE character classes only.
- Some system paths differ (`/data/data/com.termux/...`).
- Extensions should self-guard so Termux-unavailable tools are silently skipped.

## Benchmarking / Debug
Set `ZSH_PROFILE_BENCHMARK=1` to time each sourced file (also disables p10k instant prompt so the numbers reflect full init). Set `ZSH_PROFILE_DEBUG=1` to enable `XTRACE`. Both are unset by default.

`zbench` (in `lib/interactive/ztools.zsh`) is the front-end for both kinds of measurement. `zbench -w` is hyperfine wall-clock across the `l`/`i`/`li` cases (what you feel); `zbench -p` is the `ZSH_PROFILE_BENCHMARK` source-time breakdown, printing stage `[TOTAL]`s and the **heaviest leaf files** (the list to optimize from); no flag runs both. `zbench -z` A/B-compares with vs without `*.zwc`. p10k instant prompt masks real init in wall mode, so wall runs force it off by default for honest numbers — pass `-I` to keep it on and measure felt latency instead. When chasing startup cost, reach for `zbench -p` first.

The dominant remaining startup cost is OMZ (`oh-my-zsh.sh` in `25-omz-load.zsh`); it is compinit + OMZ-lib bound. OMZ is optional (`zsubmod --off ohmyzsh`): the rc stages around it (`24-fpath.zsh`, `26-compinit.zsh`, `27-plugins-load.zsh`) don't depend on it, so turning it off gives plain zsh plus compinit, plugins from `custom/plugins` and p10k; nothing replaces OMZ's lib, plugins or themes. Measured 2026-11-22: ~18ms saved per interactive shell. Everything below it is at/near the noise floor.

## Startup behaviour notes
- **fastfetch greeting** runs only on login shells whose stdout is a terminal (`[[ -o login && -t 1 ]]` guard in `10-setup.zsh`; so `zbench -w`, whose hyperfine discards output, no longer counts it), kept synchronous on purpose — backgrounding it races the banner against the prompt paint. ~10ms, cosmetic, login-only.
- **pyvenv auto-activation** lives in the user's own `user/login/90-user.zsh` (moved out of the tracked files with #14), not in the repo.
- **Per-session guards**: some interactive setup that only needs to run once per session (e.g. the gpg-agent `systemctl` probe in `extensions/gpg-agent/`) is gated behind an exported marker so nested shells skip it; daemon-probing work that only an interactive session needs (e.g. the docker container-alias block) is deferred to a one-shot `precmd` hook so non-interactive shells skip it entirely.

## Syncthing
`setup_syncthing` (in `conf/setup/syncthing.zsh`) registers `ssh-config` ($SSH_HOME), `gnupg-home` ($GNUPGHOME) and `zsh-user` ($ZDOTDIR/user) under those fixed IDs, via a native `syncthing` or the SyncThingy Flatpak's CLI. Ignore rules live in `conf/syncthing/<id>.stignore` + `common.stignore`; the step generates the synced `.stglobalignore` from them and a per-machine `.stignore` that only `#include`s it plus machine-local rules. Change shared rules in `conf/syncthing/`, never in a live `.stglobalignore`. Moving a synced file into an ignored path deletes it on every peer: ignore it locally first, rescan, then move.

## Task tracking
Planned work lives in GitHub issues (`Keyaku/keyaku-zprofile`, grouped by milestone). `docs/TODO.md` is an untracked personal list: keep it aligned with the issues (reference `#N` on items that have one), though it may hold small extra tasks that don't warrant an issue.

## Scripts with unattended callers

- `owrt-config.zsh` is driven by an unattended OpenWrt AP update scheduler on the home server, which runs `run -r ID --task sysupgrade[:VERSION]` and `ssh ID CMD` and parses the run `Summary:` table and exit codes (0 ok, 254 never came back, 255 never connected, so nothing ran). The scheduler self-tests on every change of this file and blocks upgrades when it fails; after changing that interface, run its self-test there (`openwrt-auto-update.sh --self-test`) and adapt it.

## What NOT to do
- Do not add commands that produce output to `.zshenv` (it's sourced even in non-interactive, non-TTY contexts).
- Do not add personal/private config (API keys, host-specific vars) to tracked files — use `*.local.*` files (gitignored).
- Do not hardcode local paths or usernames — use `$HOME`, `$USER`, `$ZDOTDIR`, `$XDG_CONFIG_HOME`, etc.
- Do not use `echo` for user-facing messages; use `print_fn`.
- Do not use PCRE regex tokens (`\d`, `\s`, `\w`, `\b`).
