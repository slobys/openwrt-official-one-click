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
ARCANE_NETWORK_MODE="${ARCANE_NETWORK_MODE:-host}"
ARCANE_DOCKER_IMAGE_PULL_TIMEOUT="${ARCANE_DOCKER_IMAGE_PULL_TIMEOUT:-${DOCKER_IMAGE_PULL_TIMEOUT:-}}"
ARCANE_REGISTRY_TIMEOUT="${ARCANE_REGISTRY_TIMEOUT:-${REGISTRY_TIMEOUT:-}}"
ARCANE_DOCKER_API_TIMEOUT="${ARCANE_DOCKER_API_TIMEOUT:-${DOCKER_API_TIMEOUT:-}}"
ARCANE_DOCKER_DATA_ROOT="${ARCANE_DOCKER_DATA_ROOT:-${DOCKER_DATA_ROOT:-auto}}"
DEFAULT_DOCKER_REGISTRY_MIRRORS="${DEFAULT_DOCKER_REGISTRY_MIRRORS:-https://docker.1ms.run https://docker.m.daocloud.io}"
DOCKER_REGISTRY_MIRRORS_MODE="${DOCKER_REGISTRY_MIRRORS_MODE:-auto}"
SCRIPT_MANAGED_DOCKER_REGISTRY_MIRRORS="${SCRIPT_MANAGED_DOCKER_REGISTRY_MIRRORS:-http://mirror.baidubce.com https://docker.1ms.run https://docker.m.daocloud.io https://docker.1panel.live https://registry.linkease.net:5443}"
DOCKER_DAEMON_PROXY="${DOCKER_DAEMON_PROXY:-}"
DOCKER_DAEMON_HTTP_PROXY="${DOCKER_DAEMON_HTTP_PROXY:-${DOCKER_HTTP_PROXY:-}}"
DOCKER_DAEMON_HTTPS_PROXY="${DOCKER_DAEMON_HTTPS_PROXY:-${DOCKER_HTTPS_PROXY:-}}"
DOCKER_DAEMON_NO_PROXY="${DOCKER_DAEMON_NO_PROXY:-${DOCKER_NO_PROXY:-localhost,127.0.0.1,::1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,.lan}}"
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

show_docker_diagnostics() {
    init_script="$(docker_init_script 2>/dev/null || true)"

    warn "Docker 启动失败，下面是诊断信息："

    if [ -n "$init_script" ]; then
        warn "$init_script status:"
        "$init_script" status >&2 || true
    fi

    if command -v docker >/dev/null 2>&1; then
        warn "docker info:"
        docker info 2>&1 | sed 's/^/[docker] /' >&2 || true
    fi

    if command -v logread >/dev/null 2>&1; then
        warn "最近 Docker 相关系统日志:"
        logread 2>/dev/null | grep -i 'dockerd\|docker\|containerd' | tail -n 60 >&2 || true
    fi

    if command -v dmesg >/dev/null 2>&1; then
        warn "最近内核日志:"
        dmesg 2>/dev/null | tail -n 40 >&2 || true
    fi
}

start_docker() {
    init_script="$(docker_init_script 2>/dev/null || true)"
    [ -n "$init_script" ] || die "没有找到 Docker 启动脚本，请确认 dockerd 已正确安装"

    "$init_script" enable >/dev/null 2>&1 || true

    if wait_for_docker 10; then
        return 0
    fi

    "$init_script" start || true
    if wait_for_docker 30; then
        return 0
    fi

    # dockerd 的 post-install 会执行 uciadd；如果当时服务已在运行，会提示
    # "Please stop dockerd service first" 并跳过。这里停服后补一次初始化。
    "$init_script" stop >/dev/null 2>&1 || true
    sleep 2
    "$init_script" uciadd >/dev/null 2>&1 || true
    "$init_script" start || true
    wait_for_docker 30
}

normalize_registry_mirror() {
    mirror="$1"

    while [ "${mirror%/}" != "$mirror" ]; do
        mirror="${mirror%/}"
    done

    case "$mirror" in
        http://*|https://*) printf '%s\n' "$mirror" ;;
        *) return 1 ;;
    esac
}

resolve_registry_mirrors() {
    mirrors="$1"

    case "$mirrors" in
        istore|istoreos)
            printf '%s\n' "http://mirror.baidubce.com"
            ;;
        cn|china)
            printf '%s\n' "$DEFAULT_DOCKER_REGISTRY_MIRRORS"
            ;;
        default|direct|foreign|global|proxy)
            printf '%s\n' "direct"
            ;;
        *)
            printf '%s\n' "$mirrors"
            ;;
    esac
}

is_bad_registry_mirror() {
    mirror="$1"

    case "$mirror" in
        *"<my-docker-mirror-host>"*|https://hub.docker.com|http://hub.docker.com|https://registry-1.docker.io|http://registry-1.docker.io)
            return 0
            ;;
    esac

    return 1
}

is_script_managed_registry_mirror() {
    mirror="$(normalize_registry_mirror "$1" 2>/dev/null || true)"
    [ -n "$mirror" ] || return 1

    for managed in $SCRIPT_MANAGED_DOCKER_REGISTRY_MIRRORS; do
        managed="$(normalize_registry_mirror "$managed" 2>/dev/null || true)"
        [ "$mirror" = "$managed" ] && return 0
    done

    return 1
}

show_docker_registry_mirrors() {
    command -v docker >/dev/null 2>&1 || return 0

    info="$(docker info 2>/dev/null || true)"
    [ -n "$info" ] || return 0

    mirrors="$(
        printf '%s\n' "$info" | awk '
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
        '
    )"

    if [ -n "$mirrors" ]; then
        log "当前 Docker Hub 镜像加速:"
        printf '%s\n' "$mirrors" | sed 's/^/    /'
    else
        warn "Docker daemon 未显示 Registry Mirrors；Docker Hub 镜像会直连官方源"
    fi
}

ensure_docker_registry_mirrors() {
    command -v uci >/dev/null 2>&1 || {
        warn "未检测到 uci，跳过 Docker 镜像加速配置"
        return 0
    }
    [ -f /etc/config/dockerd ] || {
        warn "未检测到 /etc/config/dockerd，跳过 Docker 镜像加速配置"
        return 0
    }

    custom="${DOCKER_REGISTRY_MIRRORS+x}"
    mirrors="$(resolve_registry_mirrors "${DOCKER_REGISTRY_MIRRORS:-}")"
    mode="$DOCKER_REGISTRY_MIRRORS_MODE"

    case "$mode" in
        auto|keep|append|replace) ;;
        *) die "DOCKER_REGISTRY_MIRRORS_MODE 只支持 auto、keep、append、replace" ;;
    esac

    uci -q show dockerd.globals >/dev/null 2>&1 || uci set dockerd.globals='globals'

    changed=0
    existing="$(uci -q get dockerd.globals.registry_mirrors 2>/dev/null || true)"

    case "$mirrors" in
        ""|0|off|false|none|direct)
            if [ "$mode" = "keep" ]; then
                log "保留当前 Docker registry 设置"
                show_docker_registry_mirrors
                return 0
            fi

            if [ "$mode" = "replace" ]; then
                uci -q delete dockerd.globals.registry_mirrors && changed=1 || true
                if [ "$changed" = "1" ]; then
                    log "清除 Docker Hub 镜像加速，改为直连官方 registry"
                    uci commit dockerd
                    init_script="$(docker_init_script 2>/dev/null || true)"
                    if [ -n "$init_script" ]; then
                        "$init_script" restart || true
                        if ! wait_for_docker 30; then
                            show_docker_diagnostics
                            die "清除 Docker 镜像加速后服务未正常运行"
                        fi
                    fi
                else
                    log "Docker Hub 镜像加速未配置，保持直连官方 registry"
                fi
                show_docker_registry_mirrors
                return 0
            fi

            if [ "$mode" = "auto" ] && [ -z "$custom" ] && [ -n "$existing" ]; then
                uci -q delete dockerd.globals.registry_mirrors && changed=1 || true
                if [ "$changed" = "1" ]; then
                    log "清除 Docker registry mirror，Arcane 部署项目时让 dockerd 走当前正常网络出口"
                    uci commit dockerd
                    init_script="$(docker_init_script 2>/dev/null || true)"
                    if [ -n "$init_script" ]; then
                        "$init_script" restart || true
                        if ! wait_for_docker 30; then
                            show_docker_diagnostics
                            die "清除 Docker 镜像加速后服务未正常运行"
                        fi
                    fi
                    show_docker_registry_mirrors
                    return 0
                fi
            fi

            log "Docker registry mirror 未配置；Arcane 部署项目会由宿主机 dockerd 直连官方 registry"
            show_docker_registry_mirrors
            return 0
            ;;
    esac

    if [ "$mode" = "replace" ]; then
        uci -q delete dockerd.globals.registry_mirrors && changed=1 || true
    fi

    if [ "$mode" = "keep" ] && [ -n "$existing" ]; then
        log "保留已有 Docker 镜像加速配置"
        show_docker_registry_mirrors
        return 0
    fi

    if [ "$mode" = "auto" ] && [ -z "$custom" ] && [ -n "$existing" ]; then
        has_bad=0
        for mirror in $existing; do
            if is_bad_registry_mirror "$mirror"; then
                uci -q del_list "dockerd.globals.registry_mirrors=$mirror" && changed=1 || true
                has_bad=1
            fi
        done

        if [ "$has_bad" = "0" ]; then
            log "保留已有 Docker 镜像加速配置；如仍然很慢，可设置 DOCKER_REGISTRY_MIRRORS_MODE=replace 强制替换"
            show_docker_registry_mirrors
            return 0
        fi
    fi

    for mirror in $(printf '%s\n' "$mirrors" | tr ',' ' '); do
        mirror="$(normalize_registry_mirror "$mirror" 2>/dev/null || true)"
        [ -n "$mirror" ] || continue

        uci_list_has dockerd.globals.registry_mirrors "$mirror" || {
            uci add_list "dockerd.globals.registry_mirrors=$mirror"
            changed=1
        }
    done

    if [ "$changed" != "1" ]; then
        show_docker_registry_mirrors
        return 0
    fi

    log "配置 Docker Hub 镜像加速"
    uci commit dockerd

    init_script="$(docker_init_script 2>/dev/null || true)"
    [ -n "$init_script" ] || return 0

    "$init_script" restart || true
    if ! wait_for_docker 30; then
        show_docker_diagnostics
        die "Docker 镜像加速配置后服务未正常运行"
    fi

    show_docker_registry_mirrors
}

show_docker_proxy_settings() {
    command -v docker >/dev/null 2>&1 || return 0

    info="$(docker info 2>/dev/null || true)"
    [ -n "$info" ] || return 0

    proxy_lines="$(printf '%s\n' "$info" | grep -E '^[[:space:]]*(HTTP Proxy|HTTPS Proxy|No Proxy):' || true)"
    if [ -n "$proxy_lines" ]; then
        log "当前 Docker daemon 代理:"
        printf '%s\n' "$proxy_lines" | sed 's/^/    /'
    else
        log "Docker daemon 未显示 HTTP/HTTPS 代理；镜像拉取将按 OpenWrt 本机默认路由/透明代理出网"
    fi
}

configure_docker_daemon_proxy() {
    command -v uci >/dev/null 2>&1 || {
        warn "未检测到 uci，跳过 Docker daemon 代理配置"
        return 0
    }
    [ -f /etc/config/dockerd ] || {
        warn "未检测到 /etc/config/dockerd，跳过 Docker daemon 代理配置"
        return 0
    }

    if [ -n "$DOCKER_DAEMON_PROXY" ]; then
        case "$DOCKER_DAEMON_PROXY" in
            direct|none|off|0|false)
                DOCKER_DAEMON_HTTP_PROXY=""
                DOCKER_DAEMON_HTTPS_PROXY=""
                ;;
            http://*|https://*)
                [ -n "$DOCKER_DAEMON_HTTP_PROXY" ] || DOCKER_DAEMON_HTTP_PROXY="$DOCKER_DAEMON_PROXY"
                [ -n "$DOCKER_DAEMON_HTTPS_PROXY" ] || DOCKER_DAEMON_HTTPS_PROXY="$DOCKER_DAEMON_PROXY"
                ;;
            *)
                die "DOCKER_DAEMON_PROXY 必须是 http(s):// 地址，或 direct/none/off"
                ;;
        esac
    fi

    changed=0
    if [ -n "$DOCKER_DAEMON_HTTP_PROXY" ] || [ -n "$DOCKER_DAEMON_HTTPS_PROXY" ]; then
        uci -q show dockerd.proxies >/dev/null 2>&1 || uci set dockerd.proxies='proxies'

        if [ -n "$DOCKER_DAEMON_HTTP_PROXY" ]; then
            [ "$(uci -q get dockerd.proxies.http_proxy 2>/dev/null || true)" = "$DOCKER_DAEMON_HTTP_PROXY" ] || {
                uci set "dockerd.proxies.http_proxy=$DOCKER_DAEMON_HTTP_PROXY"
                changed=1
            }
        fi

        if [ -n "$DOCKER_DAEMON_HTTPS_PROXY" ]; then
            [ "$(uci -q get dockerd.proxies.https_proxy 2>/dev/null || true)" = "$DOCKER_DAEMON_HTTPS_PROXY" ] || {
                uci set "dockerd.proxies.https_proxy=$DOCKER_DAEMON_HTTPS_PROXY"
                changed=1
            }
        fi

        if [ -n "$DOCKER_DAEMON_NO_PROXY" ]; then
            [ "$(uci -q get dockerd.proxies.no_proxy 2>/dev/null || true)" = "$DOCKER_DAEMON_NO_PROXY" ] || {
                uci set "dockerd.proxies.no_proxy=$DOCKER_DAEMON_NO_PROXY"
                changed=1
            }
        fi

        log "配置 Docker daemon 代理，用于 dockerd 拉取镜像"
    elif [ -n "$DOCKER_DAEMON_PROXY" ]; then
        uci -q delete dockerd.proxies.http_proxy && changed=1 || true
        uci -q delete dockerd.proxies.https_proxy && changed=1 || true
        uci -q delete dockerd.proxies.no_proxy && changed=1 || true
        log "清除 Docker daemon 代理，改为按 OpenWrt 本机默认网络出网"
    else
        show_docker_proxy_settings
        return 0
    fi

    if [ "$changed" = "1" ]; then
        uci commit dockerd
        init_script="$(docker_init_script 2>/dev/null || true)"
        if [ -n "$init_script" ]; then
            "$init_script" restart || true
            if ! wait_for_docker 30; then
                show_docker_diagnostics
                die "Docker daemon 代理配置后服务未正常运行"
            fi
        fi
    fi

    show_docker_proxy_settings
}

show_arcane_pull_path_notice() {
    log "Arcane 部署项目时通过 /var/run/docker.sock 调用宿主机 Docker Engine"
    log "镜像实际由 OpenWrt 本机 dockerd 拉取，会走 Docker daemon 的 registry/proxy 配置和本机默认网络出口"
}

docker_info_field() {
    key="$1"

    docker info 2>/dev/null | awk -F': ' -v key="$key" '
        {
            field = $1
            sub(/^[ \t]+/, "", field)
            if (field == key) {
                print $2
                exit
            }
        }
    '
}

mount_fs_type() {
    mount_point="$1"
    [ -r /proc/mounts ] || return 1

    awk -v mount_point="$mount_point" '$2 == mount_point { print $3; exit }' /proc/mounts
}

fs_supports_overlay2() {
    fs_type="$1"

    case "$fs_type" in
        ext2|ext3|ext4|xfs|btrfs) return 0 ;;
    esac

    return 1
}

arcane_docker_data_root_is_explicit() {
    case "$ARCANE_DOCKER_DATA_ROOT" in
        /*) return 0 ;;
    esac

    return 1
}

detect_arcane_docker_data_root() {
    preferred="$ARCANE_DOCKER_DATA_ROOT"

    case "$preferred" in
        ""|auto) ;;
        keep|current|off|0|false)
            return 1
            ;;
        /*)
            printf '%s\n' "$preferred"
            return 0
            ;;
        *)
            return 1
            ;;
    esac

    for mount_point in /opt /overlay; do
        fs_type="$(mount_fs_type "$mount_point" 2>/dev/null || true)"
        [ -n "$fs_type" ] || continue
        fs_supports_overlay2 "$fs_type" || continue

        printf '%s\n' "$mount_point/docker"
        return 0
    done

    return 1
}

docker_has_non_arcane_objects() {
    docker_ready || return 1

    non_arcane_containers="$(
        docker ps -a --format '{{.Names}}' 2>/dev/null |
            sed '/^$/d' |
            grep -v '^arcane$' || true
    )"
    [ -z "$non_arcane_containers" ] || return 0

    non_arcane_images="$(
        docker images --format '{{.Repository}}:{{.Tag}}' 2>/dev/null |
            sed '/^$/d' |
            grep -v "^$ARCANE_IMAGE$" |
            grep -v '^ghcr.io/getarcaneapp/manager:latest$' || true
    )"
    [ -z "$non_arcane_images" ] || return 0

    return 1
}

configure_docker_storage_for_arcane() {
    command -v uci >/dev/null 2>&1 || {
        warn "未检测到 uci，跳过 Docker 数据目录自动配置"
        return 0
    }
    [ -f /etc/config/dockerd ] || {
        warn "未检测到 /etc/config/dockerd，跳过 Docker 数据目录自动配置"
        return 0
    }

    case "$ARCANE_DOCKER_DATA_ROOT" in
        ""|auto|keep|current|off|0|false|/*) ;;
        *) die "ARCANE_DOCKER_DATA_ROOT 必须是绝对路径，或 auto/keep" ;;
    esac

    target_root="$(detect_arcane_docker_data_root || true)"
    [ -n "$target_root" ] || {
        warn "未找到适合 overlay2 的独立 ext4/xfs/btrfs 挂载点，保留当前 Docker 数据目录"
        return 0
    }

    current_root="$(uci -q get dockerd.globals.data_root 2>/dev/null || true)"
    if [ -z "$current_root" ] && docker_ready; then
        current_root="$(docker_info_field "Docker Root Dir" | sed -n '1p')"
    fi
    [ -n "$current_root" ] || current_root="/opt/docker"

    current_driver="$(uci -q get dockerd.globals.storage_driver 2>/dev/null || true)"
    if [ -z "$current_driver" ] && docker_ready; then
        current_driver="$(docker_info_field "Storage Driver" | sed -n '1p')"
    fi

    if [ "$current_root" = "$target_root" ] && [ "$current_driver" = "overlay2" ]; then
        log "Docker 数据目录已在合适位置: $target_root"
        return 0
    fi

    if docker_ready && docker_has_non_arcane_objects && ! arcane_docker_data_root_is_explicit; then
        warn "检测到 Docker 里已有非 Arcane 容器或镜像，避免影响现有项目，暂不自动切换 Docker 数据目录。"
        warn "如需强制指定新目录，可先备份/迁移现有容器后执行: ARCANE_DOCKER_DATA_ROOT=$target_root openwrt-easy --arcane"
        return 0
    fi

    if docker_ready && docker_has_non_arcane_objects && arcane_docker_data_root_is_explicit; then
        warn "已按 ARCANE_DOCKER_DATA_ROOT 强制切换 Docker 数据目录；旧目录里的现有容器/镜像不会自动迁移。"
    fi

    if [ "$current_root" != "$target_root" ] && [ -d "$current_root" ] && [ -n "$(ls -A "$current_root" 2>/dev/null || true)" ] && ! docker_ready && ! arcane_docker_data_root_is_explicit; then
        warn "Docker 当前不可用，且 $current_root 已有数据；为避免误切换，暂不自动修改 Docker 数据目录。"
        warn "确认不需要旧数据后，可手动清理旧目录，再重新执行 Arcane 安装。"
        return 0
    fi

    mkdir -p "$target_root"
    uci -q show dockerd.globals >/dev/null 2>&1 || uci set dockerd.globals='globals'
    uci set "dockerd.globals.data_root=$target_root"
    uci set "dockerd.globals.storage_driver=overlay2"
    uci commit dockerd

    init_script="$(docker_init_script 2>/dev/null || true)"
    if [ -n "$init_script" ] && docker_ready; then
        "$init_script" stop >/dev/null 2>&1 || true
        sleep 2
    fi

    log "已配置 Docker 数据目录: $target_root"
    log "已配置 Docker 存储驱动: overlay2"
    if [ "$current_root" != "$target_root" ] && [ -d "$current_root" ]; then
        warn "旧 Docker 数据目录仍保留在 $current_root；确认新 Arcane 正常后，可按需手动清理旧目录释放空间。"
    fi
}

kb_to_mb() {
    kb="$1"

    case "$kb" in
        ''|*[!0-9]*) printf '%s\n' "$kb" ;;
        *) printf '%s\n' $(( (kb + 1023) / 1024 )) ;;
    esac
}

show_docker_storage_notice() {
    command -v docker >/dev/null 2>&1 || return 0
    docker info >/dev/null 2>&1 || return 0

    storage_driver="$(docker_info_field "Storage Driver" | sed -n '1p')"
    docker_root="$(docker_info_field "Docker Root Dir" | sed -n '1p')"
    backing_fs="$(docker_info_field "Backing Filesystem" | sed -n '1p')"
    [ -n "$docker_root" ] || return 0

    df_line="$(df -k "$docker_root" 2>/dev/null | awk 'NR==2 {print $1 " " $4}')"
    df_device="$(printf '%s\n' "$df_line" | awk '{print $1}')"
    df_avail_kb="$(printf '%s\n' "$df_line" | awk '{print $2}')"
    df_avail_mb="$(kb_to_mb "$df_avail_kb")"

    log "Docker 存储驱动: ${storage_driver:-未知}"
    log "Docker 数据目录: $docker_root"
    [ -n "$backing_fs" ] && log "Docker 底层文件系统: $backing_fs"
    [ -n "$df_device" ] && [ -n "$df_avail_mb" ] && log "Docker 所在分区: $df_device，可用约 ${df_avail_mb}MB"

    if [ "$storage_driver" = "vfs" ]; then
        warn "检测到 Docker 正在使用 vfs 存储驱动；vfs 不共享镜像层，安装项目会明显虚胖，NPM 这类大镜像更容易报 no space left on device。"
        if [ -d "$docker_root/vfs" ]; then
            vfs_kb="$(du -sk "$docker_root/vfs" 2>/dev/null | awk '{print $1}')"
            vfs_mb="$(kb_to_mb "$vfs_kb")"
            [ -n "$vfs_mb" ] && warn "$docker_root/vfs 当前约 ${vfs_mb}MB，这是项目删除后空间不完全回落的常见来源。"
        fi
    fi

    case "$df_device" in
        overlayfs:/overlay|overlay|/overlay)
            warn "Docker 数据目录仍在 OpenWrt 根 overlay 上，不是独立 ext4/xfs 分区；建议先用菜单 2 扩容 overlay，或把独立 ext4 分区挂载到 /opt/docker 后再部署大项目。"
            ;;
    esac

    case "$df_avail_kb" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$df_avail_kb" -lt 4194304 ]; then
                warn "Docker 所在分区可用空间不足 4GB；拉取 Nginx Proxy Manager 等镜像时，下载包、解压 layer、注册 layer 会同时占用临时空间。"
            fi
            ;;
    esac
}

firewall_zone_sections() {
    zone_name="$1"

    command -v uci >/dev/null 2>&1 || return 1

    found=0
    for section in $(uci -q show firewall | sed -n 's/^\(firewall\.[^=]*\)=zone$/\1/p'); do
        name="$(uci -q get "$section.name" 2>/dev/null || true)"
        if [ "$name" = "$zone_name" ]; then
            printf '%s\n' "$section"
            found=1
        fi
    done

    [ "$found" = "1" ]
}

firewall_zone_section() {
    firewall_zone_sections "$1" | sed -n '1p'
}

merge_uci_list_values() {
    dest_key="$1"
    src_key="$2"

    values="$(uci -q get "$src_key" 2>/dev/null || true)"
    for value in $values; do
        uci_list_has "$dest_key" "$value" || {
            uci add_list "$dest_key=$value"
            changed=1
        }
    done
}

normalize_docker_firewall_zones() {
    sections="$(firewall_zone_sections docker 2>/dev/null || true)"
    keep="$(printf '%s\n' "$sections" | sed '/^$/d' | sed -n '1p')"
    [ -n "$keep" ] || return 0

    while [ "$(printf '%s\n' "$sections" | sed '/^$/d' | wc -l)" -gt 1 ]; do
        dupe="$(printf '%s\n' "$sections" | sed '/^$/d' | tail -n 1)"
        [ -n "$dupe" ] && [ "$dupe" != "$keep" ] || break

        warn "检测到重复 Docker 防火墙 zone: $dupe，合并到 $keep"
        merge_uci_list_values "$keep.network" "$dupe.network"
        merge_uci_list_values "$keep.subnet" "$dupe.subnet"
        uci delete "$dupe"
        changed=1

        sections="$(firewall_zone_sections docker 2>/dev/null || true)"
    done
}

firewall_forwarding_exists() {
    src="$1"
    dest="$2"

    command -v uci >/dev/null 2>&1 || return 1

    for section in $(uci -q show firewall | sed -n 's/^\(firewall\.[^=]*\)=forwarding$/\1/p'); do
        found_src="$(uci -q get "$section.src" 2>/dev/null || true)"
        found_dest="$(uci -q get "$section.dest" 2>/dev/null || true)"
        [ "$found_src" = "$src" ] && [ "$found_dest" = "$dest" ] && return 0
    done

    return 1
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

uci_set_if_needed() {
    key="$1"
    value="$2"

    [ "$(uci -q get "$key" 2>/dev/null || true)" = "$value" ] && return 1
    uci set "$key=$value"
    return 0
}

ensure_docker_lan_firewall() {
    command -v uci >/dev/null 2>&1 || {
        warn "未检测到 uci，跳过 Docker LAN 防火墙配置"
        return 0
    }
    [ -x /etc/init.d/firewall ] || {
        warn "未检测到 firewall init 脚本，跳过 Docker LAN 防火墙配置"
        return 0
    }

    changed=0
    normalize_docker_firewall_zones
    zone="$(firewall_zone_section docker 2>/dev/null || true)"

    if [ -z "$zone" ]; then
        zone="firewall.$(uci add firewall zone)"
        uci set "$zone.name=docker"
        uci set "$zone.input=ACCEPT"
        uci set "$zone.output=ACCEPT"
        uci set "$zone.forward=ACCEPT"
        uci add_list "$zone.device=docker0"
        changed=1
    else
        uci_set_if_needed "$zone.input" ACCEPT && changed=1
        uci_set_if_needed "$zone.output" ACCEPT && changed=1
        uci_set_if_needed "$zone.forward" ACCEPT && changed=1
    fi

    while uci_list_has "$zone.network" docker; do
        uci del_list "$zone.network=docker" 2>/dev/null || uci -q delete "$zone.network" || true
        changed=1
    done

    uci_list_has "$zone.device" docker0 || {
        uci add_list "$zone.device=docker0"
        changed=1
    }

    for docker_bridge in $(ip -o link show 2>/dev/null | sed -n 's/^[0-9][0-9]*: \(br-[0-9a-f][0-9a-f]*\):.*/\1/p'); do
        uci_list_has "$zone.device" "$docker_bridge" || {
            uci add_list "$zone.device=$docker_bridge"
            changed=1
        }
    done

    # Docker Compose 会创建 br-xxxx 这类独立 bridge。按 172.16/12 纳入
    # docker zone，LAN -> docker 转发才能覆盖这些动态网络。
    uci_list_has "$zone.subnet" "172.16.0.0/12" || {
        uci add_list "$zone.subnet=172.16.0.0/12"
        changed=1
    }

    if ! firewall_forwarding_exists lan docker; then
        forwarding="firewall.$(uci add firewall forwarding)"
        uci set "$forwarding.src=lan"
        uci set "$forwarding.dest=docker"
        changed=1
    fi

    if [ "$changed" = "1" ]; then
        log "放行 LAN 到 Docker bridge 的访问"
        uci commit firewall
        /etc/init.d/firewall restart >/dev/null 2>&1 || /etc/init.d/firewall reload >/dev/null 2>&1 || true
    fi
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

has_random_hex_tool() {
    command -v openssl >/dev/null 2>&1 && return 0
    command -v od >/dev/null 2>&1 && return 0
    command -v hexdump >/dev/null 2>&1 && return 0
    command -v dd >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1 && command -v awk >/dev/null 2>&1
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

    if command -v hexdump >/dev/null 2>&1; then
        hexdump -v -n 32 -e '1/1 "%02x"' /dev/urandom
        printf '\n'
        return 0
    fi

    if command -v dd >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1 && command -v awk >/dev/null 2>&1; then
        dd if=/dev/urandom bs=32 count=1 2>/dev/null | sha256sum | awk '{print $1}'
        return 0
    fi

    die "缺少 openssl、od、hexdump 或 sha256sum，无法生成 Arcane 密钥"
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

normalize_arcane_app_url() {
    url="$1"
    [ -n "$url" ] || return 0

    case "$url" in
        http://*/*:*|https://*/*:*)
            scheme="${url%%://*}"
            rest="${url#*://}"
            host="${rest%%/*}"
            cidr_port="${rest#*/}"
            case "$host" in
                *.*.*.*)
                    case "$cidr_port" in
                        *:*)
                            printf '%s://%s:%s\n' "$scheme" "$host" "${cidr_port#*:}"
                            return 0
                            ;;
                    esac
                    ;;
            esac
            ;;
    esac

    printf '%s\n' "$url"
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
    docker_image_pull_timeout="${ARCANE_DOCKER_IMAGE_PULL_TIMEOUT:-$(env_value DOCKER_IMAGE_PULL_TIMEOUT "$env_file" 2>/dev/null || true)}"
    registry_timeout="${ARCANE_REGISTRY_TIMEOUT:-$(env_value REGISTRY_TIMEOUT "$env_file" 2>/dev/null || true)}"
    docker_api_timeout="${ARCANE_DOCKER_API_TIMEOUT:-$(env_value DOCKER_API_TIMEOUT "$env_file" 2>/dev/null || true)}"

    [ -n "$app_url" ] || app_url="${ARCANE_APP_URL:-http://$(get_lan_ip):$ARCANE_PORT}"
    app_url="$(normalize_arcane_app_url "$app_url")"
    [ -n "$encryption_key" ] || encryption_key="$(random_hex_32)"
    [ -n "$jwt_secret" ] || jwt_secret="$(random_hex_32)"
    [ -n "$docker_image_pull_timeout" ] || docker_image_pull_timeout="3600"
    [ -n "$registry_timeout" ] || registry_timeout="300"
    [ -n "$docker_api_timeout" ] || docker_api_timeout="300"

    cat > "$env_file" <<EOF
ARCANE_PORT=$ARCANE_PORT
ARCANE_APP_URL=$app_url
ARCANE_PROJECTS_DIR=$ARCANE_PROJECTS_DIR
ARCANE_PUID=$ARCANE_PUID
ARCANE_PGID=$ARCANE_PGID
ENCRYPTION_KEY=$encryption_key
JWT_SECRET=$jwt_secret
DOCKER_IMAGE_PULL_TIMEOUT=$docker_image_pull_timeout
REGISTRY_TIMEOUT=$registry_timeout
DOCKER_API_TIMEOUT=$docker_api_timeout
TZ=Asia/Shanghai
EOF
}

write_compose_file() {
    case "$ARCANE_NETWORK_MODE" in
        host|bridge) ;;
        *) die "ARCANE_NETWORK_MODE 只支持 host 或 bridge" ;;
    esac

    if [ "$ARCANE_NETWORK_MODE" = "host" ]; then
        cat > "$ARCANE_DIR/compose.yaml" <<EOF
services:
  arcane:
    image: $ARCANE_IMAGE
    container_name: arcane
    network_mode: host
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - arcane-data:/app/data
      - \${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}:\${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}
    environment:
      - APP_URL=\${ARCANE_APP_URL}
      - PORT=\${ARCANE_PORT:-3552}
      - PROJECTS_DIRECTORY=\${ARCANE_PROJECTS_DIR}
      - PUID=\${ARCANE_PUID:-0}
      - PGID=\${ARCANE_PGID:-0}
      - ENCRYPTION_KEY=\${ENCRYPTION_KEY}
      - JWT_SECRET=\${JWT_SECRET}
      - DOCKER_IMAGE_PULL_TIMEOUT=\${DOCKER_IMAGE_PULL_TIMEOUT:-3600}
      - REGISTRY_TIMEOUT=\${REGISTRY_TIMEOUT:-300}
      - DOCKER_API_TIMEOUT=\${DOCKER_API_TIMEOUT:-300}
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
        return 0
    fi

    cat > "$ARCANE_DIR/compose.yaml" <<EOF
services:
  arcane:
    image: $ARCANE_IMAGE
    container_name: arcane
    ports:
      - "\${ARCANE_PORT:-3552}:\${ARCANE_PORT:-3552}"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - arcane-data:/app/data
      - \${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}:\${ARCANE_PROJECTS_DIR:-$ARCANE_PROJECTS_DIR}
    environment:
      - APP_URL=\${ARCANE_APP_URL}
      - PORT=\${ARCANE_PORT:-3552}
      - PROJECTS_DIRECTORY=\${ARCANE_PROJECTS_DIR}
      - PUID=\${ARCANE_PUID:-0}
      - PGID=\${ARCANE_PGID:-0}
      - ENCRYPTION_KEY=\${ENCRYPTION_KEY}
      - JWT_SECRET=\${JWT_SECRET}
      - DOCKER_IMAGE_PULL_TIMEOUT=\${DOCKER_IMAGE_PULL_TIMEOUT:-3600}
      - REGISTRY_TIMEOUT=\${REGISTRY_TIMEOUT:-300}
      - DOCKER_API_TIMEOUT=\${DOCKER_API_TIMEOUT:-300}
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

http_probe() {
    url="$1"

    if command -v curl >/dev/null 2>&1; then
        curl -fsS --max-time 5 "$url" >/dev/null 2>&1
        return $?
    fi

    if command -v wget >/dev/null 2>&1; then
        wget -q -T 5 -O /dev/null "$url" >/dev/null 2>&1
        return $?
    fi

    return 2
}

wait_for_arcane_local() {
    max_wait="${1:-60}"
    waited=0

    while [ "$waited" -lt "$max_wait" ]; do
        http_probe "http://127.0.0.1:$ARCANE_PORT/api/health" && return 0
        http_probe "http://127.0.0.1:$ARCANE_PORT/" && return 0
        sleep 3
        waited=$((waited + 3))
    done

    http_probe "http://127.0.0.1:$ARCANE_PORT/api/health" || http_probe "http://127.0.0.1:$ARCANE_PORT/"
}

show_arcane_diagnostics() {
    warn "Arcane 本机访问检查失败，下面是诊断信息："

    if command -v docker >/dev/null 2>&1; then
        warn "docker ps:"
        docker ps --filter "name=arcane" >&2 || true

        warn "Arcane 容器日志:"
        docker logs --tail 80 arcane 2>&1 | sed 's/^/[arcane] /' >&2 || true
    fi

    if command -v ss >/dev/null 2>&1; then
        warn "端口监听:"
        ss -lntp 2>/dev/null | grep ":$ARCANE_PORT" >&2 || true
    elif command -v netstat >/dev/null 2>&1; then
        warn "端口监听:"
        netstat -lntp 2>/dev/null | grep ":$ARCANE_PORT" >&2 || true
    fi

    if command -v logread >/dev/null 2>&1; then
        warn "最近 Arcane / Docker 相关系统日志:"
        logread 2>/dev/null | grep -i 'arcane\|dockerd\|docker\|containerd' | tail -n 80 >&2 || true
    fi
}

install_arcane_luci_entry() {
    menu_dir="/usr/share/luci/menu.d"
    luci_static_dir="/www/luci-static/resources"
    view_dir="$luci_static_dir/view/arcane"
    menu_file="$menu_dir/luci-app-arcane.json"
    view_file="$view_dir/overview.js"

    if [ ! -d "$menu_dir" ] || [ ! -d "$luci_static_dir" ]; then
        warn "未检测到 LuCI 资源目录，跳过 Arcane LuCI 入口"
        return 0
    fi

    mkdir -p "$view_dir"

    cat > "$menu_file" <<'EOF'
{
  "admin/arcane": {
    "title": "Arcane",
    "order": 35,
    "action": {
      "type": "view",
      "path": "arcane/overview"
    }
  }
}
EOF

    cat > "$view_file" <<EOF
'use strict';
'require view';

function arcaneUrl() {
    var host = window.location.hostname || '$(get_lan_ip)';

    if (host.indexOf(':') !== -1 && host.charAt(0) !== '[')
        host = '[' + host + ']';

    return 'http://' + host + ':$ARCANE_PORT/';
}

return view.extend({
    render: function() {
        var url = arcaneUrl();

        return E('div', { 'class': 'cbi-map' }, [
            E('h2', {}, [ _('Arcane') ]),
            E('div', { 'class': 'cbi-section' }, [
                E('p', {}, [
                    E('a', {
                        'class': 'btn cbi-button cbi-button-apply',
                        'href': url,
                        'target': '_blank',
                        'rel': 'noopener'
                    }, [ _('Open Arcane') ])
                ]),
                E('iframe', {
                    'src': url,
                    'style': 'width:100%;min-height:72vh;border:1px solid #ddd;border-radius:4px;background:#fff;',
                    'loading': 'eager'
                })
            ])
        ]);
    },

    handleSaveApply: null,
    handleSave: null,
    handleReset: null
});
EOF

    remove_luci_docker_parent
    reload_luci_menu
}

remove_arcane_luci_entry() {
    menu_file="/usr/share/luci/menu.d/luci-app-arcane.json"
    view_file="/www/luci-static/resources/view/arcane/overview.js"
    view_dir="/www/luci-static/resources/view/arcane"

    rm -f "$menu_file" "$view_file"
    rmdir "$view_dir" 2>/dev/null || true
    remove_luci_docker_parent
    reload_luci_menu
}

compose_down() {
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        if [ -f "$ARCANE_DIR/compose.yaml" ] || [ -f "$ARCANE_DIR/docker-compose.yml" ] || [ -f "$ARCANE_DIR/docker-compose.yaml" ]; then
            if docker compose version >/dev/null 2>&1; then
                (cd "$ARCANE_DIR" && docker compose down)
                return 0
            fi

            if command -v docker-compose >/dev/null 2>&1; then
                (cd "$ARCANE_DIR" && docker-compose down)
                return 0
            fi
        fi

        docker rm -f arcane >/dev/null 2>&1 || true
        return 0
    fi

    return 1
}

uninstall_arcane() {
    delete_data="${ARCANE_UNINSTALL_DELETE_DATA:-}"

    echo "================================================"
    echo " Arcane 卸载"
    echo "================================================"
    echo
    echo "将移除: Arcane 管理面板容器、Arcane LuCI 入口。"
    echo "不会卸载 Docker，也不会删除其它容器/项目。"
    echo
    printf "确认卸载 Arcane 请输入 yes: "
    read CONFIRM
    CONFIRM="$(echo "$CONFIRM" | tr 'a-z' 'A-Z')"
    [ "$CONFIRM" = "YES" ] || die "已取消"

    if [ -z "$delete_data" ]; then
        echo
        echo "是否彻底删除 Arcane 配置、volume 和镜像缓存？"
        echo "  yes: 删除 /opt/arcane、arcane_arcane-data、$ARCANE_IMAGE"
        echo "  no : 只删除 Arcane 容器和 LuCI 入口，保留数据和镜像缓存"
        printf "请输入 yes 或 no [默认 no]: "
        read DELETE_CONFIRM
        DELETE_CONFIRM="$(echo "$DELETE_CONFIRM" | tr 'a-z' 'A-Z')"
        if [ "$DELETE_CONFIRM" = "YES" ]; then
            delete_data="1"
        else
            delete_data="0"
        fi
    fi

    if command -v docker >/dev/null 2>&1; then
        if ! docker info >/dev/null 2>&1; then
            init_script="$(docker_init_script 2>/dev/null || true)"
            [ -n "$init_script" ] && "$init_script" start >/dev/null 2>&1 || true
            wait_for_docker 20 >/dev/null 2>&1 || true
        fi

        log "停止并移除 Arcane 容器"
        if ! compose_down; then
            warn "Docker 当前不可用，跳过容器移除；LuCI 入口仍会被移除"
        fi

        if [ "$delete_data" = "1" ]; then
            log "删除 Arcane Docker volume"
            docker volume rm arcane_arcane-data >/dev/null 2>&1 || true
        fi

        if [ "${ARCANE_UNINSTALL_DELETE_IMAGE:-$delete_data}" = "1" ]; then
            log "删除 Arcane 镜像缓存: $ARCANE_IMAGE"
            docker image rm "$ARCANE_IMAGE" >/dev/null 2>&1 || true
        fi
    else
        warn "未检测到 docker 命令，跳过容器移除"
    fi

    log "移除 Arcane LuCI 入口"
    remove_arcane_luci_entry

    if [ "$delete_data" = "1" ]; then
        log "删除 Arcane 配置目录: $ARCANE_DIR"
        rm -rf "$ARCANE_DIR"
    else
        log "保留 Arcane 配置目录: $ARCANE_DIR"
        log "如需彻底删除配置、volume 和镜像缓存，可执行: ARCANE_UNINSTALL_DELETE_DATA=1 openwrt-easy --arcane-uninstall"
    fi

    log "Arcane 卸载完成"
}

case "${1:-}" in
    --uninstall)
        uninstall_arcane
        exit 0
        ;;
    ""|--install|--update) ;;
    *) die "未知 Arcane 参数: $1" ;;
esac

pkg_mgr="$(detect_pkg_mgr)"
case "$pkg_mgr" in
    apk|opkg) ;;
    *) die "没有检测到支持的软件包管理器" ;;
esac

check_supported_arch

ensure_pkg ca-bundle || warn "安装 ca-bundle 失败，继续尝试安装 Arcane"
if ! has_random_hex_tool; then
    ensure_pkg openssl-util openssl || ensure_pkg coreutils-od od || warn "安装密钥生成工具失败，稍后继续检测本机可用工具"
fi
ensure_pkg dockerd || die "安装 dockerd 失败，请先检查软件源和设备空间"
ensure_pkg docker docker || die "安装 docker 客户端失败"
ensure_pkg docker-compose || die "安装 docker-compose 失败"

configure_docker_storage_for_arcane

log "启动 Docker 服务"
command -v docker >/dev/null 2>&1 || die "docker 命令不可用"
if ! start_docker; then
    show_docker_diagnostics
    die "Docker 服务未正常运行，请根据上面的日志排查内核模块、空间或 dockerd 配置"
fi
show_arcane_pull_path_notice
show_docker_storage_notice
configure_docker_daemon_proxy
ensure_docker_registry_mirrors
ensure_docker_lan_firewall
ensure_docker_openwrt_network

mkdir -p "$ARCANE_DIR" "$ARCANE_PROJECTS_DIR"
write_arcane_env
write_compose_file

log "启动 / 更新 Arcane 容器"
log "Arcane Docker 网络模式: $ARCANE_NETWORK_MODE"
compose_up

log "等待 Arcane Web 服务就绪"
if wait_for_arcane_local 90; then
    log "Arcane 本机端口已响应"
else
    show_arcane_diagnostics
    warn "Arcane 容器已启动，但 OpenWrt 本机访问 127.0.0.1:$ARCANE_PORT 未响应，请根据上面的日志继续排查"
fi

log "安装 / 更新 Arcane LuCI 入口"
install_arcane_luci_entry

log "Arcane 安装完成"
log "访问地址: $(env_value ARCANE_APP_URL "$ARCANE_DIR/.env")"
log "LuCI 入口: Arcane"
log "默认账号: arcane"
log "默认密码: arcane-admin"
log "首次登录后请立即修改默认密码"
