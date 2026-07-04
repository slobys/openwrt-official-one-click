#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

usage() {
    cat <<'EOF'
用法:
  sh menu.sh
  sh menu.sh --init
  sh menu.sh --expand-overlay
  sh menu.sh --istore
  sh menu.sh --docker
  sh menu.sh --docker-uninstall
  sh menu.sh --arcane
  sh menu.sh --arcane-uninstall
  sh menu.sh --argon
  sh menu.sh --doctor
EOF
}

run_action() {
    action="$1"
    case "$action" in
        --init) run_script system-init.sh ;;
        --expand-overlay) run_script expand-overlay.sh ;;
        --istore) run_script istore.sh ;;
        --docker) run_script docker.sh ;;
        --docker-uninstall) run_script docker.sh --uninstall ;;
        --arcane) run_script arcane.sh ;;
        --arcane-uninstall) run_script arcane.sh --uninstall ;;
        --argon) run_script theme-argon.sh ;;
        --doctor) run_script doctor.sh ;;
        --help|-h) usage ;;
        *) die "未知参数: $action" ;;
    esac
}

docker_arcane_menu() {
    while :; do
        cat <<'EOF'

================ Docker / Arcane 管理 ================
1. 安装 / 更新官方 OpenWrt Docker（含 LuCI Dockerman）
2. 一键安装 / 更新 Arcane（含 LuCI 入口）
3. 卸载 Arcane（保留 Docker 和其它容器）
4. 卸载 Docker（会停止容器，默认保留数据）
5. 查看 Docker 状态
0. 返回上级菜单
======================================================
EOF
        printf "请输入选项 [0-5]: "
        read docker_choice
        case "$docker_choice" in
            1) run_script docker.sh ;;
            2) run_script arcane.sh ;;
            3) run_script arcane.sh --uninstall ;;
            4) run_script docker.sh --uninstall ;;
            5) run_script docker.sh --status ;;
            0) return 0 ;;
            *) warn "无效选项" ;;
        esac
        printf "\n按回车键返回 Docker / Arcane 菜单..."
        read _
    done
}

if [ "$#" -gt 0 ]; then
    run_action "$1"
    exit 0
fi

while :; do
    cat <<'EOF'

================ OpenWrt 官方原版一键助手 ================
1. 基础初始化（时区 / 中文界面 / SFTP / 常用下载工具）
2. 自定义 overlay 扩容
3. 安装 / 更新 iStore 软件中心
4. Docker / Arcane 管理
5. 安装 Argon 主题
6. 查看系统信息
0. 退出
===========================================================
EOF
    printf "请输入选项 [0-6]: "
    read choice
    case "$choice" in
        1) run_script system-init.sh ;;
        2) run_script expand-overlay.sh ;;
        3) run_script istore.sh ;;
        4) docker_arcane_menu ;;
        5) run_script theme-argon.sh ;;
        6) run_script doctor.sh ;;
        0) exit 0 ;;
        *) warn "无效选项" ;;
    esac
    printf "\n按回车键返回菜单..."
    read _
done
