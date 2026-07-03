#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

ARCANE_DIR="${ARCANE_DIR:-/opt/arcane}"
ARCANE_PORT="${ARCANE_PORT:-3552}"
ARCANE_PROJECTS_DIR="${ARCANE_PROJECTS_DIR:-$ARCANE_DIR/projects}"
ARCANE_PUID="${ARCANE_PUID:-0}"
ARCANE_PGID="${ARCANE_PGID:-0}"
ARCANE_IMAGE="${ARCANE_IMAGE:-ghcr.io/getarcaneapp/manager:latest}"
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

start_docker() {
    if [ -x /etc/init.d/dockerd ]; then
        /etc/init.d/dockerd enable >/dev/null 2>&1 || true
        /etc/init.d/dockerd restart >/dev/null 2>&1 || /etc/init.d/dockerd start
        return 0
    fi

    if [ -x /etc/init.d/docker ]; then
        /etc/init.d/docker enable >/dev/null 2>&1 || true
        /etc/init.d/docker restart >/dev/null 2>&1 || /etc/init.d/docker start
        return 0
    fi

    die "没有找到 Docker 启动脚本，请确认 dockerd 已正确安装"
}

compose_up() {
    if docker compose version >/dev/null 2>&1; then
        (cd "$ARCANE_DIR" && docker compose up -d)
        return 0
    fi

    if command -v docker-compose >/dev/null 2>&1; then
        (cd "$ARCANE_DIR" && docker-compose up -d)
        return 0
    fi

    die "缺少 docker compose / docker-compose"
}

random_hex_32() {
    if command -v openssl >/dev/null 2>&1; then
        openssl rand -hex 32
        return 0
    fi

    if command -v od >/dev/null 2>&1; then
        od -An -N 32 -tx1 /dev/urandom | tr -d ' \n'
        printf '\n'
        return 0
    fi

    die "缺少 openssl 或 od，无法生成 Arcane 密钥"
}

get_lan_ip() {
    if command -v uci >/dev/null 2>&1; then
        ipaddr="$(uci -q get network.lan.ipaddr 2>/dev/null || true)"
        [ -n "$ipaddr" ] && {
            printf '%s\n' "$ipaddr"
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

check_supported_arch() {
    machine="$(uname -m 2>/dev/null || true)"
    case "$machine" in
        x86_64|amd64|aarch64|arm64|armv7l|armv7*|riscv64)
            log "检测到 Arcane 支持的架构: $machine"
            return 0
            ;;
    esac

    die "Arcane 官方容器镜像不支持当前架构: ${machine:-unknown}"
}

env_value() {
    key="$1"
    file="$2"
    [ -f "$file" ] || return 1
    grep "^$key=" "$file" | tail -n 1 | sed "s/^$key=//"
}

write_arcane_env() {
    env_file="$ARCANE_DIR/.env"
    app_url="$(env_value ARCANE_APP_URL "$env_file" 2>/dev/null || true)"
    encryption_key="$(env_value ENCRYPTION_KEY "$env_file" 2>/dev/null || true)"
    jwt_secret="$(env_value JWT_SECRET "$env_file" 2>/dev/null || true)"

    [ -n "$app_url" ] || app_url="${ARCANE_APP_URL:-http://$(get_lan_ip):$ARCANE_PORT}"
    [ -n "$encryption_key" ] || encryption_key="$(random_hex_32)"
    [ -n "$jwt_secret" ] || jwt_secret="$(random_hex_32)"

    cat > "$env_file" <<EOF
ARCANE_PORT=$ARCANE_PORT
ARCANE_APP_URL=$app_url
ARCANE_PROJECTS_DIR=$ARCANE_PROJECTS_DIR
ARCANE_PUID=$ARCANE_PUID
ARCANE_PGID=$ARCANE_PGID
ENCRYPTION_KEY=$encryption_key
JWT_SECRET=$jwt_secret
TZ=Asia/Shanghai
EOF
}

write_compose_file() {
    cat > "$ARCANE_DIR/compose.yaml" <<EOF
services:
  arcane:
    image: $ARCANE_IMAGE
    container_name: arcane
    ports:
      - "\${ARCANE_PORT:-3552}:3552"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - arcane-data:/app/data
      - \${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}:\${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}
    environment:
      - APP_URL=\${ARCANE_APP_URL}
      - PROJECTS_DIRECTORY=\${ARCANE_PROJECTS_DIR}
      - PUID=\${ARCANE_PUID:-0}
      - PGID=\${ARCANE_PGID:-0}
      - ENCRYPTION_KEY=\${ENCRYPTION_KEY}
      - JWT_SECRET=\${JWT_SECRET}
      - TZ=\${TZ:-Asia/Shanghai}
    restart: unless-stopped
    healthcheck:
      test: ["CMD", "/app/arcane", "health"]
      interval: 30s
      timeout: 5s
      retries: 3

volumes:
  arcane-data:
EOF
}

pkg_mgr="$(detect_pkg_mgr)"
case "$pkg_mgr" in
    apk|opkg) ;;
    *) die "没有检测到支持的软件包管理器" ;;
esac

check_supported_arch

ensure_pkg ca-bundle || warn "安装 ca-bundle 失败，继续尝试安装 Arcane"
ensure_pkg dockerd || die "安装 dockerd 失败，请先检查软件源和设备空间"
ensure_pkg docker docker || die "安装 docker 客户端失败"
ensure_pkg docker-compose || die "安装 docker-compose 失败"

log "启动 Docker 服务"
start_docker

command -v docker >/dev/null 2>&1 || die "docker 命令不可用"
docker info >/dev/null 2>&1 || die "Docker 服务未正常运行"

mkdir -p "$ARCANE_DIR" "$ARCANE_PROJECTS_DIR"
write_arcane_env
write_compose_file

log "启动 / 更新 Arcane 容器"
compose_up

log "Arcane 安装完成"
log "访问地址: $(env_value ARCANE_APP_URL "$ARCANE_DIR/.env")"
log "默认账号: arcane"
log "默认密码: arcane-admin"
log "首次登录后请立即修改默认密码"
