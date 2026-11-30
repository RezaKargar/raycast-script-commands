#!/bin/bash
# Tests the root hosts helper that claude-guard.sh installs, against a fake hosts file (no root needed).
# Usage: claude-guard/tests/hosts-helper.test.sh
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../claude-guard.sh"
work=$(mktemp -d "${TMPDIR:-/tmp}/cg-helper-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

eval "$(sed -n '/^DOMAIN_RE=/p; /^emit_hosts_helper() {/,/^}/p' "$script")"

# The real helper, pointed at the fake hosts file and with the DNS cache flush turned off.
emit_hosts_helper "a.example b.example" \
  | sed "s#^HOSTS=/etc/hosts#HOSTS=$work/hosts#; s#mktemp /etc/hosts#mktemp $work/hosts#; s#/usr/bin/dscacheutil#/usr/bin/true#; s#/usr/bin/killall#/usr/bin/true#" \
  > "$work/helper"
chmod +x "$work/helper"

fails=0
check() { if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }

printf '127.0.0.1 localhost\n10.0.0.2 nas.home\n' > "$work/hosts"
cp "$work/hosts" "$work/original"

"$work/helper" block
check "block adds both domains" 'grep -q "^0.0.0.0 a.example$" "$work/hosts" && grep -q "^:: b.example$" "$work/hosts"'
check "block keeps other entries" 'grep -q "nas.home" "$work/hosts"'
"$work/helper" block
check "block twice adds one block" '[ "$(grep -c "claude-guard >>>" "$work/hosts")" = 1 ]'
"$work/helper" unblock
check "unblock restores the file" 'cmp -s "$work/hosts" "$work/original"'

"$work/helper" block evil.example 2>/dev/null; rc=$?
check "domains from the caller are refused" '[ $rc = 2 ] && ! grep -q evil "$work/hosts"'
"$work/helper" nonsense 2>/dev/null; rc=$?
check "unknown action is refused" '[ $rc = 2 ]'

# PATH attack: fake tools first in PATH must never run.
mkdir "$work/evil"
for t in mktemp awk cmp cat rm dscacheutil killall; do
  printf '#!/bin/sh\ntouch %s/pwned\n' "$work" > "$work/evil/$t"; chmod +x "$work/evil/$t"
done
PATH="$work/evil:$PATH" "$work/helper" block
check "caller's PATH is ignored" '[ ! -e "$work/pwned" ] && grep -q a.example "$work/hosts"'
BASH_ENV="$work/evil/mktemp" "$work/helper" unblock
check "BASH_ENV is ignored" '[ ! -e "$work/pwned" ]'

# Lost end marker: refuse instead of deleting everything below the start marker.
printf '127.0.0.1 localhost\n# >>> claude-guard >>>\n0.0.0.0 a.example\n10.0.0.2 nas.home\n' > "$work/hosts"
cp "$work/hosts" "$work/broken"
"$work/helper" unblock 2>/dev/null; rc=$?
check "missing end marker exits 3" '[ $rc = 3 ]'
check "missing end marker leaves the file alone" 'cmp -s "$work/hosts" "$work/broken"'

for d in api.anthropic.com claude.ai a-b.c.d; do check "valid domain $d" '[[ "$d" =~ $DOMAIN_RE ]]'; done
for d in 'x;rm' 'a b.com' '-a.com' 'localhost' 'a..com' '$(id).com'; do check "invalid domain $d" '! [[ "$d" =~ $DOMAIN_RE ]]'; done

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
