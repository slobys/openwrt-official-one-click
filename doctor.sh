#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

echo "================ 系统信息 ================"
[ -f /etc/openwrt_release ] && cat /etc/openwrt_release || true
echo
echo "包管理器: $(detect_pkg_mgr)"
if command -v apk >/dev/null 2>&1; then
    echo "APK 架构: $(apk --print-arch 2>/dev/null || true)"
fi
echo
echo "空间:"
df -h
echo
echo "挂载:"
mount | grep -E ' on / | on /overlay ' || true

if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    echo
    echo "Docker:"
    docker info --format 'Docker Root Dir: {{.DockerRootDir}}' 2>/dev/null || docker info 2>/dev/null | grep 'Docker Root Dir' || true
    docker_root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
    if [ -n "$docker_root" ]; then
        echo
        echo "Docker 数据目录所在分区:"
        df -h "$docker_root" 2>/dev/null || true
        echo
        echo "Docker 空间占用:"
        docker system df 2>/dev/null || true
        echo
        echo "Docker 目录大小:"
        du -sh "$docker_root" 2>/dev/null || true
        [ -d /opt/arcane ] && du -sh /opt/arcane 2>/dev/null || true
    fi
fi
