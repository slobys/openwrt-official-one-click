#!/bin/sh
set -eu

echo "[ERROR] KSpeeder 入口已移除。请重新安装新版 openwrt-easy 后使用菜单中的 Arcane 相关功能。"
echo "刷新命令:"
echo "wget -qO /usr/bin/openwrt-easy https://gitee.com/naiyou88/openwrt-official-one-click/raw/main/bootstrap.sh && chmod +x /usr/bin/openwrt-easy && RAW_BASE=https://gitee.com/naiyou88/openwrt-official-one-click/raw/main openwrt-easy"
exit 1
