#!/usr/bin/env -S zsh -f
# Tests for the functions in lib/util/ and the helpers in lib/core/.
#
# Usage: zsh -f conf/tests/util.zsh [-v]
# Exits 0 when everything passes. The pre-commit hook runs it when lib/ changes.

typeset -r repo=${0:A:h:h:h}
typeset -i passed=0 failed=0 verbose=0
[[ "$1" == -v ]] && verbose=1

for lib_file in "$repo"/lib/core/*.zsh; do source "$lib_file"; done
unset lib_file

typeset -r work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# ok WANTED-STATUS CMD...
function ok {
	local -ri want=$1; shift
	"$@" &>/dev/null
	local -ri got=$?
	report $(( got == want )) "$* -> status $got, wanted $want"
}

# out WANTED-OUTPUT CMD...
function out {
	local -r want=$1; shift
	local -r got="$("$@" 2>&1)"
	[[ "$got" == "$want" ]]
	report $(( ! $? )) "$* -> '$got', wanted '$want'"
}

# var NAME WANTED: compares a variable's value
function var { [[ "${(P)1}" == "$2" ]]; report $(( ! $? )) "\$$1 is '${(P)1}', wanted '$2'" }

function report {
	if (( $1 )); then
		(( ++passed, verbose )) && print -r -- "ok: $2"
	else
		(( ++failed ))
		print -ru2 -- "FAILED: $2"
	fi
	return 0
}

### Every util file defines the function it's named after, and only that
setopt extendedglob
for util_file in "$repo"/lib/util/[^.]##(N.); do
	name=${util_file:t}
	defined=(${(f)"$(grep -oE '^function [A-Za-z_][A-Za-z0-9_-]*' "$util_file")"})
	report $(( ${#defined} == 1 )) "$name defines one function (${defined})"
	[[ "$defined" == "function $name" ]]; report $(( ! $? )) "$name defines ${defined}"
	report ${+functions[$name]} "$name is registered"
done
unsetopt extendedglob

### Strings
ok 0 str_contains "a * b" "*" a
ok 1 str_contains abc a x
ok 0 str_starts_with "-x*" "-x"
ok 1 str_starts_with abc ""
out "a, b c, " str_join -d ", " a "b c" ""
out "a b" str_join a b
out "a=b" str_join -d = a b
out "a=b" str_join --delim== a b
out "a, b" str_join --delim=", " a b
out 2 count_occurrences "a.b.c" .

### Values
ok 0 is_int 12
ok 1 is_int 1.5
ok 0 is_num -1.5e3
ok 1 is_num 1x
ok 0 vercmp 1.2 1.2.0
ok 1 vercmp 1.10 1.9
ok 2 vercmp 1.08 1.9
ok 3 vercmp 1.2rc1 1.2
for good in 10.0.0.1 10.0.0.1:80 ::1 fe80::1 "[::1]:443" 2001:db8::ff; do ok 0 is_ip_address "$good"; done
for bad in 256.0.0.1 1.2.3 "x1::" "1::2 x" 10.0.0.1:99999 "" "[::1]"; do ok 1 is_ip_address "$bad"; done
ok 1 is_ip_address -4 ::1
ok 1 is_ip_address -6 10.0.0.1
ok 0 is_hostname localhost
ok 1 is_hostname no-such-host.invalid
ok 0 is_valid_date 2024-02-29
ok 1 is_valid_date 2023-02-29

### Arrays. Named like the helpers' own locals would be, to catch shadowing
typeset -a arg=(a "b c" "")
typeset -A args=(k v "k 2" "")
ok 0 is_array arg
ok 1 is_array args nothere
ok 0 is_associative_array args
ok 0 array_has arg "b c" ""
ok 1 array_has arg b
ok 0 array_keys_has args "k 2"
ok 1 array_keys_has args v

### Colon-delimited variables
VAR=""
addvar VAR /a;          var VAR /a
addvar VAR /b;          var VAR /a:/b
addvar 1 VAR "/c d";    var VAR "/c d:/a:/b"
ok 1 addvar VAR /a
ok 0 hasvar VAR "/c d"
ok 1 hasvar VAR /c
rmvar VAR /a;           var VAR "/c d:/b"
ok 1 rmvar VAR /a
ok 0 check_envvars VAR HOME
EMPTY=""
ok 1 check_envvars HOME EMPTY

### $path
saved_path=($path)
mkdir -p "$work/bin 1" "$work/bin2"
addpath "$work/bin 1" "$work/nothere" "$work/bin2"
report $(( ${path[(Ie)$work/bin 1]} && ${path[(Ie)$work/bin2]} && ! ${path[(Ie)$work/nothere]} )) "addpath adds only directories that exist"
ok 1 addpath "$work/bin2"
ok 0 haspath "$work/bin2"
rmpath "$work/bin 1" "$work/bin2"
[[ "$path" == "$saved_path" ]]; report $(( ! $? )) "rmpath undoes addpath"

### Files
print -l 'Key  value' '# note' > "$work/a"
print -l 'x=1' 'Key value # c' > "$work/b"
cp "$work/a" "$work/c"
ok 0 file_contents_in -q "$work/a" "$work/b"
ok 1 file_contents_in -q "$work/b" "$work/a"
ok 0 fastcmp "$work/a" "$work/c"
ok 1 fastcmp "$work/a" "$work/b"
ok 2 fastcmp "$work/a" "$work/nothere"

print -n 'last' > "$work/d"
append_line "$work/d" new; append_line "$work/d" newer; append_line "$work/e" first
out $'last\nnew\nnewer' cat "$work/d"
out first cat "$work/e"

### Options with values
function opts {
	local -a value list
	zparseopts -D -F -K -- {v,-value}:=value {l,-list}+:=list
	zopt_values value list
	print -r -- "${value[-1]}|${(j:,:)list}"
}
out "x|" opts --value=x
out "=x|" opts -v '=x'
out "=x|" opts '--value==x'
out "|" opts --value=
out "a b|--list,1,-l,=2,--list,3" opts --value "a b" --list=1 -l '=2' --list 3
out "|" opts

### Spinner, without a terminal: runs the command and keeps its status and output
out "hi there" spin "Working" -- print "hi there"
ok 3 spin "Working" -- sh -c 'exit 3'
ok 0 spinner_start Working
ok 7 spinner_stop 7
ok 0 sleep_for 0

### Messages, without their colors
function message { print_fn -in "$@" 2>&1 | sed $'s/\e\\[[0-9;]*m//g' }
out "100% of x" message "100% of x"
out "a%20b [ ]" message "%s [%s]" "a%20b" " "
out "50% [] end" message "%s [%s] end" "50%" ""

(( failed )) && { print -u2 "$failed failed, $passed passed"; exit 1 }
print "$passed passed"
