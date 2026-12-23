#!/bin/bash
set -euo pipefail
source ./wireproxy-auto.sh
work=$(mktemp -d)
src=$work/input
state=$work/state
mkdir "$src" "$state"
bin=$work/mock
printf '#!/bin/bash\n! grep -q INVALID "$3"\n' > "$bin"
chmod +x "$bin"
ss() { echo 'LISTEN 0 128 0.0.0.0:1080 0.0.0.0:*'; }
flock() { :; }
systemctl() { echo "$*" >> "$work/log"; }
run_sync() { (sync_auto); }
printf '[Interface]\r\n[Peer]\r\n' > "$src/b.conf"
printf '[Interface]\n[Peer]\n[Socks5]\nBindAddress = 0.0.0.0:1080\nUsername = demo\nPassword = demo\n' > "$src/c.conf"
run_sync
[[ $(port_of "$state/b.conf") == 1081 ]]
[[ $(port_of "$state/c.conf") == 1082 ]]
[[ $(grep -c BindAddress "$state/c.conf") == 1 ]]
grep -q 'Username = demo' "$state/c.conf"
grep -q '0.0.0.0' "$src/c.conf"
cp "$src/b.conf" "$src/a.conf"
run_sync
[[ $(port_of "$state/a.conf") == 1083 ]]
[[ $(grep -c restart "$work/log") == 3 ]]
echo INVALID >> "$src/b.conf"
echo '[Socks5]' >> "$src/c.conf"
if run_sync; then exit 1; fi
! grep -q INVALID "$state/b.conf"
[[ $(grep -c restart "$work/log") == 3 ]]
rm "$src/c.conf"
echo '[Interface]' > "$src/b.conf"
run_sync
[[ ! -e $state/c.conf && $(port_of "$state/b.conf") == 1081 ]]
grep -q 'stop wireproxy-auto@c.service' "$work/log"
[[ $(grep -c restart "$work/log") == 4 ]]
rm "$src"/*.conf "$state"/*.conf "$state/lock" "$work/log" "$bin"
rmdir "$src" "$state" "$work"
echo PASS
