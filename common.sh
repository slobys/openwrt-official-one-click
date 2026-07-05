#!/bin/sh
set -eu

PROJECT_NAME="openwrt-official-one-click"
CACHE_DIR="/usr/lib/$PROJECT_NAME"
DOWNLOAD_CONNECT_TIMEOUT="${DOWNLOAD_CONNECT_TIMEOUT:-8}"
DOWNLOAD_MAX_TIME="${DOWNLOAD_MAX_TIME:-25}"

log() {
    printf '%s\n' "==> $*"
}

warn() {
    printf '%s\n' "[WARN] $*" >&2
}

die() {
    printf '%s\n' "[ERROR] $*" >&2
    exit 1
}

need_root() {
    [ "$(id -u)" = "0" ] || die "请使用 root 用户执行"
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "缺少命令: $1"
}

detect_pkg_mgr() {
    if command -v apk >/dev/null 2>&1; then
        printf '%s\n' "apk"
    elif command -v opkg >/dev/null 2>&1; then
        printf '%s\n' "opkg"
    else
        die "没有检测到 apk 或 opkg"
    fi
}

pkg_update() {
    pkg_mgr="$(detect_pkg_mgr)"
    case "$pkg_mgr" in
        apk) apk update ;;
        opkg) opkg update ;;
    esac
}

pkg_install_one() {
    pkg="$1"
    pkg_mgr="$(detect_pkg_mgr)"
    case "$pkg_mgr" in
        apk) apk add "$pkg" ;;
        opkg) opkg install "$pkg" ;;
    esac
}

download_file() {
    download_url="$1"
    download_output="$2"
    download_tmp="$download_output.tmp.$$"
    rm -f "$download_tmp"

    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --retry 2 --connect-timeout "$DOWNLOAD_CONNECT_TIMEOUT" --max-time "$DOWNLOAD_MAX_TIME" "$download_url" -o "$download_tmp"; then
            mv "$download_tmp" "$download_output"
            return 0
        fi
        if curl -kfsSL --retry 1 --connect-timeout "$DOWNLOAD_CONNECT_TIMEOUT" --max-time "$DOWNLOAD_MAX_TIME" "$download_url" -o "$download_tmp"; then
            mv "$download_tmp" "$download_output"
            return 0
        fi
    fi

    if command -v wget >/dev/null 2>&1; then
        if wget -qO "$download_tmp" "$download_url"; then
            mv "$download_tmp" "$download_output"
            return 0
        fi
        if wget --help 2>&1 | grep -q -- '--no-check-certificate'; then
            if wget --no-check-certificate -qO "$download_tmp" "$download_url"; then
                mv "$download_tmp" "$download_output"
                return 0
            fi
        fi
    fi

    rm -f "$download_tmp"
    return 1
}

refresh_luci() {
    rm -rf /tmp/luci-* /tmp/.luci* /var/run/luci-indexcache 2>/dev/null || true
    rm -f /tmp/luci-indexcache.* 2>/dev/null || true
    rm -rf /tmp/luci-modulecache 2>/dev/null || true
}

reload_luci_menu() {
    refresh_luci

    if command -v luci-reload >/dev/null 2>&1; then
        luci-reload >/dev/null 2>&1 || true
    fi

    if [ -x /etc/init.d/rpcd ]; then
        /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    fi

    if [ -x /etc/init.d/uhttpd ]; then
        /etc/init.d/uhttpd restart >/dev/null 2>&1 || true
    fi

    if [ -x /etc/init.d/nginx ]; then
        /etc/init.d/nginx restart >/dev/null 2>&1 || true
    fi

    refresh_luci
}

common_uci_list_has() {
    key="$1"
    value="$2"

    current="$(uci -q get "$key" 2>/dev/null || true)"
    for item in $current; do
        [ "$item" = "$value" ] && return 0
    done

    return 1
}

write_docker_detach_helper() {
    helper_dir="/usr/lib/$PROJECT_NAME"
    helper_file="$helper_dir/docker-network.sh"
    init_file="/etc/init.d/openwrt-easy-docker-network"
    old_helper_file="$helper_dir/docker-detach.sh"
    old_init_file="/etc/init.d/openwrt-easy-docker-detach"

    mkdir -p "$helper_dir"

    if [ -x "$old_init_file" ]; then
        "$old_init_file" disable >/dev/null 2>&1 || true
    fi
    rm -f "$old_init_file" "$old_helper_file"

    cat > "$helper_file" <<'EOF'
#!/bin/sh

changed_network=0
changed_firewall=0
luci_refresh_needed=0

refresh_luci_state() {
    rm -rf /tmp/luci-* /tmp/.luci* /var/run/luci-indexcache 2>/dev/null || true
    rm -f /tmp/luci-indexcache.* 2>/dev/null || true
    rm -rf /tmp/luci-modulecache 2>/dev/null || true

    if [ -x /etc/init.d/rpcd ]; then
        /etc/init.d/rpcd restart >/dev/null 2>&1 || true
    fi

    if [ -x /etc/init.d/uhttpd ]; then
        /etc/init.d/uhttpd restart >/dev/null 2>&1 || true
    fi

    rm -rf /tmp/luci-* /tmp/.luci* /var/run/luci-indexcache 2>/dev/null || true
    rm -f /tmp/luci-indexcache.* 2>/dev/null || true
    rm -rf /tmp/luci-modulecache 2>/dev/null || true
}

clear_pending_luci_docker_network_state() {
    for uci_state_file in /tmp/.uci/network /var/run/uci/network; do
        [ -f "$uci_state_file" ] || continue
        grep -q 'docker0\|network\.docker\|interface.*docker\|device.*docker' "$uci_state_file" || continue

        cp "$uci_state_file" "$uci_state_file.openwrt-easy-bak" 2>/dev/null || true
        rm -f "$uci_state_file"
        luci_refresh_needed=1
        printf '%s\n' "==> 已清理 LuCI 中 docker 接口的待应用缓存"
    done
}

uci_list_has() {
    key="$1"
    value="$2"

    current="$(uci -q get "$key" 2>/dev/null || true)"
    for item in $current; do
        [ "$item" = "$value" ] && return 0
    done

    return 1
}

firewall_zone_sections() {
    zone_name="$1"

    for section in $(uci -q show firewall | sed -n 's/^\(firewall\.[^=]*\)=zone$/\1/p'); do
        [ "$(uci -q get "$section.name" 2>/dev/null || true)" = "$zone_name" ] && printf '%s\n' "$section"
    done
}

merge_uci_list_values() {
    dest_key="$1"
    src_key="$2"

    values="$(uci -q get "$src_key" 2>/dev/null || true)"
    for value in $values; do
        uci_list_has "$dest_key" "$value" || {
            uci add_list "$dest_key=$value"
            changed_firewall=1
        }
    done
}

normalize_docker_firewall_zone() {
    sections="$(firewall_zone_sections docker | sed '/^$/d')"
    [ -n "$sections" ] || return 0

    keep=""
    for section in $sections; do
        if [ "$section" = "firewall.docker" ]; then
            keep="$section"
            break
        fi
    done
    [ -n "$keep" ] || keep="$(printf '%s\n' "$sections" | sed -n '1p')"

    for section in $sections; do
        [ "$section" = "$keep" ] && continue

        merge_uci_list_values "$keep.network" "$section.network"
        merge_uci_list_values "$keep.device" "$section.device"
        merge_uci_list_values "$keep.subnet" "$section.subnet"
        uci delete "$section"
        changed_firewall=1
    done

    [ "$(uci -q get "$keep.input" 2>/dev/null || true)" = "ACCEPT" ] || {
        uci set "$keep.input=ACCEPT"
        changed_firewall=1
    }
    [ "$(uci -q get "$keep.output" 2>/dev/null || true)" = "ACCEPT" ] || {
        uci set "$keep.output=ACCEPT"
        changed_firewall=1
    }
    [ "$(uci -q get "$keep.forward" 2>/dev/null || true)" = "ACCEPT" ] || {
        uci set "$keep.forward=ACCEPT"
        changed_firewall=1
    }

    while uci_list_has "$keep.network" docker; do
        uci del_list "$keep.network=docker" 2>/dev/null || uci -q delete "$keep.network" || true
        changed_firewall=1
    done

    uci_list_has "$keep.device" docker0 || {
        uci add_list "$keep.device=docker0"
        changed_firewall=1
    }

    for docker_bridge in $(ip -o link show 2>/dev/null | sed -n 's/^[0-9][0-9]*: \(br-[0-9a-f][0-9a-f]*\):.*/\1/p'); do
        uci_list_has "$keep.device" "$docker_bridge" || {
            uci add_list "$keep.device=$docker_bridge"
            changed_firewall=1
        }
    done

    uci_list_has "$keep.subnet" "172.16.0.0/12" || {
        uci add_list "$keep.subnet=172.16.0.0/12"
        changed_firewall=1
    }
}

dedupe_docker_forwardings() {
    seen=0

    for section in $(uci -q show firewall | sed -n 's/^\(firewall\.[^=]*\)=forwarding$/\1/p'); do
        [ "$(uci -q get "$section.src" 2>/dev/null || true)" = "lan" ] || continue
        [ "$(uci -q get "$section.dest" 2>/dev/null || true)" = "docker" ] || continue

        if [ "$seen" = "0" ]; then
            seen=1
        else
            uci delete "$section"
            changed_firewall=1
        fi
    done
}

detach_network_docker() {
    if [ "$(uci -q get network.docker 2>/dev/null || true)" = "interface" ]; then
        device="$(uci -q get network.docker.device 2>/dev/null || true)"
        ifname="$(uci -q get network.docker.ifname 2>/dev/null || true)"
        proto="$(uci -q get network.docker.proto 2>/dev/null || true)"

        if [ "$device" = "docker0" ] || [ "$ifname" = "docker0" ] || [ "$proto" = "none" ]; then
            uci delete network.docker
            changed_network=1
        fi
    fi
}

command -v uci >/dev/null 2>&1 || exit 0

detach_network_docker
normalize_docker_firewall_zone
dedupe_docker_forwardings

if [ "$changed_network" = "1" ]; then
    uci commit network
    printf '%s\n' "==> 已移除 OpenWrt UCI 网络接口 docker，避免影响代理分流"
    luci_refresh_needed=1
fi

clear_pending_luci_docker_network_state

if [ "$changed_firewall" = "1" ]; then
    uci commit firewall
    printf '%s\n' "==> 已规范 Docker 防火墙 zone，直接关联 Docker bridge"
    luci_refresh_needed=1
    if [ -x /etc/init.d/firewall ]; then
        /etc/init.d/firewall restart >/dev/null 2>&1 || /etc/init.d/firewall reload >/dev/null 2>&1 || true
    fi
fi

if [ "$luci_refresh_needed" = "1" ]; then
    refresh_luci_state
fi
EOF

    chmod +x "$helper_file"

    if [ -d /etc/init.d ]; then
        cat > "$init_file" <<'EOF'
#!/bin/sh /etc/rc.common

START=99
STOP=10

start() {
    [ -x /usr/lib/openwrt-official-one-click/docker-network.sh ] || return 0
    /usr/lib/openwrt-official-one-click/docker-network.sh >/dev/null 2>&1 || true
}

boot() {
    (
        sleep 8
        start
    ) &
}
EOF
        chmod +x "$init_file"
        "$init_file" enable >/dev/null 2>&1 || true
    fi
}

remove_docker_detach_helper() {
    init_file="/etc/init.d/openwrt-easy-docker-detach"
    helper_file="/usr/lib/$PROJECT_NAME/docker-detach.sh"
    network_init_file="/etc/init.d/openwrt-easy-docker-network"
    network_helper_file="/usr/lib/$PROJECT_NAME/docker-network.sh"

    if [ -x "$init_file" ]; then
        "$init_file" disable >/dev/null 2>&1 || true
    fi
    if [ -x "$network_init_file" ]; then
        "$network_init_file" disable >/dev/null 2>&1 || true
    fi

    rm -f "$init_file" "$helper_file" "$network_init_file" "$network_helper_file"
}

detach_docker_from_openwrt_network() {
    command -v uci >/dev/null 2>&1 || return 0

    write_docker_detach_helper
    /usr/lib/"$PROJECT_NAME"/docker-network.sh || true
}

ensure_docker_openwrt_network() {
    detach_docker_from_openwrt_network
}

remove_luci_docker_parent() {
    menu_dir="/usr/share/luci/menu.d"
    parent_file="$menu_dir/luci-app-openwrt-easy-docker.json"
    compat_file="$menu_dir/luci-app-openwrt-easy-dockerman-compat.json"
    routes_file="$menu_dir/luci-app-openwrt-easy-dockerman-routes.json"
    removed=0

    [ -d "$menu_dir" ] || return 0

    rm -f "$parent_file" "$compat_file" "$routes_file"

    for menu_file in "$menu_dir"/*.json; do
        [ -f "$menu_file" ] || continue
        case "$menu_file" in
            *luci-app-arcane.json) continue ;;
        esac

        if grep -q 'dockerman\|luci-app-dockerman' "$menu_file"; then
            rm -f "$menu_file"
            removed=1
        fi
    done

    if [ "$removed" = "1" ]; then
        log "已清理旧版 Docker / Dockerman LuCI 菜单文件"
    fi
}

script_dir() {
    CDPATH= cd -- "$(dirname -- "$0")" && pwd
}

run_script() {
    name="$1"
    shift
    dir="$(script_dir)"
    script="$dir/$name"
    [ -f "$script" ] || die "缺少脚本: $script"
    sh "$script" "$@"
}
