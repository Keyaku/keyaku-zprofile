# Helpers for JSON-backed config under $XDG_CONFIG_HOME/<tool>/.

# config_value FILE FILTER → jaq filter applied to FILE, empty string on null.
function config_value {
	local config_path="$1" filter="$2"
	jaq -r "${filter} // empty" "$config_path"
}

# config_ensure FILE DEFAULT_FN COERCE_FN
#   DEFAULT_FN — called with no args to emit the initial JSON when FILE is absent or empty.
#   COERCE_FN  — reads existing JSON on stdin, emits migrated JSON on stdout.
#                Used to fill in new defaults / drop removed keys.
function config_ensure {
	local config_path="$1" default_fn="$2" coerce_fn="$3"

	if [[ ! -s "$config_path" ]]; then
		"$default_fn" | file_replace "$config_path"
		return
	fi

	local current coerced
	current="$(<"$config_path")"
	coerced="$("$coerce_fn" <<< "$current")" && [[ -n "$coerced" ]] || {
		print_fn -e "Invalid config JSON: %s" "$config_path"
		return 1
	}
	[[ "$current" == "$coerced" ]] || print -r -- "$coerced" | file_replace "$config_path"
}
