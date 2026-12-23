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
write_config() {
    printf '[Interface]\r\n[Peer]\r\n[Socks5]\r\nBindAddress = %s\r\n' "$2" > "$src/$1.conf"
}
write_config b '127.0.0.1:25111'
write_config c '0.0.0.0:20001'
printf 'Username = demo\nPassword = demo\n' >> "$src/c.conf"
run_sync
[[ $(port_of "$state/b.conf") == 25111 ]]
[[ $(port_of "$state/c.conf") == 20001 ]]
[[ $(grep -c BindAddress "$state/c.conf") == 1 ]]
grep -q 'Username = demo' "$state/c.conf"
grep -q '0.0.0.0' "$src/c.conf"
for endpoint in 127.0.0.1:25111 127.0.0.1:1080 localhost:0 :65536 invalid; do
    write_config a "$endpoint"
    if run_sync; then exit 1; fi
    [[ ! -e $state/a.conf ]]
done
write_config a '[::1]:32123 # example'
run_sync
[[ $(port_of "$state/a.conf") == 32123 ]]
[[ $(grep -c restart "$work/log") == 3 ]]
echo INVALID >> "$src/b.conf"
echo '[Socks5]' >> "$src/c.conf"
if run_sync; then exit 1; fi
if grep -q INVALID "$state/b.conf"; then exit 1; fi
[[ $(grep -c restart "$work/log") == 3 ]]
rm "$src/c.conf"
write_config b '127.0.0.1:30555'
run_sync
[[ ! -e $state/c.conf && $(port_of "$state/b.conf") == 30555 ]]
grep -q 'stop wireproxy-auto@c.service' "$work/log"
[[ $(grep -c restart "$work/log") == 4 ]]
rm "$src"/*.conf "$state"/*.conf "$state/lock" "$work/log" "$bin"
rmdir "$src" "$state" "$work"
echo PASS
