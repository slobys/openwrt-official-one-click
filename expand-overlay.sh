#!/bin/sh
set -eu

DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

parse_size_mb() {
    input="$1"
    max_mb="$2"
    default_mb="$3"

    [ -n "$input" ] || input="$default_mb"
    input_lower="$(echo "$input" | tr 'A-Z' 'a-z')"

    case "$input_lower" in
        all)
            printf '%s\n' "$max_mb"
            ;;
        *g)
            num="$(echo "$input_lower" | sed 's/g$//')"
            echo "$num" | grep -qE '^[0-9]+$' || die "大小格式不正确，例如 4G"
            printf '%s\n' "$((num * 1024))"
            ;;
        *m)
            num="$(echo "$input_lower" | sed 's/m$//')"
            echo "$num" | grep -qE '^[0-9]+$' || die "大小格式不正确，例如 4096M"
            printf '%s\n' "$num"
            ;;
        *)
            echo "$input_lower" | grep -qE '^[0-9]+$' || die "大小格式不正确，请输入 4G、4096M 或 all"
            printf '%s\n' "$input_lower"
            ;;
    esac
}

split_partition_device() {
    part="$1"

    case "$part" in
        /dev/mmcblk*p[0-9]*|/dev/nvme*n*p[0-9]*)
            DISK="${part%p[0-9]*}"
            PART_NUM="${part##*p}"
            ;;
        /dev/sd[abcdefghijklmnopqrstuvwxyz][0-9]*|/dev/vd[abcdefghijklmnopqrstuvwxyz][0-9]*|/dev/xvd[abcdefghijklmnopqrstuvwxyz][0-9]*)
            DISK="$(echo "$part" | sed 's/[0-9][0-9]*$//')"
            PART_NUM="$(echo "$part" | sed 's/.*[^0-9]//')"
            ;;
        *)
            return 1
            ;;
    esac

    [ -b "$DISK" ] && [ -n "$PART_NUM" ]
}

resize_existing_overlay_partition() {
    overlay_part="$1"

    split_partition_device "$overlay_part" || die "无法解析 overlay 分区设备: $overlay_part"
    [ -b "$overlay_part" ] || die "overlay 分区不存在: $overlay_part"

    echo "检测到 /overlay 已经是独立磁盘分区，进入继续扩容模式。"
    echo "overlay 分区: $overlay_part"
    echo "所在磁盘: $DISK"
    echo

    echo "[3/9] 安装扩容所需工具"
    pkg_update || warn "软件源更新失败，继续尝试安装工具"
    for pkg in block-mount e2fsprogs kmod-fs-ext4 parted; do
        pkg_install_one "$pkg" || die "安装失败: $pkg"
    done

    echo
    echo "[4/9] 显示当前分区表"
    parted -s "$DISK" unit MiB print free
    echo

    FS_TYPE="$(block info "$overlay_part" 2>/dev/null | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')"
    [ -n "$FS_TYPE" ] || FS_TYPE="$(df -T /overlay 2>/dev/null | awk 'NR==2{print $2}')"
    [ "$FS_TYPE" = "ext4" ] || die "当前 overlay 文件系统是 $FS_TYPE，本脚本只支持在线扩容 ext4"

    echo "先检查 ext4 文件系统是否已经小于分区边界。"
    FS_RESIZE_OK=0
    resize2fs "$overlay_part" >/dev/null 2>&1 && FS_RESIZE_OK=1 || true

    DISK_SIZE="$(parted -m "$DISK" unit MiB print | awk -F: 'NR==2{gsub("MiB","",$2); print int($2)}')"
    PART_END="$(parted -m "$DISK" unit MiB print | awk -F: -v n="$PART_NUM" '$1==n{gsub("MiB","",$3); print int($3)}')"
    LAST_NUM="$(parted -m "$DISK" unit MiB print | awk -F: '/^[0-9]+:/{last=$1} END{print int(last)}')"
    [ -n "$DISK_SIZE" ] || die "无法读取磁盘容量"
    [ -n "$PART_END" ] || die "无法读取 overlay 分区结束位置"
    [ -n "$LAST_NUM" ] || die "无法读取最后分区编号"
    [ "$LAST_NUM" = "$PART_NUM" ] || die "overlay 分区不是最后一个分区，不能安全地原地扩容"

    FREE_MB=$((DISK_SIZE - PART_END))
    RESERVE_MB=16
    MAX_GROW_MB=$((FREE_MB - RESERVE_MB))

    echo "磁盘总容量约: ${DISK_SIZE} MiB"
    echo "当前 overlay 分区结束位置: ${PART_END} MiB"
    echo "末尾可继续扩容空间约: ${FREE_MB} MiB"
    if [ "$MAX_GROW_MB" -lt 512 ]; then
        echo
        echo "磁盘末尾已经没有足够空间继续扩容。当前 overlay 空间:"
        df -h /overlay /
        if [ "$FS_RESIZE_OK" != "1" ]; then
            warn "如果上次已经扩展过分区边界但这里仍显示旧容量，请先重启再执行菜单 2，让内核重新读取分区大小。"
        fi
        exit 0
    fi
    echo

    echo "[5/9] 请选择本次增加的 overlay 空间"
    echo "示例: 2G / 4G / 8G / 4096M / all"
    printf "请输入要增加的大小 [默认 all]: "
    read SIZE_INPUT
    GROW_MB="$(parse_size_mb "$SIZE_INPUT" "$MAX_GROW_MB" "all")"

    [ "$GROW_MB" -ge 512 ] || die "增加空间小于 512MB，太小了"
    [ "$GROW_MB" -le "$MAX_GROW_MB" ] || die "你输入的大小超过磁盘剩余空间，最多可增加 ${MAX_GROW_MB} MiB"

    NEW_END_MB=$((PART_END + GROW_MB))
    echo
    echo "准备扩容当前 overlay 分区:"
    echo "  磁盘设备: $DISK"
    echo "  分区设备: $overlay_part"
    echo "  分区编号: $PART_NUM"
    echo "  当前结束: ${PART_END} MiB"
    echo "  新的结束: ${NEW_END_MB} MiB"
    echo "  本次增加: ${GROW_MB} MiB"
    echo
    echo "警告: 接下来会修改磁盘分区表。建议已经备份配置。"
    printf "确认继续请输入 yes: "
    read CONFIRM
    CONFIRM="$(echo "$CONFIRM" | tr 'a-z' 'A-Z')"
    [ "$CONFIRM" = "YES" ] || die "已取消"

    echo
    echo "[6/9] 扩展 overlay 分区边界"
    if ! parted -s "$DISK" unit MiB resizepart "$PART_NUM" "${NEW_END_MB}MiB"; then
        warn "parted 提示分区正在使用，改用交互确认方式继续扩容"
        if ! printf 'Yes\n' | parted ---pretend-input-tty "$DISK" unit MiB resizepart "$PART_NUM" "${NEW_END_MB}MiB"; then
            if printf 'Yes\n' | parted "$DISK" unit MiB resizepart "$PART_NUM" "${NEW_END_MB}MiB"; then
                :
            else
                warn "当前分区表:"
                parted -s "$DISK" unit MiB print free >&2 || true
                die "扩展 overlay 分区边界失败"
            fi
        fi
    fi
    sleep 3
    command -v partprobe >/dev/null 2>&1 && partprobe "$DISK" 2>/dev/null || true
    block info >/dev/null 2>&1 || true
    sleep 2

    echo
    echo "[7/9] 扩展 ext4 文件系统"
    if ! resize2fs "$overlay_part"; then
        warn "resize2fs 暂时失败，通常是内核还没重新读取分区大小。"
        warn "请重启后再次执行菜单 2，脚本会继续扩展文件系统。"
        exit 1
    fi

    echo
    echo "[8/9] 扩容后空间情况"
    df -h /overlay /
    echo

    echo "[9/9] 完成"
    echo "overlay 分区已扩容: $overlay_part"
    echo "如果 LuCI 或 df 暂时显示未更新，重启一次即可。"
    exit 0
}

echo "================================================"
echo " OpenWrt overlay 通用自定义扩容脚本"
echo " 支持输入: 2G / 4G / 8G / 4096M / all"
echo "================================================"
echo

echo "[1/11] 当前空间情况:"
df -h
echo

echo "[2/11] 检查当前系统是否为 overlayfs 模式"
if ! mount | grep -q "overlayfs:/overlay on /"; then
    echo "当前系统看起来不是 overlayfs 根目录。"
    echo "如果刷的是 x86 EXT4 版本，一般应该扩根分区，不适合使用本脚本。"
    mount | grep " on / " || true
    exit 1
fi

OVERLAY_SRC="$(df /overlay | awk 'NR==2{print $1}')"
echo "当前 /overlay 来源: $OVERLAY_SRC"
case "$OVERLAY_SRC" in
    /dev/mmcblk*|/dev/sd*|/dev/nvme*|/dev/vd*|/dev/xvd*)
        resize_existing_overlay_partition "$OVERLAY_SRC"
        ;;
esac
echo

echo "[3/11] 安装扩容所需工具"
pkg_update || warn "软件源更新失败，继续尝试安装工具"
for pkg in block-mount e2fsprogs kmod-fs-ext4 parted; do
    pkg_install_one "$pkg" || die "安装失败: $pkg"
done

echo
echo "[4/11] 检测磁盘设备"
CHOICE_FILE="/tmp/expand_overlay_disks.$$"
: > "$CHOICE_FILE"
IDX=1
for d in /dev/mmcblk[0-9] /dev/sd[a-z] /dev/nvme[0-9]n[0-9] /dev/vd[a-z] /dev/xvd[a-z]; do
    [ -b "$d" ] || continue
    if parted -s "$d" unit MiB print >/dev/null 2>&1; then
        DISK_SIZE="$(parted -m "$d" unit MiB print 2>/dev/null | awk -F: 'NR==2{gsub("MiB","",$2); print int($2)}')"
        LAST_END="$(parted -m "$d" unit MiB print 2>/dev/null | awk -F: '/^[0-9]+:/{gsub("MiB","",$3); last=$3} END{print int(last+1)}')"
        [ -n "$DISK_SIZE" ] || continue
        [ -n "$LAST_END" ] || continue
        FREE_MB=$((DISK_SIZE - LAST_END))
        MODEL="$(cat "/sys/block/$(basename "$d")/device/model" 2>/dev/null || true)"
        [ -n "$MODEL" ] || MODEL="-"
        echo "$IDX $d $DISK_SIZE $FREE_MB" >> "$CHOICE_FILE"
        echo "[$IDX] 磁盘: $d"
        echo "    型号: $MODEL"
        echo "    总容量约: ${DISK_SIZE} MiB"
        echo "    末尾可用空间约: ${FREE_MB} MiB"
        echo
        IDX=$((IDX + 1))
    fi
done

COUNT="$(wc -l < "$CHOICE_FILE" | tr -d ' ')"
if [ "$COUNT" -eq 0 ]; then
    rm -f "$CHOICE_FILE"
    die "没有检测到可用磁盘"
fi

if [ "$COUNT" -eq 1 ]; then
    DISK="$(awk 'NR==1{print $2}' "$CHOICE_FILE")"
    echo "只检测到一个磁盘，自动选择: $DISK"
else
    echo "检测到多个磁盘，请确认 OpenWrt 安装在哪个磁盘上。"
    printf "请输入要扩容的磁盘编号: "
    read SELECT_ID
    DISK="$(awk -v id="$SELECT_ID" '$1==id{print $2}' "$CHOICE_FILE")"
    [ -n "$DISK" ] || die "选择无效"
fi
rm -f "$CHOICE_FILE"
echo

echo "[5/11] 显示当前分区表"
parted -s "$DISK" unit MiB print free
echo

DISK_SIZE="$(parted -m "$DISK" unit MiB print | awk -F: 'NR==2{gsub("MiB","",$2); print int($2)}')"
LAST_END="$(parted -m "$DISK" unit MiB print | awk -F: '/^[0-9]+:/{gsub("MiB","",$3); last=$3} END{print int(last+1)}')"
LAST_NUM="$(parted -m "$DISK" unit MiB print | awk -F: '/^[0-9]+:/{last=$1} END{print int(last)}')"
[ -n "$DISK_SIZE" ] || die "无法读取磁盘容量"
[ -n "$LAST_END" ] || die "无法读取最后分区结束位置"
[ -n "$LAST_NUM" ] || die "无法读取最后分区编号"

FREE_MB=$((DISK_SIZE - LAST_END))
RESERVE_MB=16
MAX_MB=$((FREE_MB - RESERVE_MB))
echo "磁盘总容量约: ${DISK_SIZE} MiB"
echo "末尾可用于新建 overlay 分区的空间约: ${FREE_MB} MiB"
[ "$MAX_MB" -ge 512 ] || die "剩余空间不足 512MB，不建议继续"
echo

echo "[6/11] 请选择新的 overlay 分区大小"
echo "示例: 2G / 4G / 8G / 4096M / all"
printf "请输入 overlay 大小 [默认 4G]: "
read SIZE_INPUT
SIZE_MB="$(parse_size_mb "$SIZE_INPUT" "$MAX_MB" "4G")"

[ "$SIZE_MB" -ge 512 ] || die "overlay 小于 512MB，太小了"
[ "$SIZE_MB" -le "$MAX_MB" ] || die "你输入的大小超过磁盘剩余空间，最多可用 ${MAX_MB} MiB"

START_MB="$LAST_END"
END_MB=$((START_MB + SIZE_MB))
echo
echo "准备创建新的 overlay 分区:"
echo "  磁盘设备: $DISK"
echo "  开始位置: ${START_MB} MiB"
echo "  结束位置: ${END_MB} MiB"
echo "  分区大小: ${SIZE_MB} MiB"
echo
echo "警告: 接下来会修改磁盘分区表。建议已经备份配置。"
printf "确认继续请输入 yes: "
read CONFIRM
CONFIRM="$(echo "$CONFIRM" | tr 'a-z' 'A-Z')"
[ "$CONFIRM" = "YES" ] || die "已取消"

echo
echo "[7/11] 新建 overlay 分区"
parted -s "$DISK" unit MiB mkpart primary ext4 "${START_MB}MiB" "${END_MB}MiB"
sleep 3
command -v partprobe >/dev/null 2>&1 && partprobe "$DISK" 2>/dev/null || true
sleep 3
block info >/dev/null 2>&1 || true
sleep 2

NEW_NUM="$(parted -m "$DISK" unit MiB print | awk -F: '/^[0-9]+:/{last=$1} END{print int(last)}')"
case "$DISK" in
    /dev/mmcblk*|/dev/nvme*) NEW_PART="${DISK}p${NEW_NUM}" ;;
    *) NEW_PART="${DISK}${NEW_NUM}" ;;
esac

if [ ! -b "$NEW_PART" ]; then
    echo "新分区已经写入分区表，但系统暂时没有识别到设备: $NEW_PART"
    echo "请先重启一次，确认能看到 $NEW_PART 后再继续。"
    exit 1
fi

echo "新建分区: $NEW_PART"
echo
echo "[8/11] 格式化新分区为 ext4"
mkfs.ext4 -F -L openwrt_overlay "$NEW_PART"

echo
echo "[9/11] 复制当前 overlay 数据到新分区"
mkdir -p /mnt/new_overlay
mount "$NEW_PART" /mnt/new_overlay
tar -C /overlay -cpf - . | tar -C /mnt/new_overlay -xpf -
sync
umount /mnt/new_overlay

echo
echo "[10/11] 写入 OpenWrt 挂载配置"
UUID="$(block info "$NEW_PART" | sed -n 's/.*UUID="\([^"]*\)".*/\1/p')"
[ -n "$UUID" ] || die "无法获取新分区 UUID"
uci -q delete fstab.universal_overlay || true
uci set fstab.universal_overlay='mount'
uci set fstab.universal_overlay.target='/overlay'
uci set fstab.universal_overlay.uuid="$UUID"
uci set fstab.universal_overlay.fstype='ext4'
uci set fstab.universal_overlay.enabled='1'
uci set fstab.universal_overlay.enabled_fsck='1'
uci commit fstab
/etc/init.d/fstab enable 2>/dev/null || true

echo
echo "[11/11] 配置完成"
echo "新的 overlay 分区: $NEW_PART"
echo "overlay 大小: ${SIZE_MB} MiB"
echo "UUID: $UUID"
echo
printf "是否现在重启？输入 yes 立即重启: "
read REBOOT_NOW
REBOOT_NOW="$(echo "$REBOOT_NOW" | tr 'a-z' 'A-Z')"
if [ "$REBOOT_NOW" = "YES" ]; then
    reboot
else
    echo "你可以稍后手动执行: reboot"
fi
