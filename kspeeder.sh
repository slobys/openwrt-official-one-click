#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

KSPEEDER_BASE_URL="${KSPEEDER_BASE_URL:-https://kspeeder.com/bin}"
KSPEEDER_BIN="${KSPEEDER_BIN:-/usr/local/bin/ks-cli}"
KSPEEDER_LISTEN="${KSPEEDER_LISTEN:-:5443}"
KSPEEDER_ADMIN="${KSPEEDER_ADMIN:-:5003}"
KSPEEDER_CACHE_PATH="${KSPEEDER_CACHE_PATH:-/opt/kspeeder/cache}"
KSPEEDER_MIRROR="${KSPEEDER_MIRROR:-https://registry.linkease.net:5443}"
DOWNLOAD_MAX_TIME="${KSPEEDER_DOWNLOAD_MAX_TIME:-180}"
pkg_updated=0

pkg_is_installed() {
    pkg="$1"
    pkg_mgr="$(detect_pkg_mgr)"
    case "$pkg_mgr" in
        apk) apk info -e "$pkg" >/dev/null 2>&1 ;;
        opkg) opkg status "$pkg" 2>/dev/null | grep -q '^Status: .* installed' ;;
    esac
}

ensure_pkg() {
    pkg="$1"
    cmd="${2:-}"

    [ -n "$cmd" ] && command -v "$cmd" >/dev/null 2>&1 && return 0
    pkg_is_installed "$pkg" && return 0

    if [ "$pkg_updated" = "0" ]; then
        log "更新软件源"
        pkg_update || warn "软件源更新失败，继续尝试安装依赖"
        pkg_updated=1
    fi

    log "安装依赖: $pkg"
    pkg_install_one "$pkg"
}

docker_init_script() {
    if [ -x /etc/init.d/dockerd ]; then
        printf '%s\n' "/etc/init.d/dockerd"
        return 0
    fi

    if [ -x /etc/init.d/docker ]; then
        printf '%s\n' "/etc/init.d/docker"
        return 0
    fi

    return 1
}

docker_ready() {
    command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1
}

wait_for_docker() {
    max_wait="${1:-30}"
    waited=0

    while [ "$waited" -lt "$max_wait" ]; do
        docker_ready && return 0
        sleep 2
        waited=$((waited + 2))
    done

    docker_ready
}

start_docker() {
    init_script="$(docker_init_script 2>/dev/null || true)"
    [ -n "$init_script" ] || die "没有找到 Docker 启动脚本，请确认 dockerd 已正确安装"

    "$init_script" enable >/dev/null 2>&1 || true
    wait_for_docker 10 && return 0

    "$init_script" start || true
    wait_for_docker 30 && return 0

    "$init_script" stop >/dev/null 2>&1 || true
    sleep 2
    "$init_script" uciadd >/dev/null 2>&1 || true
    "$init_script" start || true
    wait_for_docker 30
}

restart_docker() {
    init_script="$(docker_init_script 2>/dev/null || true)"
    [ -n "$init_script" ] || return 0

    "$init_script" restart || true
    wait_for_docker 40
}

kspeeder_arch() {
    machine="$(uname -m 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
    case "$machine" in
        x86_64|amd64) printf '%s\n' "amd64" ;;
        aarch64|arm64) printf '%s\n' "arm64" ;;
        armv7l|armv7|armhf) printf '%s\n' "arm" ;;
        *) die "KSpeeder 暂不支持当前架构: ${machine:-unknown}" ;;
    esac
}

download_ks_cli() {
    arch="$(kspeeder_arch)"
    file="ks-cli-linux-$arch"
    url="$KSPEEDER_BASE_URL/$file"
    tmp="/tmp/$file.$$"

    log "下载 KSpeeder CLI: $url"
    download_file "$url" "$tmp" || die "下载 KSpeeder CLI 失败"

    mkdir -p "$(dirname "$KSPEEDER_BIN")"
    cp "$tmp" "$KSPEEDER_BIN"
    chmod +x "$KSPEEDER_BIN"
    rm -f "$tmp"
}

ensure_ks_cli() {
    if [ -x "$KSPEEDER_BIN" ] && "$KSPEEDER_BIN" version >/dev/null 2>&1; then
        log "检测到 KSpeeder CLI: $("$KSPEEDER_BIN" version 2>/dev/null || true)"
        return 0
    fi

    download_ks_cli
}

strip_cidr_suffix() {
    value="$1"
    case "$value" in
        */*) printf '%s\n' "${value%%/*}" ;;
        *) printf '%s\n' "$value" ;;
    esac
}

get_lan_ip() {
    if command -v uci >/dev/null 2>&1; then
        ipaddr="$(uci -q get network.lan.ipaddr 2>/dev/null || true)"
        [ -n "$ipaddr" ] && {
            strip_cidr_suffix "$ipaddr"
            return 0
        }
    fi

    if command -v ip >/dev/null 2>&1; then
        ipaddr="$(
            ip -4 addr show br-lan 2>/dev/null | awk '
            /inet / {
                sub(/\/.*/, "", $2)
                print $2
                exit
            }
            '
        )"
        [ -n "$ipaddr" ] && {
            printf '%s\n' "$ipaddr"
            return 0
        }
    fi

    printf '%s\n' "192.168.1.1"
}

ensure_registry_hosts() {
    [ -f /etc/hosts ] || return 0
    grep -Eq '(^|[[:space:]])registry\.linkease\.net([[:space:]]|$)' /etc/hosts && return 0

    log "写入 KSpeeder 本地域名: registry.linkease.net -> 127.0.0.1"
    printf '\n127.0.0.1 registry.linkease.net\n' >> /etc/hosts
}

configure_openwrt_dockerd_mirror() {
    command -v uci >/dev/null 2>&1 || return 0
    [ -f /etc/config/dockerd ] || return 0

    uci -q show dockerd.globals >/dev/null 2>&1 || uci set dockerd.globals='globals'
    uci -q delete dockerd.globals.registry_mirrors || true
    uci add_list "dockerd.globals.registry_mirrors=$KSPEEDER_MIRROR"
    uci commit dockerd
}

show_docker_registry_mirrors() {
    command -v docker >/dev/null 2>&1 || return 0

    mirrors="$(
        docker info 2>/dev/null | awk '
            /^ Registry Mirrors:/ {
                in_mirrors = 1
                next
            }
            in_mirrors && /^  [^ ]/ {
                print $1
                next
            }
            in_mirrors && !/^  / {
                exit
            }
        ' || true
    )"

    if [ -n "$mirrors" ]; then
        log "当前 Docker Registry Mirrors:"
        printf '%s\n' "$mirrors" | sed 's/^/    /'
    else
        warn "Docker daemon 未显示 Registry Mirrors"
    fi
}

wait_for_kspeeder() {
    max_wait="${1:-90}"
    waited=0

    while [ "$waited" -lt "$max_wait" ]; do
        "$KSPEEDER_BIN" health >/dev/null 2>&1 && return 0
        sleep 3
        waited=$((waited + 3))
    done

    "$KSPEEDER_BIN" health >/dev/null 2>&1
}

admin_port() {
    port="${KSPEEDER_ADMIN##*:}"
    [ -n "$port" ] || port="5003"
    printf '%s\n' "$port"
}

ensure_pkg ca-bundle || warn "安装 ca-bundle 失败，继续尝试安装 KSpeeder"
ensure_pkg dockerd || die "安装 dockerd 失败，请先检查软件源和设备空间"
ensure_pkg docker docker || die "安装 docker 客户端失败"
ensure_pkg docker-compose || die "安装 docker-compose 失败"

log "启动 Docker 服务"
command -v docker >/dev/null 2>&1 || die "docker 命令不可用"
start_docker || die "Docker 服务未正常运行"

ensure_ks_cli

log "安装 / 更新 KSpeeder（iStore增强同款 Docker 镜像加速）"
"$KSPEEDER_BIN" installer install \
    --force-docker \
    --yes \
    --listen "$KSPEEDER_LISTEN" \
    --admin "$KSPEEDER_ADMIN" \
    --cache-path "$KSPEEDER_CACHE_PATH"

ensure_registry_hosts
configure_openwrt_dockerd_mirror

log "设置 Docker 默认镜像加速: $KSPEEDER_MIRROR"
printf 'y\n' | "$KSPEEDER_BIN" installer set-default-mirror >/dev/null 2>&1 || warn "ks-cli 默认镜像设置失败，已尝试写入 OpenWrt dockerd UCI 配置"

if ! restart_docker; then
    die "Docker 重启失败，请检查 dockerd 配置"
fi

if wait_for_kspeeder 90; then
    log "KSpeeder 服务已就绪"
else
    warn "KSpeeder 健康检查未通过，下面是诊断信息："
    "$KSPEEDER_BIN" health --verbose >&2 || true
fi

show_docker_registry_mirrors

log "KSpeeder 安装完成"
log "管理地址: http://$(get_lan_ip):$(admin_port)"
log "Docker mirror: $KSPEEDER_MIRROR"
log "后续通过 Arcane 或 docker pull 拉取 Docker Hub 镜像时会优先走 KSpeeder"
