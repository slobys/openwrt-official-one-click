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

detach_docker_from_openwrt_network() {
    command -v uci >/dev/null 2>&1 || return 0

    network_changed=0
    firewall_changed=0

    if [ "$(uci -q get network.docker 2>/dev/null || true)" = "interface" ]; then
        proto="$(uci -q get network.docker.proto 2>/dev/null || true)"
        device="$(uci -q get network.docker.device 2>/dev/null || true)"
        ifname="$(uci -q get network.docker.ifname 2>/dev/null || true)"

        case "$proto:$device:$ifname" in
            none:docker0:*|none:*:docker0|none:docker0:docker0|none::*)
                uci delete network.docker
                network_changed=1
                ;;
        esac
    fi

    for section in $(uci -q show network | sed -n 's/^\(network\.[^=]*\)=device$/\1/p'); do
        [ "$(uci -q get "$section.name" 2>/dev/null || true)" = "docker0" ] || continue
        uci delete "$section"
        network_changed=1
    done

    for zone in $(uci -q show firewall | sed -n 's/^\(firewall\.[^=]*\)=zone$/\1/p'); do
        [ "$(uci -q get "$zone.name" 2>/dev/null || true)" = "docker" ] || continue

        while common_uci_list_has "$zone.network" docker; do
            uci del_list "$zone.network=docker" 2>/dev/null || uci -q delete "$zone.network" || true
            firewall_changed=1
        done

        common_uci_list_has "$zone.device" docker0 || {
            uci add_list "$zone.device=docker0"
            firewall_changed=1
        }
    done

    if [ "$network_changed" = "1" ]; then
        log "移除 OpenWrt UCI 网络接口 docker，避免重启后影响代理分流"
        uci commit network
    fi

    if [ "$firewall_changed" = "1" ]; then
        log "将 Docker 防火墙 zone 改为直接绑定 docker0 设备"
        uci commit firewall
        if [ -x /etc/init.d/firewall ]; then
            /etc/init.d/firewall restart >/dev/null 2>&1 || /etc/init.d/firewall reload >/dev/null 2>&1 || true
        fi
    fi
}

ensure_luci_docker_parent() {
    menu_dir="/usr/share/luci/menu.d"
    parent_file="$menu_dir/luci-app-openwrt-easy-docker.json"

    [ -d "$menu_dir" ] || return 0

    cat > "$parent_file" <<'EOF'
{
  "admin/docker": {
    "title": "Docker",
    "order": 35,
    "action": {
      "type": "firstchild"
    }
  }
}
EOF
}

patch_dockerman_luci_assets() {
    changed=0

    for asset_file in /www/luci-static/resources/dockerman/*.js /www/luci-static/resources/view/dockerman/*.js; do
        [ -f "$asset_file" ] || continue
        grep -q 'admin/services/dockerman\|admin/services/docker' "$asset_file" || continue

        tmp_file="$asset_file.tmp.$$"
        sed \
            -e 's#admin/services/dockerman#admin/docker#g' \
            -e 's#admin/services/docker#admin/docker#g' \
            "$asset_file" > "$tmp_file" && mv "$tmp_file" "$asset_file"
        rm -f "$tmp_file"
        changed=1
    done

    if [ "$changed" = "1" ]; then
        log "已修正 Dockerman LuCI 前端内部跳转路径"
    fi
}

ensure_dockerman_legacy_routes() {
    menu_dir="/usr/share/luci/menu.d"
    compat_file="$menu_dir/luci-app-openwrt-easy-dockerman-compat.json"

    [ -d "$menu_dir" ] || return 0

    cat > "$compat_file" <<'EOF'
{
  "admin/services/dockerman": {
    "action": { "type": "alias", "path": "admin/docker" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/overview": {
    "action": { "type": "alias", "path": "admin/docker/overview" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/configuration": {
    "action": { "type": "alias", "path": "admin/docker/configuration" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container/archive/*": {
    "action": { "type": "alias", "path": "admin/docker/container/archive/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container/archive/put/*": {
    "action": { "type": "alias", "path": "admin/docker/container/archive/put/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container/archive/get/*": {
    "action": { "type": "alias", "path": "admin/docker/container/archive/get/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container/export/*": {
    "action": { "type": "alias", "path": "admin/docker/container/export/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container/*": {
    "action": { "type": "alias", "path": "admin/docker/container/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/containers": {
    "action": { "type": "alias", "path": "admin/docker/containers" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/containers/prune": {
    "action": { "type": "alias", "path": "admin/docker/containers/prune" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container": {
    "action": { "type": "alias", "path": "admin/docker/container" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/container_new": {
    "action": { "type": "alias", "path": "admin/docker/container_new" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/build": {
    "action": { "type": "alias", "path": "admin/docker/images/build" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/build/prune": {
    "action": { "type": "alias", "path": "admin/docker/images/build/prune" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/get/*": {
    "action": { "type": "alias", "path": "admin/docker/images/get/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/load": {
    "action": { "type": "alias", "path": "admin/docker/images/load" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/prune": {
    "action": { "type": "alias", "path": "admin/docker/images/prune" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images": {
    "action": { "type": "alias", "path": "admin/docker/images" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/create": {
    "action": { "type": "alias", "path": "admin/docker/images/create" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/images/push/*": {
    "action": { "type": "alias", "path": "admin/docker/images/push/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/image": {
    "action": { "type": "alias", "path": "admin/docker/image" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/network/*": {
    "action": { "type": "alias", "path": "admin/docker/network/*" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/networks": {
    "action": { "type": "alias", "path": "admin/docker/networks" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/networks/prune": {
    "action": { "type": "alias", "path": "admin/docker/networks/prune" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/network_new": {
    "action": { "type": "alias", "path": "admin/docker/network_new" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/network": {
    "action": { "type": "alias", "path": "admin/docker/network" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/volumes": {
    "action": { "type": "alias", "path": "admin/docker/volumes" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/volumes/prune": {
    "action": { "type": "alias", "path": "admin/docker/volumes/prune" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/docker/events": {
    "action": { "type": "alias", "path": "admin/docker/docker/events" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  },
  "admin/services/dockerman/events": {
    "action": { "type": "alias", "path": "admin/docker/events" },
    "depends": { "acl": [ "luci-app-dockerman" ] }
  }
}
EOF
}

promote_dockerman_luci_menu() {
    menu_dir="/usr/share/luci/menu.d"

    [ -d "$menu_dir" ] || return 0

    changed=0
    ensure_luci_docker_parent
    patch_dockerman_luci_assets
    ensure_dockerman_legacy_routes

    for menu_file in "$menu_dir"/*.json; do
        [ -f "$menu_file" ] || continue
        case "$menu_file" in
            *luci-app-openwrt-easy-docker.json|*luci-app-openwrt-easy-dockerman-compat.json|*luci-app-arcane.json) continue ;;
        esac

        if grep -q 'admin/services/docker\|admin/services/dockerman\|admin/docker' "$menu_file"; then
            tmp_file="$menu_file.tmp.$$"
            awk '
                /admin\/services\/docker|admin\/services\/dockerman|admin\/docker/ { found = 1 }
                {
                    gsub(/admin\/services\/docker/, "admin/docker")
                    gsub(/admin\/services\/dockerman/, "admin/docker")
                    if (found && !renamed && $0 ~ /"title"[[:space:]]*:[[:space:]]*"/) {
                        sub(/"title"[[:space:]]*:[[:space:]]*"[^"]*"/, "\"title\": \"Docker\"")
                        renamed = 1
                    }
                    if (found && !reordered && $0 ~ /"order"[[:space:]]*:/) {
                        sub(/"order"[[:space:]]*:[[:space:]]*[0-9]+/, "\"order\": 35")
                        reordered = 1
                    }
                    print
                }
            ' "$menu_file" > "$tmp_file" && mv "$tmp_file" "$menu_file"
            rm -f "$tmp_file"
            changed=1
        fi
    done

    if [ "$changed" = "1" ]; then
        log "已将 Dockerman LuCI 菜单提升为一级「Docker」"
    fi
}

remove_luci_docker_parent() {
    menu_dir="/usr/share/luci/menu.d"
    parent_file="$menu_dir/luci-app-openwrt-easy-docker.json"
    compat_file="$menu_dir/luci-app-openwrt-easy-dockerman-compat.json"

    [ -d "$menu_dir" ] || return 0

    rm -f "$parent_file" "$compat_file"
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
