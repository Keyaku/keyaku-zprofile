# if NOT on Android
if ! whatami Android; then
	if (( ${+commands[adb]} )) || [[ -d "${XDG_DATA_HOME}/android" ]]; then

		# Android debugging
		export ANDROID_ROOT="${XDG_DATA_HOME}/android"
		[[ -d "$ANDROID_ROOT" ]] || mkdir -p "$ANDROID_ROOT"
		export ANDROID_USER_HOME="${ANDROID_ROOT}/.android"
		# Sibling vars so the emulator/avdmanager relocate too (not just adb),
		# so ~/.android is unnecessary for every tool, GUI included.
		export ANDROID_EMULATOR_HOME="$ANDROID_USER_HOME"
		export ANDROID_AVD_HOME="$ANDROID_USER_HOME/avd"
		export ANDROID_PREFS_ROOT="$ANDROID_ROOT"
		# Legacy, deprecated fallback var
		export ANDROID_SDK_HOME="$ANDROID_ROOT"
		# adb ignores ANDROID_USER_HOME and the emulator writes its console token
		# to $HOME regardless: conf/home/bin/xdg-home-wrap.sh runs adb, fastboot and
		# emulator with HOME=$ANDROID_ROOT (setup_xdg_home_wrap links it into
		# ~/.local/bin). Something ran them unwrapped: move what they wrote back.
		if [[ -d "$HOME"/.android && ! -L "$HOME"/.android ]]; then
			xdg-migrate -a "$HOME"/.android "$ANDROID_USER_HOME"
		fi
		# An adb run by full path still gets the paired key, not a fresh one that
		# devices would have to authorize again.
		[[ -f "$ANDROID_USER_HOME"/adbkey ]] && export ADB_VENDOR_KEYS="$ANDROID_USER_HOME/adbkey"
		if [[ -f "$HOME"/.emulator_console_auth_token ]]; then
			xdg-migrate -a "$HOME"/.emulator_console_auth_token "$ANDROID_ROOT"/.emulator_console_auth_token
		fi

		# Android development. Prefer sdk/ over ndk/
		if [[ -d "${ANDROID_ROOT}"/sdk ]]; then
			# Contrary to search results, do NOT set this path as ANDROID_SDK_ROOT. Set it as ANDROID_HOME:
			export ANDROID_HOME="${ANDROID_ROOT}"/sdk
			# Pick the latest NDK version found (tests non-empty directories)
			local -a ndk_dirs=("$ANDROID_ROOT/sdk/ndk"/*(OnFN/[1]))
			if [[ -n "${ndk_dirs[1]}" ]]; then
				export ANDROID_NDK_ROOT="${ndk_dirs[1]}"
				addpath "$ANDROID_NDK_ROOT"
			fi

			export GRADLE_USER_HOME="$XDG_DATA_HOME"/gradle
			#export _JAVA_OPTIONS+=-Djava.util.prefs.userRoot="$XDG_CONFIG_HOME"/java

			# Platform tools override the system installation, but go after
			# ~/.local/bin: its adb and fastboot are the wrappers. Non-login shells
			# may not have ~/.local/bin in PATH yet (.zprofile adds it).
			haspath "$HOME/.local/bin" || addpath 1 "$HOME/.local/bin"
			if [[ -d "$ANDROID_HOME"/platform-tools ]]; then
				path=(${path:#$ANDROID_HOME/platform-tools})
				local -i bin_idx=${path[(Ie)$HOME/.local/bin]}
				path=(${path[1,bin_idx]} "$ANDROID_HOME"/platform-tools ${path[bin_idx+1,-1]})
			fi
		fi

		if (( ${+commands[adb]} )); then
			# Prevent adb from using user's home directory
			alias adb="HOME=$ANDROID_ROOT ${commands[adb]}"
			alias fastboot="HOME=$ANDROID_ROOT ${commands[fastboot]}"

			# Start Shizuku on connected device (non-root)
			alias shizuku-start='adb shell sh /sdcard/Android/data/moe.shizuku.privileged.api/start.sh'
		fi
	fi
# if actually on Android (Termux)
elif [[ -v TERMUX_VERSION && "${TERMUX__PREFIX:P}" == "/data/data/com.termux/files/usr" ]]; then
	export XDG_RUNTIME_DIR="${${:-$TERMUX__PREFIX/var/run/$UID}:P}"
fi
