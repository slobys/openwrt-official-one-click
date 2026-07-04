#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

pkg_is_installed() {
    pkg="$1"
    pkg_mgr="$(detect_pkg_mgr)"
    case "$pkg_mgr" in
        apk) apk info -e "$pkg" >/dev/null 2>&1 ;;
        opkg) opkg status "$pkg" 2>/dev/null | grep -q '^Status: .* installed' ;;
    esac
}

install_pkg() {
    pkg="$1"

    if pkg_is_installed "$pkg"; then
        log "已安装: $pkg"
        return 0
    fi

    log "安装: $pkg"
    pkg_install_one "$pkg"
}

install_optional_pkg() {
    pkg="$1"

    if pkg_is_installed "$pkg"; then
        log "已安装: $pkg"
        return 0
    fi

    log "尝试安装可选包: $pkg"
    pkg_install_one "$pkg" || warn "可选包安装失败或软件源不存在: $pkg"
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

    if wait_for_docker 5; then
        return 0
    fi

    "$init_script" restart || "$init_script" start || true
    if wait_for_docker 30; then
        return 0
    fi

    if [ -x "$init_script" ]; then
        "$init_script" stop >/dev/null 2>&1 || true
        "$init_script" uciadd >/dev/null 2>&1 || true
        "$init_script" start || true
    fi

    wait_for_docker 30
}

show_docker_status() {
    if ! command -v docker >/dev/null 2>&1; then
        warn "未检测到 docker 命令"
        return 0
    fi

    log "Docker 版本"
    docker version 2>&1 | sed 's/^/[docker] /' || true

    log "Docker 运行信息"
    docker info 2>&1 | sed 's/^/[docker] /' || true

    if docker compose version >/dev/null 2>&1; then
        log "Docker Compose"
        docker compose version 2>&1 | sed 's/^/[compose] /' || true
    elif command -v docker-compose >/dev/null 2>&1; then
        log "Docker Compose"
        docker-compose version 2>&1 | sed 's/^/[compose] /' || true
    else
        warn "未检测到 docker compose / docker-compose"
    fi
}

install_official_docker() {
    log "安装官方 OpenWrt Docker / Compose / LuCI Dockerman"
    log "不混用 iStoreOS 固件源，只使用当前 OpenWrt 软件源"

    pkg_update || warn "软件源更新失败，继续尝试安装 Docker"

    install_pkg dockerd || die "安装 dockerd 失败，请检查软件源、内核版本和剩余空间"
    install_pkg docker || die "安装 docker 客户端失败"
    install_pkg docker-compose || die "安装 docker-compose 失败"
    install_pkg luci-app-dockerman || die "安装 luci-app-dockerman 失败"
    install_optional_pkg ttyd
    install_optional_pkg ucode-mod-socket
    install_optional_pkg luci-lib-docker
    install_optional_pkg luci-i18n-dockerman-zh-cn

    if ! start_docker; then
        show_docker_status
        die "Docker 服务未正常运行"
    fi

    detach_docker_from_openwrt_network
    promote_dockerman_luci_menu
    reload_luci_menu
    show_docker_status

    log "官方 Docker 安装完成"
    log "LuCI 菜单已放到左侧一级「Docker」"
}

confirm_docker_uninstall() {
    [ "${DOCKER_UNINSTALL_CONFIRM:-0}" = "1" ] && return 0

    cat <<'EOF'
将卸载 Docker / Dockerd / Compose / LuCI Dockerman。
这会停止 Docker 服务，正在运行的容器会中断。
默认保留 Docker 数据目录和已有镜像/容器数据。

如确认卸载，请输入 yes:
EOF
    read answer || answer=""
    [ "$answer" = "yes" ]
}

confirm_docker_delete_data() {
    delete_data="${DOCKER_UNINSTALL_DELETE_DATA:-}"

    if [ -z "$delete_data" ] && [ "${DOCKER_UNINSTALL_CONFIRM:-0}" != "1" ]; then
        cat <<'EOF'

是否彻底删除 Docker 数据目录和已有镜像/容器数据？
  yes: 删除 /opt/docker 和 /var/lib/docker
  no : 只卸载 Docker 程序，保留数据目录
请输入 yes 或 no [默认 no]:
EOF
        read delete_answer || delete_answer=""
        if [ "$delete_answer" = "yes" ]; then
            delete_data="1"
        else
            delete_data="0"
        fi
    fi

    [ "$delete_data" = "1" ]
}

uninstall_official_docker() {
    confirm_docker_uninstall || die "已取消卸载 Docker"
    delete_docker_data=0
    confirm_docker_delete_data && delete_docker_data=1

    init_script="$(docker_init_script 2>/dev/null || true)"
    if [ -n "$init_script" ]; then
        "$init_script" stop >/dev/null 2>&1 || true
        "$init_script" disable >/dev/null 2>&1 || true
    fi

    pkg_mgr="$(detect_pkg_mgr)"
    case "$pkg_mgr" in
        apk)
            apk del luci-i18n-dockerman-zh-cn luci-app-dockerman docker-compose docker dockerd >/dev/null 2>&1 || true
            ;;
        opkg)
            opkg remove luci-i18n-dockerman-zh-cn luci-app-dockerman docker-compose docker dockerd >/dev/null 2>&1 || true
            ;;
    esac

    if [ "$delete_docker_data" = "1" ]; then
        warn "删除 Docker 数据目录: /opt/docker /var/lib/docker"
        rm -rf /opt/docker /var/lib/docker
    else
        log "已保留 Docker 数据目录: /opt/docker /var/lib/docker"
    fi

    remove_docker_detach_helper
    remove_luci_docker_parent
    reload_luci_menu
    log "Docker 卸载完成"
}

case "${1:-install}" in
    install|--install)
        install_official_docker
        ;;
    uninstall|--uninstall)
        uninstall_official_docker
        ;;
    status|--status)
        show_docker_status
        ;;
    *)
        die "未知参数: $1"
        ;;
esac
