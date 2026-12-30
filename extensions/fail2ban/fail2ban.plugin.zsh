# The commands may be wrappers for a container, made by extensions/docker, which then
# sources this file again
(( ${#commands[(I)fail2ban-*]} || ${#functions[(I)fail2ban-(client|server)]} )) || return

# Prints the bans in fail2ban's database: DB, else fail2ban.sqlite3 in the current
# directory, else the default one
function fail2ban-banned-ips {
	local db="$1"
	[[ -n "$db" || ! -e fail2ban.sqlite3 ]] || db=fail2ban.sqlite3
	python3 -c "
import pathlib, sqlite3, sys
# Read-only: a plain connect() would create a missing file
conn = sqlite3.connect(pathlib.Path(sys.argv[1]).resolve().as_uri() + '?mode=ro', uri=True)
for row in conn.execute('SELECT jail, ip, timeofban, bantime FROM bans ORDER BY timeofban DESC;'):
	print(row)
" "${db:-/var/lib/fail2ban/fail2ban.sqlite3}"
}
