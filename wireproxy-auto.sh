#!/bin/bash
set -euo pipefail
export LC_ALL=C
umask 077
shopt -s nullglob
src=/etc/wireproxy-auto/conf.d
state=/var/lib/wireproxy-auto
bin=/usr/local/lib/wireproxy-auto/wireproxy
units=/etc/systemd/system

install_auto() {
    local arch hash
    arch=$(dpkg --print-architecture)
    case $arch in
        amd64) hash=e88c1d090740373fc606c1bafd81d9a5eadc642cce5667616e20e9d7a444f51c ;;
        arm64) hash=370e00bd2167960d1ecd1c3c1439715bbaa94a0a110a2040468670c9af6021b6 ;;
        *) echo "不支持的架构 $arch" >&2; exit 1 ;;
    esac
    [[ -d /run/systemd/system ]] || { echo '需要 systemd'; exit 1; }
    apt-get update
    apt-get install -y curl ca-certificates iproute2 util-linux
    tmp=$(mktemp -d)
    trap 'rm -f "$tmp/package" "$tmp/wireproxy"; rmdir "$tmp"' EXIT
    curl -fsSL --retry 3 "https://github.com/windtf/wireproxy/releases/download/v1.1.3/wireproxy_linux_${arch}.tar.gz" -o "$tmp/package"
    echo "$hash  $tmp/package" | sha256sum -c -
    tar -xzf "$tmp/package" -C "$tmp" wireproxy
    install -d -m 0700 "$src" "$state"
    install -d -m 0755 "${bin%/*}" /usr/local/sbin
    install -m 0755 "$tmp/wireproxy" "$bin"
    if [[ ! $0 -ef /usr/local/sbin/wireproxy-auto ]]; then
        install -m 0755 "$0" /usr/local/sbin/wireproxy-auto
    fi
    cat > "$units/wireproxy-auto@.service" <<'EOF'
[Unit]
Description=Wireproxy SOCKS5 %i
After=network-online.target
Wants=network-online.target

[Service]
DynamicUser=yes
LoadCredential=proxy.conf:/var/lib/wireproxy-auto/%i.conf
ExecStart=/usr/local/lib/wireproxy-auto/wireproxy -c %d/proxy.conf
Restart=always
RestartSec=5
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
NoNewPrivileges=yes
EOF
    cat > "$units/wireproxy-auto.service" <<'EOF'
[Unit]
Description=Sync wireproxy instances
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/wireproxy-auto sync
TimeoutStartSec=infinity
EOF
    cat > "$units/wireproxy-auto.timer" <<'EOF'
[Unit]
Description=Watch wireproxy configuration directory

[Timer]
OnBootSec=5s
OnUnitInactiveSec=15s
AccuracySec=1s

[Install]
WantedBy=timers.target
EOF
    chmod 644 "$units"/wireproxy-auto{,@}.service "$units/wireproxy-auto.timer"
    systemctl daemon-reload
    systemctl enable --now wireproxy-auto.timer
    systemctl start wireproxy-auto.service || echo '请查看 journalctl -u wireproxy-auto.service'
    echo "配置目录 $src"
}

# Only accept self-contained tunnel configurations. Preserve SOCKS authentication.
render() {
    awk '
    NR == 1 { sub(/^\357\273\277/, "") }
    { sub(/\r$/, "") }
    /^[[:space:]]*\[/ {
        section = tolower($0)
        sub(/[;#].*$/, "", section)
        gsub(/[[:space:]]/, "", section)
        if (section == "[socks5]") {
            if (++count > 1) exit 1
            print "[Socks5]"
            next
        }
        if (section != "[interface]" && section != "[peer]") exit 1
    }
    tolower($0) ~ /^[[:space:]]*wgconfig[[:space:]]*[:=]/ { exit 1 }
    section == "[socks5]" && tolower($0) ~ /^[[:space:]]*bindaddress[[:space:]]*[:=]/ {
        if (++binds > 1) exit 1
        sub(/^[^=:]*[=:][[:space:]]*/, "")
        sub(/[;#].*$/, "")
        sub(/[[:space:]]+$/, "")
        if ($0 !~ /:[0-9]+$/) exit 1
        sub(/^.*:/, "")
        if ($0 + 0 < 1 || $0 + 0 > 65535) exit 1
        printf "BindAddress = 127.0.0.1:%d\n", $0
        next
    }
    { print }
    END { if (count != 1 || binds != 1) exit 1 }
    ' "$1"
}

port_of() {
    sed -n 's/^BindAddress = 127\.0\.0\.1:\([0-9]*\)$/\1/p' "$1"
}

sync_auto() {
    [[ -d $src && -r $src && -x $src && -x $bin ]] || return 1
    exec 9>"$state/lock"
    flock 9
    local file name unit dest port listeners rc=0
    local -A used=()
    trap 'rm -f "$state/.candidate"' EXIT
    for file in "$state"/*.conf; do
        name=${file##*/}; name=${name%.conf}
        if [[ ! -e "$src/$name.conf" ]]; then
            systemctl stop "wireproxy-auto@$name.service"
            rm -f "$file"
            continue
        fi
        port=$(port_of "$file")
        used[$port]=$name
    done
    listeners=$(ss -H -ltn)
    while read -r _ _ _ addr _; do
        [[ -n $addr ]] || continue
        port=${addr##*:}
        [[ $port =~ ^[0-9]+$ ]] || continue
        [[ ${used[$port]+yes} ]] || used[$port]='(TCP)'
    done <<< "$listeners"
    for file in "$src"/*.conf; do
        name=${file##*/}; name=${name%.conf}
        if [[ ! $name =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,99}$ || ! -f $file || -L $file ]]; then
            printf '跳过不支持的文件 %q\n' "$file" >&2
            rc=1; continue
        fi
        dest=$state/$name.conf
        unit=wireproxy-auto@$name.service
        if ! render "$file" > "$state/.candidate"; then
            echo "$name 配置错误，请检查 [Socks5] 和 BindAddress 端口 (1-65535)，保留已有实例" >&2
            rc=1
        elif port=$(port_of "$state/.candidate") && [[ ${used[$port]:-$name} != "$name" ]]; then
            echo "$name 端口 $port 已被 ${used[$port]} 占用，保留已有实例" >&2
            rc=1
        elif cmp -s "$state/.candidate" "$dest"; then
            systemctl start "$unit" || rc=1
            continue
        elif timeout 20 "$bin" -n -c "$state/.candidate" >/dev/null 2>&1; then
            mv -f "$state/.candidate" "$dest"
            used[$port]=$name
            echo "$name 127.0.0.1:$port"
            systemctl restart "$unit" || rc=1
            continue
        else
            echo "$name 校验失败，保留已有实例" >&2
            rc=1
        fi
        if [[ -f $dest ]]; then systemctl start "$unit" || rc=1; fi
    done
    return "$rc"
}

show_status() {
    local file name active
    printf '%-24s %-22s %s\n' NAME SOCKS5 SERVICE
    for file in "$state"/*.conf; do
        name=${file##*/}; name=${name%.conf}
        active=$(systemctl is-active "wireproxy-auto@$name.service" || true)
        printf '%-24s %-22s %s\n' "$name" "127.0.0.1:$(port_of "$file")" "$active"
    done
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    (( EUID == 0 )) || { echo '请使用 root 运行'; exit 1; }
    case ${1:-status} in
        install) install_auto ;;
        sync) sync_auto ;;
        status) show_status ;;
        *) echo 'wireproxy-auto install|sync|status'; exit 2 ;;
    esac
fi
