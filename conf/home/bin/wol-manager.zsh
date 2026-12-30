#!/usr/bin/env zsh

emulate -L zsh
setopt pipefail

### CONSTANTS

# Standardized $0 handling
# https://zdharma-continuum.github.io/Zsh-100-Commits-Club/Zsh-Plugin-Standard.html#zero-handling
0="${${ZERO:-${0:#$ZSH_ARGZERO}}:-${(%):-%N}}"
0="${${(M)0:#/*}:-$PWD/$0}"

readonly THIS=${0:t}
readonly THIS_NAME=${THIS:r}

# Shared script libs (bootstrap pulls in lib/core + lib/interactive).
source "${ZDOTDIR}/lib/script/bootstrap.zsh"
source "${ZDOTDIR}/lib/script/table.zsh"
source "${ZDOTDIR}/lib/script/config.zsh"
source "${ZDOTDIR}/lib/script/json-store.zsh"

# Hard requirements (gpg is needed even for plaintext stores: sync, cloud bootstrap)
command-has -av jaq gpg || exit 1
# Soft requirements (dig/host); fallbacks exist via getent/ping.
command-has -o dig host getent ping || \
	print -u2 -- "$THIS: no hostname/IP resolver tools found; resolution by hostname or IP may fail."

readonly -a usage=(
	"Usage: ${THIS} [OPTION...] COMMAND [ARGUMENT...]"
	"\t[-h|--help] : Print this help message"
	"\t[-v] / [-q] : Increase / Decrease verbosity"
	""
	"COMMANDS"
	"\tadd TARGET                Add or update a device from MAC, hostname, or IP"
	"\tremove QUERY              Remove a registered device"
	"\tlist [--all]              List devices for the current network (or all)"
	"\tstatus [--all]            Ping registered devices and print online/offline status"
	"\tedit QUERY [OPTION...]    Edit the matched device with flags, or open it in \$EDITOR"
	"\twake QUERY                Wake a device by MAC, hostname, IP, or id"
	"\tget QUERY [OPTION...]     Print a matching device's MAC address or selected fields"
	"\tsync [--pull]             Encrypt local store to cloud (or pull cloud → local)"
	"\tconfig [path]             Print storage config, or path to the config file"
	""
	"GET OPTIONS"
	"\t--all                     Print the full registered device record"
	"\t--mac                     Print MAC address"
	"\t--hostname, --name        Print hostname/name"
	"\t--ip                      Print last IP"
	"\t--network                 Print last-seen network name"
	"\t--network-id, --network-ids  Print all associated network ids (one per line)"
	"\t--id                      Print device id"
	"\t--created, --updated      Print timestamps"
	""
	"EDIT OPTIONS"
	"\t--hostname HOST           Set hostname/name"
	"\t--id ID                   Set device id"
	"\t--ip IP                   Set last IP"
	"\t--mac MAC                 Set MAC address"
	"\t--network NETWORK_ID      Add network id to the device's list; use 'current' for the active network"
)

# --- Storage paths ---
readonly CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/$THIS_NAME"
readonly CONFIG_FILE_PATH="$CONFIG_DIR/config.json"
readonly DEFAULT_LOCAL_PATH="${XDG_DATA_HOME:-$HOME/.local/share}/$THIS_NAME/macs.json"
if [[ -n "$XDG_DOCUMENTS_DIR" && -d "$XDG_DOCUMENTS_DIR" ]]; then
	readonly DEFAULT_CLOUD_PATH="$XDG_DOCUMENTS_DIR/Workspaces/macs.json.gpg"
else
	readonly DEFAULT_CLOUD_PATH=""
fi

# Set during init
typeset -g MAC_FILE_PATH=""
typeset -g LOCAL_PATH=""
typeset -g CLOUD_PATH=""
typeset -ag GPG_OPTS=()
typeset -ga WOL_CMD=()
typeset -gi verbosity=0

# --- Configuration ---

# Resolve MAC_FILE_PATH and (optionally) bootstrap from cloud.
function _init_paths {
	# Read current config (missing → start from "{}"; jaq applies defaults).
	local current="{}"
	[[ -s "$CONFIG_FILE_PATH" ]] && current="$(<"$CONFIG_FILE_PATH")"

	# Single jaq pass: validate, fill defaults, and emit
	#   line 1:    TSV of (paths.local, paths.cloud, store_path)
	#   line 2..N: pretty-printed coerced JSON
	local out
	out="$(jaq -r --arg local "$DEFAULT_LOCAL_PATH" --arg cloud "$DEFAULT_CLOUD_PATH" '
		if type != "object" then error("not an object") else . end
		| {
			store_path: (.store_path // null),
			paths: {
				local: (.paths.local // $local),
				cloud: (.paths.cloud // (if $cloud == "" then null else $cloud end))
			}
		}
		| "\(.paths.local // "")\t\(.paths.cloud // "")\t\(.store_path // "")", .
	' <<< "$current" 2>/dev/null)" || {
		print_fn -e "Invalid config JSON: %s" "$CONFIG_FILE_PATH"
		return 1
	}

	# Split by hand: `read` with a tab IFS collapses empty fields, and without a cloud
	# path the configured store would be taken for it.
	local coerced="${out#*$'\n'}"
	local -a paths=("${(@ps:\t:)out%%$'\n'*}")
	LOCAL_PATH="${paths[1]}" CLOUD_PATH="${paths[2]}"
	local configured="${paths[3]}"

	# Persist only when content actually changed (also handles initial creation).
	[[ "$current" == "$coerced" ]] || print -r -- "$coerced" | file_replace "$CONFIG_FILE_PATH" || return 1

	if [[ -n "$WOL_MANAGER_MAC_FILE_PATH" ]]; then
		MAC_FILE_PATH="$WOL_MANAGER_MAC_FILE_PATH"
		return 0
	fi

	if [[ -n "$configured" ]]; then
		MAC_FILE_PATH="$configured"
		return 0
	fi

	MAC_FILE_PATH="$LOCAL_PATH"

	# Local already populated → done.
	[[ -s "$MAC_FILE_PATH" ]] && return 0

	# Local missing/empty → try cloud bootstrap.
	[[ -n "$CLOUD_PATH" && -f "$CLOUD_PATH" ]] || return 0

	if [[ "${CLOUD_PATH:e}" != "gpg" ]]; then
		print_fn -w "Cloud store '%s' is unencrypted; ignoring for security reasons." "$CLOUD_PATH"
		return 0
	fi

	# Through the store helpers, so a local .gpg store is encrypted too.
	local decrypted
	if decrypted="$(jstore_decrypt "$CLOUD_PATH")" && print -r -- "$decrypted" | jstore_encrypt "$MAC_FILE_PATH"; then
		print_fn -i "Bootstrapped local store from cloud: %s" "$CLOUD_PATH"
	else
		print_fn -e "Failed to bootstrap from cloud store '%s'." "$CLOUD_PATH"
		return 1
	fi
}

# --- Generic helpers ---

function _warn_no_network {
	print_fn -w "No active network detected. Current-network filtering is unavailable."
}

# Coercion applied to a valid {version, devices:[...]} store on read:
# drop legacy _uuid, promote singular network_id → network_ids[].
readonly DEVICES_COERCE='
	.devices |= map(
		del(._uuid)
		| (.network_ids //= (
			if (.network_id // "") != "" then [.network_id] else [] end
		  ))
		| del(.network_id)
	)
'

function _json_read {
	# Fast path: file matches the modern {version, devices:[]} schema.
	if jstore_read "$MAC_FILE_PATH" devices "$DEVICES_COERCE" 2>/dev/null; then
		return 0
	fi

	# Legacy / migration path: read raw, attempt to convert {hostname: mac, ...}.
	local raw
	raw="$(jstore_decrypt "$MAC_FILE_PATH")" || return 1

	[[ -n "$raw" ]] || {
		print_fn -e "Device store is empty; refusing to treat it as valid."
		return 1
	}

	# Anything but a flat {hostname: mac, ...} is a damaged store, not a legacy one:
	# migrating it would replace the devices with garbage on the next write.
	if ! jaq -e 'type == "object" and all(.[]; type == "string")' >/dev/null 2>&1 <<< "$raw"; then
		print_fn -e "Device store is neither a valid device list nor a legacy one: %s" "$MAC_FILE_PATH"
		return 1
	fi

	# Migrate legacy {hostname: mac, ...} → versioned device list.
	jaq '{
		version: 1,
		devices: (to_entries | map({
			id: (.key | ascii_downcase | gsub("[^a-z0-9._-]+";"-") | gsub("^-+|-+$";"")),
			hostname: .key,
			mac: .value,
			last_ip: null,
			network_ids: [],
			network_name: null,
			created_at: null,
			updated_at: null
		}))
	}' <<< "$raw"
}

function _json_write { jstore_write "$MAC_FILE_PATH" devices }

# --- MAC / IP helpers ---

function mac_verify {
	[[ -n "$1" && "$1" =~ '^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$|^([0-9A-Fa-f]{4}\.){2}[0-9A-Fa-f]{4}$' ]]
}

function mac_normalize {
	local mac="${1:l}"
	mac="${mac//-/:}"

	if [[ "$mac" =~ '^([0-9a-f]{4}\.){2}[0-9a-f]{4}$' ]]; then
		mac="${mac//./}"
		print "${mac[1,2]}:${mac[3,4]}:${mac[5,6]}:${mac[7,8]}:${mac[9,10]}:${mac[11,12]}"
	else
		print -- "$mac"
	fi
}

function ip_verify {
	# Without the port is_ip_address allows
	[[ "$1" != *:* ]] && is_ip_address -4 -- "$1"
}

# --- Network discovery ---

# Run a single command via `rish` (Shizuku) and retry on empty output. The
# Shizuku binder bridge sometimes returns empty stdout for short-output
# commands when the capture starts after the child has already exited. We
# retry up to 3 times with a brief backoff; long-output commands almost
# always succeed on the first try.
function _rish_retry {
	local cmd="$1" out
	local -i i
	for (( i = 1; i <= 3; i++ )); do
		out="$(rish -c "$cmd" </dev/null 2>/dev/null)"
		[[ -n "$out" ]] && { print -r -- "$out"; return 0 }
		sleep 0.1
	done
	return 1
}

function current_network_json {
	# -f / --full enables the expensive Android-side probes (rish call to fetch
	# SSID, gateway IP, ARP table). Without it, only cheap sources (ifconfig
	# fallback, /proc, native `ip` on non-Android) are consulted — used by the
	# hot `list`/`status` paths.
	local -a f_full
	zparseopts -D -F -K -- {f,-full}=f_full -ssid=f_full || return 1

	local iface gateway addr cidr ssid network_id network_name route_line gateway_mac subnet
	local -a network_ids

	# `getprop` is Android-only; when present, `route -n` and `/proc/net/route`
	# are both broken (SELinux-restricted), so skip those probes — ifconfig is
	# the only working source.
	local -i is_android=$+commands[getprop]

	if (( ! is_android && $+commands[ip] )); then
		route_line="$(ip route show default 2>/dev/null | head -n 1)"
		if [[ -n "$route_line" ]]; then
			local -a words=(${=route_line})
			local idx
			idx=${words[(i)dev]}
			(( idx <= ${#words} )) && iface="${words[$idx+1]}"
			idx=${words[(i)via]}
			(( idx <= ${#words} )) && gateway="${words[$idx+1]}"
		fi

		[[ -n "$iface" ]] && addr="$(ip -o -4 addr show dev "$iface" 2>/dev/null | awk '{print $4; exit}')"
		[[ -n "$iface" ]] && subnet="$(ip -o -4 route show dev "$iface" 2>/dev/null | awk '$1 ~ /\// && $1 != "default" {print $1; exit}')"
	fi

	if (( ! is_android )) && [[ -z "$iface" ]] && (( $+commands[route] )); then
		route_line="$(route -n 2>/dev/null | awk '$1 == "0.0.0.0" {print; exit}')"
		if [[ -n "$route_line" ]]; then
			local -a words=(${=route_line})
			gateway="$words[2]"
			iface="$words[-1]"
		fi
	fi

	# Fallback (Android/Termux primary path): /proc/net/route is SELinux-restricted
	# and `route -n` produces an unparseable layout. Parse ifconfig directly:
	# emit one TAB-joined `name<TAB>addr<TAB>netmask` per IPv4 LAN iface, skipping
	# loopback and point-to-point links (cellular rmnet* is /32).
	if [[ -z "$iface" ]] && (( $+commands[ifconfig] )); then
		local if_name if_addr if_mask
		while IFS=$'\t' read -r if_name if_addr if_mask; do
			[[ -n "$if_name" && -n "$if_addr" && -n "$if_mask" ]] || continue
			iface="$if_name"
			addr="$if_addr"
			# Derive subnet (network/CIDR) from addr + netmask.
			local -a _a _m
			_a=(${(s:.:)if_addr})
			_m=(${(s:.:)if_mask})
			local -i _bits=0 _i _oct
			for _i in 1 2 3 4; do
				_oct=$_m[$_i]
				while (( _oct )); do (( _bits += _oct & 1, _oct >>= 1 )); done
			done
			subnet="$(( _a[1] & _m[1] )).$(( _a[2] & _m[2] )).$(( _a[3] & _m[3] )).$(( _a[4] & _m[4] ))/${_bits}"
			break
		done < <(ifconfig 2>/dev/null | awk '
			BEGIN { RS = ""; FS = "\n" }
			{
				name = ""; ipaddr = ""; mask = ""
				split($1, h, /[: ]/); name = h[1]
				if (name == "" || name == "lo") next
				for (i = 1; i <= NF; i++) {
					line = $i
					if (match(line, /inet (addr:)?[0-9.]+/)) {
						s = substr(line, RSTART, RLENGTH)
						sub(/^inet (addr:)?/, "", s)
						ipaddr = s
					}
					if (match(line, /(netmask|Mask:)[ ]*[0-9.]+/)) {
						s = substr(line, RSTART, RLENGTH)
						sub(/^(netmask|Mask:)[ ]*/, "", s)
						mask = s
					}
				}
				if (ipaddr == "" || mask == "" || mask == "255.255.255.255") next
				printf "%s\t%s\t%s\n", name, ipaddr, mask
			}')
	fi

	# Android-side full probe: three separate rish (Shizuku) calls because all
	# of route/arp/wifi-status require shell uid (Termux can't read /proc/net/*
	# or use netlink). Chained `sh -c` inside rish is unreliable — short-output
	# commands sometimes return empty before the bridge captures their stdout,
	# so each goes through `_rish_retry` (up to 3 attempts).
	# Cost: ~600 ms × 3 = ~2 s on cold add. Skipped when --full isn't requested.
	if (( ${#f_full} && is_android )) && [[ -n "$iface" ]] && command-has rish; then
		# `ip route get 8.8.8.8` uses the kernel's authoritative resolution of
		# the active default route, regardless of which routing table holds it
		# — Android shuffles the default route around per-iface tables.
		local route_out arp_out wifi_out
		route_out="$(_rish_retry '/system/bin/ip -4 route get 8.8.8.8')"
		arp_out="$(_rish_retry 'cat /proc/net/arp')"
		wifi_out="$(_rish_retry 'cmd -w wifi status')"

		# Gateway IP: first `via X` token.
		gateway="$(awk '{for(i=1;i<=NF;i++) if($i=="via"){print $(i+1); exit}}' <<< "$route_out")"

		# Gateway MAC: row in /proc/net/arp where col 1 == gateway IP.
		[[ -n "$gateway" ]] && gateway_mac="$(awk -v ip="$gateway" \
			'NR>1 && $1==ip {print $4; exit}' <<< "$arp_out")"

		# SSID: `WifiInfo: SSID: "…"` line.
		ssid="$(awk -F'"' '/WifiInfo: SSID:/ {print $2; exit}' <<< "$wifi_out")"
		[[ "$ssid" == "<unknown ssid>" ]] && unset ssid
	fi

	# Non-Android SSID fallbacks.
	if (( ${#f_full} && ! is_android )) && [[ -n "$iface" && -z "$ssid" ]]; then
		if command-has nmcli; then
			ssid="$(nmcli -t -f GENERAL.CONNECTION device show "$iface" 2>/dev/null | sed 's/^GENERAL.CONNECTION://')"
			[[ "$ssid" == "--" ]] && unset ssid
		fi
	fi

	# Termux:API last-resort SSID fallback (e.g. rish unavailable). Same binder
	# cost as the rish call but observed to silently return empty when the
	# Termux:API service has lost its background connection.
	if (( ${#f_full} && is_android )) && [[ -n "$iface" && -z "$ssid" ]] && command-has termux-wifi-connectioninfo; then
		ssid="$(termux-wifi-connectioninfo 2>/dev/null | jaq -r '.ssid // empty' 2>/dev/null)"
		ssid="${ssid#\"}"; ssid="${ssid%\"}"
		[[ "$ssid" == "<unknown ssid>" || "$ssid" == "null" ]] && unset ssid
	fi

	# Non-Android: resolve gateway MAC via the local ARP cache.
	if (( ! is_android )) && [[ -n "$gateway" && -z "$gateway_mac" ]]; then
		gateway_mac="$(_mac_from_ip "$gateway" 2>/dev/null)"
	fi

	cidr="${addr:-unknown}"
	network_name="${ssid:-${iface:-unknown}}"

	# Compose network_ids[]: prefer gateway-MAC (per-LAN unique), include subnet
	# too (cheap to verify on list/status). The primary `id` is the first entry.
	[[ -n "$gateway_mac" ]] && network_ids+=( "mac:$gateway_mac" )
	[[ -n "$subnet" ]] && network_ids+=( "net:$subnet" )
	if (( ! ${#network_ids} )) && [[ -n "$iface" || -n "$gateway" || -n "$addr" ]]; then
		network_ids+=( "${ssid:-$iface}:${cidr}:${gateway:-no-gateway}" )
	fi

	network_id="${network_ids[1]:-}"

	# Build ids JSON array directly (no extra jaq forks). Safe because
	# all id elements are constrained to mac/subnet/iface formats — no
	# quotes or backslashes.
	local ids_json="[]"
	if (( ${#network_ids} )); then
		ids_json="$(printf '"%s",' "${network_ids[@]}")"
		ids_json="[${ids_json%,}]"
	fi

	if [[ -n "$network_id" ]]; then
		jaq -n \
			--arg id "$network_id" \
			--argjson ids "$ids_json" \
			--arg name "$network_name" \
			--arg iface "$iface" \
			--arg gateway "$gateway" \
			--arg gateway_mac "$gateway_mac" \
			--arg subnet "$subnet" \
			--arg cidr "$cidr" \
			'{connected:true,id:$id,ids:$ids,name:$name,iface:$iface,gateway:$gateway,gateway_mac:$gateway_mac,subnet:$subnet,cidr:$cidr}'
	else
		jaq -n '{connected:false,id:null,ids:[],name:null,iface:null,gateway:null,gateway_mac:null,subnet:null,cidr:null}'
	fi
}

function _resolve_ip {
	local target="$1" ip
	ip_verify "$target" && { print -- "$target"; return 0 }

	if command-has getent; then
		ip="$(getent ahostsv4 "$target" 2>/dev/null | awk '$1 ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}$/ {print $1; exit}')"
		[[ -z "$ip" ]] && ip="$(getent hosts "$target" 2>/dev/null | awk '$1 ~ /^([0-9]{1,3}\.){3}[0-9]{1,3}$/ {print $1; exit}')"
		[[ -n "$ip" ]] && { print -- "$ip"; return 0 }
	fi

	if command-has dig; then
		ip="$(dig +short A "$target" 2>/dev/null | awk '/^([0-9]{1,3}\.){3}[0-9]{1,3}$/ {print; exit}')"
		[[ -n "$ip" ]] && { print -- "$ip"; return 0 }
	fi

	if command-has host; then
		ip="$(host "$target" 2>/dev/null | awk '/has address/ {print $NF; exit}')"
		[[ -n "$ip" ]] && { print -- "$ip"; return 0 }
	fi

	if command-has ping; then
		ip="$(ping -c 1 -W 1 "$target" 2>/dev/null | awk -F'[()]' 'NR == 1 && NF >= 2 {print $2; exit}')"
		[[ -n "$ip" ]] && { print -- "$ip"; return 0 }
	fi
}

function _resolve_hostname {
	local ip="$1" host
	[[ -n "$ip" ]] || return 0

	if command-has getent; then
		host="$(getent hosts "$ip" 2>/dev/null | awk '{print $2; exit}')"
		[[ -n "$host" ]] && { print -- "${host%.}"; return 0 }
	fi

	command-has avahi-resolve-address && \
		avahi-resolve-address "$ip" 2>/dev/null | awk '{print $2; exit}' | sed 's/[.]$//'
}

function _local_search_domains {
	{
		[[ -r /etc/resolv.conf ]] && awk '
			$1 == "search" { for (i = 2; i <= NF; i++) print $i }
			$1 == "domain" { print $2 }
		' /etc/resolv.conf 2>/dev/null

		command-has nmcli && nmcli -t -f IP4.DOMAIN device show 2>/dev/null \
			| sed 's/^IP4.DOMAIN\[[0-9]*\]://'

		command-has hostname && hostname -d 2>/dev/null

		print lan
	} | awk 'NF && !seen[$0]++ { gsub(/^[~.]+|[.]$/, "", $0); if ($0 != "") print $0 }'
}

function _qualify_hostname {
	local hostname="${1%.}" ip="$2"
	local domain candidate candidate_ip

	[[ -n "$hostname" ]] || return 0
	[[ "$hostname" == *.* ]] && { print -- "$hostname"; return 0 }

	for domain in "${(@f)$(_local_search_domains)}"; do
		candidate="${hostname}.${domain}"
		candidate_ip="$(_resolve_ip "$candidate")"
		if [[ -n "$candidate_ip" && ( -z "$ip" || "$candidate_ip" == "$ip" ) ]]; then
			print -- "$candidate"
			return 0
		fi
	done

	print -- "$hostname"
}

function _prime_neighbor_cache {
	[[ -n "$1" ]] || return 0
	command-has ping && ping -c 1 -W 1 "$1" >/dev/null 2>&1
	return 0
}

function _mac_from_ip {
	local ip="$1" mac line
	[[ -n "$ip" ]] || return 1
	_prime_neighbor_cache "$ip"

	if command-has ip; then
		line="$(ip neigh show "$ip" 2>/dev/null | head -n 1)"
		local -a words=(${=line})
		local idx=${words[(i)lladdr]}
		(( idx <= ${#words} )) && mac="$words[$idx+1]"
	fi

	[[ -z "$mac" ]] && command-has arp && \
		mac="$(arp -n "$ip" 2>/dev/null | awk 'NR > 1 {print $3; exit}')"

	# Fallback (Termux/minimal envs): read kernel ARP cache directly.
	[[ -z "$mac" && -r /proc/net/arp ]] && \
		mac="$(awk -v ip="$ip" 'NR > 1 && $1 == ip {print $4; exit}' /proc/net/arp)"

	# Fallback (Termux/Android): /proc/net/arp is SELinux-restricted for non-root
	# apps; rish (Shizuku) runs as shell uid and can read it.
	if [[ -z "$mac" ]] && command-has rish; then
		print_fn -i "Falling back to rish (Shizuku) to read /proc/net/arp for $ip"
		mac="$(_rish_retry 'cat /proc/net/arp' \
			| awk -v ip="$ip" 'NR > 1 && $1 == ip {print $4; exit}')"
	fi

	mac_verify "$mac" && { mac_normalize "$mac"; return 0 }
	return 1
}

function _discover_device_json {
	local target="$1"
	local mac ip hostname network

	network="$(current_network_json --full 2>/dev/null)"
	jaq -e 'type == "object" and has("connected")' >/dev/null 2>&1 <<< "$network" \
		|| network="$(jaq -n '{connected:false,id:null,ids:[],name:null,iface:null,gateway:null,gateway_mac:null,subnet:null,cidr:null}')"

	if mac_verify "$target"; then
		mac="$(mac_normalize "$target")"
	elif ip_verify "$target"; then
		ip="$target"
		mac="$(_mac_from_ip "$ip")"
		hostname="$(_resolve_hostname "$ip")"
	else
		hostname="$target"
		ip="$(_resolve_ip "$target")"
		[[ -n "$ip" ]] && mac="$(_mac_from_ip "$ip")"
	fi

	mac_verify "$mac" || {
		print_fn -e "Could not determine a MAC address for '$target'. Try adding from the device's IP while it is online, or pass the MAC address directly."
		return 1
	}

	if [[ -n "$ip" && ( -z "$hostname" || "$hostname" == "$ip" ) ]]; then
		local resolved; resolved="$(_resolve_hostname "$ip")"
		[[ -n "$resolved" ]] && hostname="$resolved"
	fi

	hostname="$(_qualify_hostname "$hostname" "$ip")"

	jaq -n \
		--arg mac "$(mac_normalize "$mac")" \
		--arg hostname "$hostname" \
		--arg ip "$ip" \
		--argjson network "$network" \
		'{
			mac: $mac,
			hostname: (if ($hostname | length) > 0 then $hostname else null end),
			last_ip: (if ($ip | length) > 0 then $ip else null end),
			network_ids: (if $network.connected then ($network.ids // []) else [] end),
			network_name: (if $network.connected then $network.name else null end)
		}'
}

# --- Device lookup and printing ---

function _device_filter_jq {
	cat <<'JQ'
def normmac:
	ascii_downcase
	| gsub("-";":")
	| if test("^([0-9a-f]{4}\\.){2}[0-9a-f]{4}$")
	  then gsub("\\.";"") | [.[0:2],.[2:4],.[4:6],.[6:8],.[8:10],.[10:12]] | join(":")
	  else .
	  end;
def shortname: split(".")[0];
def name_matches($value):
	($value // "" | ascii_downcase) as $stored
	| ($query | ascii_downcase) as $wanted
	| $stored == $wanted
	  or (($stored | contains(".") | not) and ($wanted | contains(".")) and $stored == ($wanted | shortname))
	  or (($stored | contains(".")) and ($wanted | contains(".") | not) and ($stored | shortname) == $wanted);

# A device's own id wins: a second card of host nuc is "nuc-2", with the same hostname.
# An id prefix only counts when nothing matches outright, so "nuc" finds nuc next to nuc2.
.devices
| map(select((.id // "" | ascii_downcase) == ($query | ascii_downcase))) as $by_id
| if ($by_id | length) == 1 then $by_id else
map(select(
	(.mac | ascii_downcase) == ($query | normmac)
	or name_matches(.hostname)
	or (.last_ip // "") == $query
	or name_matches(.id)
)) as $exact
| if ($exact | length) > 0 then $exact
  else map(select((.id // "" | ascii_downcase) | startswith($query | ascii_downcase)))
  end
end
JQ
}

function _find_device_json {
	local query="$1"
	_json_read | jaq -e --arg query "$query" \
		"$(_device_filter_jq) | if length == 1 then .[0] elif length == 0 then empty else error(\"ambiguous\") end" 2>/dev/null
}

function _print_devices {
	local json="$1"
	local network_id="$2"  # optional; if set, restrict output to that network

	{
		print $'HOSTNAME\tMAC\tLAST_IP\tNETWORK\tID'
		jaq -r --arg network "$network_id" '
			(if $network == "" then .devices
			 else .devices | map(select((.network_ids // []) | index($network) != null))
			 end)
			| if length == 0 then empty else .[] | [
				(.hostname // "-"),
				(.mac // "-"),
				(.last_ip // "-"),
				(.network_name // "-"),
				(.id // "-")
			] | @tsv end
		' <<< "$json"
	} | print_tsv_table
}

# --- Commands ---

function mac_add {
	local target="$1"
	[[ -n "$target" ]] || { print -u2 "Usage: $THIS add <MAC|hostname|IP>"; return 1; }

	local discovered
	discovered="$(_discover_device_json "$target")" || return 1

	_json_read | jaq \
		--argjson incoming "$discovered" \
		--arg now "$(now)" \
		'
		def slug:
			ascii_downcase | gsub("[^a-z0-9._-]+";"-") | gsub("^-+|-+$";"");

		.devices //= []
		| (($incoming.hostname // "") as $h
			| if $h != "" then ($h | split(".")[0]) else ($incoming.last_ip // $incoming.mac) end
			| slug) as $base_id
		| ($incoming.network_ids // []) as $cur_ids
		| ($incoming | del(.network_ids)) as $payload
		| ($incoming.mac | ascii_downcase) as $mac
		| (.devices | map(.mac | ascii_downcase) | index($mac)) as $idx
		| (.devices | map(.id)) as $ids
		# Another network card of the same host needs an id of its own
		| ([$base_id, (range(2; 100) | "\($base_id)-\(.)")]
			| map(select(. as $id | ($ids | index($id)) == null)) | .[0]) as $new_id
		| if $idx == null then
			.devices += [($payload + {
				network_ids: $cur_ids,
				id: $new_id,
				created_at: $now,
				updated_at: $now
			})]
		else
			.devices[$idx] |= (
				. as $orig
				# Adding by MAC finds no name or address; keep the known ones
				| . + ($payload | with_entries(select(.value != null)))
				| .network_ids = ((($orig.network_ids // []) + $cur_ids) | unique)
				| .updated_at = $now
			)
		end
		' | _json_write || return 1

	# One jaq -r pass to extract all four fields from $discovered as TSV.
	local name mac ip network
	IFS=$'\t' read -r name mac ip network < <(
		jaq -r '[(.hostname // "-"), .mac, (.last_ip // "-"), (.network_name // "-")] | @tsv' <<< "$discovered"
	)
	print_fn -s "Registered: %s %s %s [%s]" "$name" "$mac" "$ip" "$network"
}

function mac_config {
	case "$1" in
		""|show)
			jaq \
				--arg config_file "$CONFIG_FILE_PATH" \
				--arg selected "$MAC_FILE_PATH" \
				'. + { config_file: $config_file, selected_store_path: $selected }' \
				"$CONFIG_FILE_PATH"
		;;
		path)
			print -- "$CONFIG_FILE_PATH"
		;;
		*)
			print_fn -e "Unknown config subcommand: %s" "$1"
			>&2 print "Usage: $THIS config [path|show]"
			return 1
		;;
	esac
}

function mac_get {
	local query field
	local -a fields
	local f_all

	while (( $# )); do
		case "$1" in
			--all|-a) f_all=1 ;;
			--mac) fields+=(mac) ;;
			--hostname|--name) fields+=(hostname) ;;
			--ip) fields+=(last_ip) ;;
			--network) fields+=(network_name) ;;
			--network-id|--network-ids) fields+=(network_ids) ;;
			--id) fields+=(id) ;;
			--created) fields+=(created_at) ;;
			--updated) fields+=(updated_at) ;;
			--help|-h)
				print -u2 "Usage: $THIS get <QUERY> [--all|--mac|--hostname|--ip|--network|--network-id|--id|--created|--updated]"
				return 0
			;;
			-*)
				print_fn -e "Unknown get option: %s" "$1"
				return 1
			;;
			*)
				[[ -z "$query" ]] || { print_fn -e "Unexpected get argument: %s" "$1"; return 1; }
				query="$1"
			;;
		esac
		shift
	done

	[[ -n "$query" ]] || { print -u2 "Usage: $THIS get <QUERY> [OPTION...]"; return 1; }

	local device
	device="$(_find_device_json "$query")" || {
		print_fn -e "Device '$query' not found, or query is ambiguous."
		return 1
	}

	(( ${#fields} )) || fields=(mac)

	# Single field, no --all: emit just the value (preserves the pipe-friendly
	# contract of `wol-manager get foo --mac`).
	if [[ -z "$f_all" && ${#fields} == 1 ]]; then
		jaq -r --arg field "${fields[1]}" '
			.[$field] as $v
			| if $v == null then "-"
			  elif ($v | type) == "array" then
			      if ($v | length) == 0 then "-" else ($v | join("\n")) end
			  else ($v | tostring)
			  end
		' <<< "$device"
		return
	fi

	# Multi-field or --all: one jaq pass emits tagged rows for a tiny shell
	# formatter. Tag is always followed by exactly one (H, C) or two (S) tab-
	# separated fields — `read` with `IFS=$'\t'` collapses consecutive tabs,
	# so empty middle columns would silently disappear.
	#   S\tKEY\tVALUE   → printed inline (`KEY value`)
	#   H\tKEY          → header for a multi-line array (`KEY` alone)
	#   C\tVALUE        → continuation line (16-space indent)
	local _filter
	if [[ -n "$f_all" ]]; then
		_filter='to_entries'
	else
		_filter='[. as $d | $fields | split(",")[] | {key:., value: $d[.]}]'
	fi

	local tag col1 col2
	jaq -r --arg fields "${(j:,:)fields}" "
		$_filter
		| .[]
		| .key as \$k | .value as \$v
		| if \$v == null then \"S\t\(\$k)\t-\"
		  elif (\$v|type) == \"array\" then
		      if (\$v|length) == 0 then \"S\t\(\$k)\t-\"
		      elif (\$v|length) == 1 then \"S\t\(\$k)\t\(\$v[0])\"
		      else ([\"H\t\(\$k)\"] + (\$v | map(\"C\t\(.)\"))) | .[]
		      end
		  else \"S\t\(\$k)\t\(\$v|tostring)\"
		  end
	" <<< "$device" | while IFS=$'\t' read -r tag col1 col2; do
		case $tag in
			S) printf '%-13s %s\n' "$col1" "$col2" ;;
			H) printf '%-13s\n' "$col1" ;;
			C) printf '                %s\n' "$col1" ;;
		esac
	done
}

function mac_remove {
	local query="$1"
	[[ -n "$query" ]] || { print -u2 "Usage: $THIS remove <QUERY>"; return 1; }

	local data matches count device mac hostname
	data="$(_json_read)" || return 1
	matches="$(jaq --arg query "$query" "$(_device_filter_jq)" <<< "$data")" || return 1
	count="$(jaq 'length' <<< "$matches")"

	(( count == 1 )) || {
		print_fn -e "Device '$query' not found, or query is ambiguous."
		return 1
	}

	device="$(jaq '.[0]' <<< "$matches")"
	mac="$(jaq -r '.mac' <<< "$device")"
	hostname="$(jaq -r '.hostname // .id // "-"' <<< "$device")"

	jaq --arg mac "$mac" '.devices |= map(select(.mac != $mac))' <<< "$data" | _json_write || return 1
	print_fn -s "Removed: %s (%s)" "$hostname" "$mac"
}

function mac_list {
	local -a f_all
	zparseopts -D -F -K -- {a,-all}=f_all || return 1

	local data connected network_id
	data="$(_json_read)" || return 1

	# Only probe the network when we actually filter by it.
	if (( ! ${#f_all} )); then
		IFS=$'\t' read -r connected network_id < <(
			current_network_json | jaq -r '[.connected, (.id // "")] | @tsv'
		)
	fi

	if [[ -n "$f_all" || "$connected" != "true" ]]; then
		[[ "$connected" != "true" && -z "$f_all" ]] && _warn_no_network
		_print_devices "$data"
	else
		_print_devices "$data" "$network_id"
	fi
}

function _device_online {
	local ip="$1" mac="$2"
	[[ -n "$ip" && "$ip" != "null" && "$ip" != "-" ]] || return 1

	command-has ping && ping -c 1 -W 1 "$ip" >/dev/null 2>&1 && return 0

	# Firewalled-host fallback: check the neighbor table — but only fast paths.
	# `_mac_from_ip` would prime with another 1s ping and (on Termux) burn
	# ~1.5 s on rish retries, multiplying status time per offline device.
	local seen
	if command-has ip; then
		seen="$(ip neigh show "$ip" 2>/dev/null \
			| awk '{for(i=1;i<NF;i++) if($i=="lladdr"){print $(i+1); exit}}')"
	fi
	[[ -z "$seen" && -r /proc/net/arp ]] && \
		seen="$(awk -v ip="$ip" 'NR>1 && $1==ip {print $4; exit}' /proc/net/arp)"

	[[ -n "$seen" && "${seen:l}" == "${mac:l}" ]]
}

function mac_status {
	local -a f_all
	zparseopts -D -F -K -- {a,-all}=f_all || return 1

	local data connected network_id rows tmpdir row idx
	data="$(_json_read)" || return 1

	# Only probe the network when we actually filter by it.
	if (( ! ${#f_all} )); then
		IFS=$'\t' read -r connected network_id < <(
			current_network_json | jaq -r '[.connected, (.id // "")] | @tsv'
		)
	fi

	if [[ -n "$f_all" || "$connected" != "true" ]]; then
		[[ "$connected" != "true" && -z "$f_all" ]] && _warn_no_network
		rows=("${(@f)$(jaq -r '.devices[] | [.hostname // "-", .mac, .last_ip // "-", .network_name // "-", .id] | @tsv' <<< "$data")}")
	else
		rows=("${(@f)$(jaq -r --arg network "$network_id" \
			'.devices[] | select((.network_ids // []) | index($network) != null) | [.hostname // "-", .mac, .last_ip // "-", .network_name // "-", .id] | @tsv' <<< "$data")}")
	fi

	rows=("${(@)rows:#}")
	if (( ! ${#rows} )); then
		print $'STATUS\tHOSTNAME\tMAC\tLAST_IP\tNETWORK\tID' | print_tsv_table
		return 0
	fi

	tmpdir="$(mktemp -d)" || return 1
	idx=0
	for row in "${rows[@]}"; do
		(( idx++ ))
		{
			local hostname mac ip network_name id state
			IFS=$'\t' read -r hostname mac ip network_name id <<< "$row"
			if _device_online "$ip" "$mac"; then
				state="online"
			else
				state="offline"
			fi
			printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$state" "$hostname" "$mac" "$ip" "$network_name" "$id" > "$tmpdir/$idx"
		} &
	done
	wait

	{
		print $'STATUS\tHOSTNAME\tMAC\tLAST_IP\tNETWORK\tID'
		for (( idx = 1; idx <= ${#rows}; idx++ )); do
			[[ -f "$tmpdir/$idx" ]] && < "$tmpdir/$idx"
		done
	} | print_tsv_table
	rm -rf "$tmpdir"
}

function mac_edit {
	local query="$1"
	[[ -n "$query" ]] || {
		print -u2 "Usage: $THIS edit <QUERY> [--hostname HOST] [--id ID] [--ip IP] [--mac MAC] [--network NETWORK_ID|current]"
		return 1
	}
	shift

	local f_hostname f_id f_ip f_mac f_network
	zparseopts -D -F -K -- \
		{n,-hostname}:=f_hostname \
		-name:=f_hostname \
		-id:=f_id \
		-ip:=f_ip \
		-mac:=f_mac \
		-network:=f_network \
		|| return 1
	zopt_values f_hostname f_id f_ip f_mac f_network

	local data matches count device key when network_id new_id
	data="$(_json_read)" || return 1
	matches="$(jaq --arg query "$query" "$(_device_filter_jq)" <<< "$data")"
	count="$(jaq 'length' <<< "$matches")"

	(( count == 1 )) || {
		print_fn -e "Device '$query' not found, or query is ambiguous."
		return 1
	}

	device="$(jaq '.[0]' <<< "$matches")"
	key="$(jaq -r '.mac' <<< "$device")"

	# No field flags → open just this device in $EDITOR.
	if (( ! ${#f_hostname} && ! ${#f_id} && ! ${#f_ip} && ! ${#f_mac} && ! ${#f_network} )); then
		local REPLY
		json_edit "$device" 'type == "object" and (.mac | type == "string")' || {
			(( $? == 2 )) && print_fn -e "Edited JSON must be an object with a string 'mac' field; not saving."
			return 1
		}

		jaq --arg key "$key" --argjson new "$REPLY" --arg now "$(now)" \
			'.devices |= map(if .mac == $key then $new + {updated_at: $now} else . end)' <<< "$data" | _json_write || return 1
		print_fn -s "Updated '$query'."
		return
	fi

	# Validate flag values
	if (( ${#f_id} )); then
		new_id="${f_id[-1]}"
		[[ -n "$new_id" ]] || { print_fn -e "Device id cannot be empty."; return 1; }
		if jaq -e --arg key "$key" --arg id "$new_id" \
			'.devices | any(.mac != $key and ((.id // "" | ascii_downcase) == ($id | ascii_downcase)))' <<< "$data" >/dev/null; then
			print_fn -e "Device id already exists: %s" "$new_id"
			return 1
		fi
	fi

	if (( ${#f_mac} )); then
		local new_mac="${f_mac[-1]}"
		mac_verify "$new_mac" || { print_fn -e "Invalid MAC address: %s" "$new_mac"; return 1; }
		f_mac[-1]="$(mac_normalize "$new_mac")"
	fi

	if (( ${#f_ip} )) && [[ -n "${f_ip[-1]}" ]]; then
		ip_verify "${f_ip[-1]}" || { print_fn -e "Invalid IP address: %s" "${f_ip[-1]}"; return 1; }
	fi

	if (( ${#f_network} )); then
		network_id="${f_network[-1]}"
		if [[ "$network_id" == "current" ]]; then
			network_id="$(current_network_json | jaq -r '.id // empty')"
			[[ -n "$network_id" ]] || { _warn_no_network; return 1; }
		fi
	fi

	when="$(now)"
	jaq \
		--arg key "$key" \
		--arg hostname "${f_hostname[-1]}" \
		--arg id "${new_id}" \
		--arg ip "${f_ip[-1]}" \
		--arg mac "${f_mac[-1]}" \
		--arg network "$network_id" \
		--arg now "$when" \
		'
		.devices |= map(if .mac == $key then
			(. + (
				(if $hostname != "" then {hostname:$hostname} else {} end)
				+ (if $id != "" then {id:$id} else {} end)
				+ (if $ip != "" then {last_ip:$ip} else {} end)
				+ (if $mac != "" then {mac:$mac} else {} end)
				+ {updated_at:$now}
			))
			| (if $network != "" then
				.network_ids = (((.network_ids // []) + [$network]) | unique)
			else . end)
		else . end)
		' <<< "$data" | _json_write || return 1

	print_fn -s "Updated '$query'."
}

function mac_wake {
	local query="$1"
	[[ -n "$query" ]] || { print -u2 "Usage: $THIS wake <QUERY>"; return 1; }

	(( ${#WOL_CMD} )) || {
		print_fn -e "Neither 'wol' nor 'wakeonlan' is installed."
		return 127
	}

	local mac
	mac="$(mac_get "$query")" || return 1
	(( verbosity > 0 )) && print_fn -i "Running: %s %s" "${WOL_CMD[*]}" "$mac"
	"${WOL_CMD[@]}" "$mac"
}

function mac_sync {
	local -a f_pull
	zparseopts -D -F -K -- -pull=f_pull || return 1

	[[ -n "$CLOUD_PATH" ]] || {
		print_fn -e "No cloud path configured. Set 'paths.cloud' in %s." "$CONFIG_FILE_PATH"
		return 1
	}

	[[ "${CLOUD_PATH:e}" == "gpg" ]] || {
		print_fn -e "Cloud path '%s' is not a .gpg file; refusing to use unencrypted cloud storage." "$CLOUD_PATH"
		return 1
	}

	if [[ -n "$f_pull" ]]; then
		[[ -f "$CLOUD_PATH" ]] || {
			print_fn -e "Cloud store doesn't exist: %s" "$CLOUD_PATH"
			return 1
		}

		# Decrypt cloud and stage as JSON, validate, then write through to local
		# (which may itself re-encrypt if MAC_FILE_PATH ends in .gpg).
		local decrypted; decrypted="$(jstore_decrypt "$CLOUD_PATH")" || return 1
		if ! jaq -e 'type == "object" and (.devices | type == "array")' >/dev/null 2>&1 <<< "$decrypted"; then
			print_fn -e "Decrypted cloud content is not a valid device store."
			return 1
		fi

		print -r -- "$decrypted" | _json_write || return 1
		print_fn -s "Pulled from cloud: %s → %s" "$CLOUD_PATH" "$MAC_FILE_PATH"
	else
		# A missing store reads as an empty one, which would wipe the cloud copy.
		[[ -s "$MAC_FILE_PATH" ]] || {
			print_fn -e "No local store to push: %s" "$MAC_FILE_PATH"
			return 1
		}
		local data; data="$(_json_read)" || return 1
		print -r -- "$data" | jstore_encrypt "$CLOUD_PATH" || return 1
		print_fn -s "Pushed to cloud: %s → %s" "$MAC_FILE_PATH" "$CLOUD_PATH"
	fi
}

### MAIN

## GPG options (override with WOL_MANAGER_GPG_OPTS)
if [[ -n "$WOL_MANAGER_GPG_OPTS" ]]; then
	GPG_OPTS=(${(z)WOL_MANAGER_GPG_OPTS})
else
	GPG_OPTS=(--yes)
fi

## WoL command resolution (prefer `wol` for Termux compatibility)
if command-has wol; then
	WOL_CMD=(wol)
elif command-has wakeonlan; then
	WOL_CMD=(wakeonlan)
fi

## Setup func opts
local f_help f_verbosity
zparseopts -D -F -K -- \
	{h,-help}=f_help \
	v+=f_verbosity q+=f_verbosity \
	|| exit 1

## Verbosity
f_verbosity="${(j::)f_verbosity//-}"
(( verbosity += (${#f_verbosity//q} - ${#${f_verbosity//v}}) ))

## Help/usage
if [[ "$f_help" ]]; then
	>&2 print -l $usage
	exit 0
fi

## Initialize storage paths (bootstrap from cloud if needed)
_init_paths || exit 1

## Dispatch
if (( ! $# )); then
	mac_list
else
	case $1 in
		add) shift; mac_add "$@" ;;
		config) shift; mac_config "$@" ;;
		get) shift; mac_get "$@" ;;
		remove|rm|delete) shift; mac_remove "$@" ;;
		list|ls) shift; mac_list "$@" ;;
		status|scan) shift; mac_status "$@" ;;
		edit) shift; mac_edit "$@" ;;
		wake|wol) shift; mac_wake "$@" ;;
		sync) shift; mac_sync "$@" ;;
		*)
			>&2 print -l $usage
			exit 1
		;;
	esac
fi
