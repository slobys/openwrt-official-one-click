#!/bin/sh
set -eu

DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
# shellcheck disable=SC1091
. "$DIR/common.sh"

need_root

echo "================================================"
echo " OpenWrt 磁盘扩容（EXT4 根分区 / overlay）"
echo " 支持输入: 2G / 4G / 8G / 4096M / all"
echo "================================================"
echo

echo "[1/11] 当前空间情况:"
df -h
echo

# /dev/root may be only a mount alias. Resolve the mounted device through
# mountinfo + sysfs, never by guessing sda2 or trusting a stale cmdline.
# OpenWrt's generated EXT4 images may reject kernel online resize (#7729).
# Follow the documented loop-device method only after remounting every root
# view read-only, then reboot immediately so no stale filesystem state is used.
expand_ext4_readonly() {
    warn "在线扩容失败；部分官方 EXT4 镜像不支持直接在线扩容。"
    echo "可进入只读维护模式，通过 loop 设备扩容，然后立即重启。"
    echo "这会中断网络和应用服务；重要数据应已备份。拒绝则保留当前分区，稍后可重试。"
    printf "确认进入只读维护并立即重启？请输入 yes: "
    read -r MAINTENANCE_CONFIRM || die "未确认维护重启；分区已扩大，文件系统尚未完成"
    [ "$(printf '%s' "$MAINTENANCE_CONFIRM" | tr 'a-z' 'A-Z')" = "YES" ] || die "已取消维护；分区已扩大，文件系统尚未完成"
    if ! command -v losetup >/dev/null 2>&1; then
        pkg_install_one losetup || die "安装 losetup 失败，请保留备份后重试"
    fi
    need_cmd losetup
    LOOP_DEV="$(losetup -f)" || die "没有可用 loop 设备，请安装 kmod-loop 或使用救援系统"
    case "$LOOP_DEV" in /dev/loop[0-9]*) ;; *) die "无效的 loop 设备: $LOOP_DEV" ;; esac
    sync
    mount -o remount,ro / || die "无法把根目录切为只读，停止维护扩容；请停用占用根目录的服务后重试"
    awk -v dev="$ROOT_DEVNO" '$3==dev {n=split($6,a,","); for(i=1;i<=n;i++) if(a[i]=="rw") bad=1} END {exit bad}' /proc/self/mountinfo || die "仍存在可写根分区挂载，停止维护扩容，请重启"
    MAINTENANCE_STATUS=0
    if losetup "$LOOP_DEV" "$ROOT_PART"; then
        resize2fs -f "$LOOP_DEV" || MAINTENANCE_STATUS=$?
        losetup -d "$LOOP_DEV" || true
    else
        MAINTENANCE_STATUS=1
    fi
    sync
    if [ "$MAINTENANCE_STATUS" -eq 0 ]; then
        echo "只读维护扩容已执行，正在重启；重启后请用 df -h / 核对容量。"
    else
        warn "只读维护扩容失败，将重启恢复正常挂载；请使用救援系统检查，勿格式化。"
    fi
    # Never remount the old kernel filesystem state rw after loop resizing.
    reboot -f
    exit "$MAINTENANCE_STATUS"
}

expand_ext4_root() {
    echo "检测到 EXT4 根文件系统，使用原地扩容（不格式化、不迁移 overlay）。"
    ROOT_DEVNO="$(awk '$5 == "/" {print $3; exit}' /proc/self/mountinfo)"
    ROOT_SYS="$(readlink -f "/sys/dev/block/$ROOT_DEVNO")"
    [ -f "$ROOT_SYS/partition" ] || die "根设备不是普通磁盘分区，暂不支持 LVM/RAID/整盘文件系统"
    ROOT_NUM="$(cat "$ROOT_SYS/partition")"
    ROOT_PART="/dev/$(basename "$ROOT_SYS")"
    ROOT_DISK="/dev/$(basename "$(dirname "$ROOT_SYS")")"
    case "$ROOT_DISK" in
        /dev/sd[a-z]*|/dev/vd[a-z]*|/dev/xvd[a-z]*|/dev/mmcblk[0-9]*|/dev/nvme[0-9]*n[0-9]*) ;;
        *) die "不支持自动扩容的根磁盘类型: $ROOT_DISK" ;;
    esac
    [ -b "$ROOT_DISK" ] && [ -b "$ROOT_PART" ] || die "根磁盘设备不存在: $ROOT_PART"
    awk '$5 == "/" {n=split($6,a,","); for(i=1;i<=n;i++) if(a[i]=="rw") ok=1; exit} END {exit !ok}' /proc/self/mountinfo || die "根文件系统只读，不能在线扩容"

    echo "根分区: $ROOT_PART；所在磁盘: $ROOT_DISK"
    MISSING_TOOLS=""
    for TOOL in parted resize2fs; do
        command -v "$TOOL" >/dev/null 2>&1 || MISSING_TOOLS="$MISSING_TOOLS $TOOL"
    done
    if [ -n "$MISSING_TOOLS" ]; then
        pkg_update || warn "软件源更新失败，继续尝试安装扩容工具"
        for TOOL in $MISSING_TOOLS; do
            pkg_install_one "$TOOL" || die "安装失败: $TOOL"
            need_cmd "$TOOL"
        done
    fi

    # Read-only until explicit confirmation. In particular, do not use --fix
    # here: it can move the backup GPT header on an enlarged disk.
    if ! ROOT_TABLE="$(parted -m -s "$ROOT_DISK" unit s print)"; then
        [ -n "$ROOT_TABLE" ] || die "无法读取根磁盘分区表"
        warn "读取分区表时出现警告，将继续校验；确认备份后才修复 GPT 尾部位置"
    fi
    DISK_SECTORS="$(printf '%s\n' "$ROOT_TABLE" | awk -F: 'NR==2 {sub(/s$/,"",$2); print $2}')"
    SECTOR_BYTES="$(printf '%s\n' "$ROOT_TABLE" | awk -F: 'NR==2 {print $4}')"
    TABLE_TYPE="$(printf '%s\n' "$ROOT_TABLE" | awk -F: 'NR==2 {print $6}')"
    case "$TABLE_TYPE" in
        gpt|msdos) ;;
        *) die "只支持 GPT/MBR 普通分区表，当前: $TABLE_TYPE" ;;
    esac
    case "$SECTOR_BYTES" in
        512|4096) ;;
        *) die "不支持的逻辑扇区大小: $SECTOR_BYTES" ;;
    esac
    ROOT_START="$(printf '%s\n' "$ROOT_TABLE" | awk -F: -v n="$ROOT_NUM" '$1==n {sub(/s$/,"",$2); print $2}')"
    ROOT_END="$(printf '%s\n' "$ROOT_TABLE" | awk -F: -v n="$ROOT_NUM" '$1==n {sub(/s$/,"",$3); print $3}')"
    for VALUE in "$ROOT_NUM" "$DISK_SECTORS" "$ROOT_START" "$ROOT_END"; do
        case "$VALUE" in ''|*[!0-9]*) die "分区表数据无效，停止扩容" ;; esac
    done
    [ "$ROOT_END" -lt "$DISK_SECTORS" ] && [ "$ROOT_END" -gt "$ROOT_START" ] || die "根分区范围无效"
    if [ "$TABLE_TYPE" = "msdos" ]; then
        [ "$ROOT_NUM" -le 4 ] || die "暂不支持 MBR 逻辑分区扩容"
    fi
    printf '%s\n' "$ROOT_TABLE" | awk -F: -v n="$ROOT_NUM" -v s="$ROOT_START" -v e="$ROOT_END" '
        /^[0-9]+:/ && $1!=n {a=$2; b=$3; sub(/s$/,"",a); sub(/s$/,"",b); if(a+0>s+0 || b+0>=s+0) bad=1}
        END {exit bad}' || die "根分区不是磁盘末尾分区，不能跨越其他分区扩容"
    [ "$(cat "$ROOT_SYS/start")" -eq "$((ROOT_START * SECTOR_BYTES / 512))" ] || die "内核与磁盘上的分区起点不一致，请先重启再试"
    [ "$(cat "$ROOT_SYS/size")" -eq "$(((ROOT_END - ROOT_START + 1) * SECTOR_BYTES / 512))" ] || die "分区表已变化但内核尚未识别，请先重启，再运行本选项完成文件系统扩容"

    SECTORS_PER_MIB=$((1048576 / SECTOR_BYTES))
    # Leave 16 MiB for GPT metadata/alignment. Never shrink an already-grown
    # partition, including one previously expanded to 100% by another tool.
    MAX_MB=$(((DISK_SECTORS - ROOT_START) / SECTORS_PER_MIB - 16))
    CURRENT_MB=$(((ROOT_END - ROOT_START + 1) / SECTORS_PER_MIB))
    [ "$MAX_MB" -ge "$CURRENT_MB" ] || MAX_MB="$CURRENT_MB"
    echo "当前根分区约 ${CURRENT_MB} MiB，可扩到约 ${MAX_MB} MiB。"
    echo "输入的是根分区扩容后的总大小，不是新增大小；支持 2G / 4G / 8G / 4096M / all。"
    printf "请输入根分区总大小 [默认 all]: "
    read -r SIZE_INPUT
    SIZE_INPUT="$(printf '%s' "${SIZE_INPUT:-all}" | tr 'A-Z' 'a-z')"
    if [ "$SIZE_INPUT" = "all" ]; then
        TARGET_END=$((ROOT_START + MAX_MB * SECTORS_PER_MIB - 1))
        [ "$TARGET_END" -ge "$ROOT_END" ] || TARGET_END="$ROOT_END"
    else
        MULTIPLIER=1
        case "$SIZE_INPUT" in
            *g) NUMBER="${SIZE_INPUT%g}"; MULTIPLIER=1024 ;;
            *m) NUMBER="${SIZE_INPUT%m}" ;;
            *) NUMBER="$SIZE_INPUT" ;;
        esac
        case "$NUMBER" in ''|*[!0-9]*) die "大小格式不正确，请输入 4G、4096M 或 all" ;; esac
        [ "${#NUMBER}" -le 7 ] || die "输入的大小过大"
        NUMBER="$(printf '%s' "$NUMBER" | sed 's/^0*//')"
        SIZE_MB=$(( ${NUMBER:-0} * MULTIPLIER ))
        [ "$SIZE_MB" -ge 512 ] || die "根分区总大小不能小于 512 MiB"
        [ "$SIZE_MB" -le "$MAX_MB" ] || die "大小超过磁盘容量，最多约 ${MAX_MB} MiB；虚拟机请先扩大虚拟磁盘"
        TARGET_END=$((ROOT_START + SIZE_MB * SECTORS_PER_MIB - 1))
        [ "$TARGET_END" -ge "$ROOT_END" ] || die "只允许扩容，不支持缩小根分区"
    fi
    echo "将扩容 $ROOT_PART，保留起始扇区 $ROOT_START，结束扇区 $ROOT_END -> $TARGET_END。"
    echo "请先把重要数据备份到其他设备；接下来会修改分区表。"
    printf "确认继续请输入 yes: "
    read -r CONFIRM
    [ "$(printf '%s' "$CONFIRM" | tr 'a-z' 'A-Z')" = "YES" ] || die "已取消"

    BACKUP_DIR="$(mktemp -d /root/openwrt-easy-expand.XXXXXX)" || die "无法创建备份目录"
    printf '%s\n' "$ROOT_TABLE" > "$BACKUP_DIR/partition-table.txt"
    # Capture both ends: the primary MBR/GPT and the backup GPT. These are
    # recovery artifacts, not a whole-disk backup or an automatic rollback.
    dd if="$ROOT_DISK" of="$BACKUP_DIR/disk-first-1MiB.bin" bs=512 count=2048 || die "分区表备份失败，未修改磁盘"
    TAIL_SKIP=$((DISK_SECTORS * SECTOR_BYTES / 512 - 2048))
    dd if="$ROOT_DISK" of="$BACKUP_DIR/disk-last-1MiB.bin" bs=512 skip="$TAIL_SKIP" count=2048 || die "GPT 尾部备份失败，未修改磁盘"
    sync
    echo "分区表备份目录: $BACKUP_DIR（请另行复制到其他设备）"

    if [ "$TARGET_END" -gt "$ROOT_END" ]; then
        # resizepart keeps the partition number/start/identity; --fix repairs
        # the backup GPT location only after confirmation and backup.
        RESIZE_STATUS=0
        parted -s -f "$ROOT_DISK" unit s resizepart "$ROOT_NUM" "${TARGET_END}s" || RESIZE_STATUS=$?
        NEW_TABLE="$(parted -m -s "$ROOT_DISK" unit s print)" || die "无法复核分区表，请保留备份并人工检查"
        NEW_START="$(printf '%s\n' "$NEW_TABLE" | awk -F: -v n="$ROOT_NUM" '$1==n {sub(/s$/,"",$2); print $2}')"
        NEW_END="$(printf '%s\n' "$NEW_TABLE" | awk -F: -v n="$ROOT_NUM" '$1==n {sub(/s$/,"",$3); print $3}')"
        [ "$NEW_START" = "$ROOT_START" ] && [ "$NEW_END" = "$TARGET_END" ] || die "分区表未达到预期，停止文件系统扩容；备份: $BACKUP_DIR"
        [ "$RESIZE_STATUS" -eq 0 ] || warn "parted 返回非零状态，但已复核磁盘上的分区大小正确"
        if command -v partprobe >/dev/null 2>&1; then
            partprobe "$ROOT_DISK" 2>/dev/null || true
        fi
    fi
    EXPECTED_SECTORS=$(((TARGET_END - ROOT_START + 1) * SECTOR_BYTES / 512))
    if [ "$(cat "$ROOT_SYS/size")" -ne "$EXPECTED_SECTORS" ]; then
        echo "分区表已扩容，但内核仍使用旧大小；文件系统扩容尚未完成。"
        echo "请手动 reboot，重启后重新运行 openwrt-easy --expand-overlay，选择相同大小或 all。"
        return 0
    fi

    echo "扩大 EXT4 文件系统（不运行 mkfs，不修改 fstab）..."
    RESIZE_LOG="$(mktemp /tmp/openwrt-easy-resize.XXXXXX)"
    if LC_ALL=C resize2fs "$ROOT_PART" > "$RESIZE_LOG" 2>&1; then
        cat "$RESIZE_LOG"
        rm -f "$RESIZE_LOG"
    else
        cat "$RESIZE_LOG"
        cat "$RESIZE_LOG" > "$BACKUP_DIR/resize2fs.log"
        echo "根分区已扩大；分区表备份: $BACKUP_DIR。不要格式化或删除分区。"
        if grep -q 'Invalid argument' "$RESIZE_LOG" && grep -q 'on-line resizing' "$RESIZE_LOG"; then
            rm -f "$RESIZE_LOG"
            expand_ext4_readonly
        fi
        die "文件系统扩容失败，未强制处理；请使用救援系统检查。日志: $RESIZE_LOG"
    fi
    sync
    echo "EXT4 根分区扩容完成: $ROOT_PART"
    df -h /
}

echo "[2/11] 检测根文件系统类型"
ROOT_FSTYPE="$(awk '$5 == "/" {for(i=7;i<=NF;i++) if($i=="-") {print $(i+1); exit}}' /proc/self/mountinfo)"
case "$ROOT_FSTYPE" in
    ext4) expand_ext4_root; exit 0 ;;
    overlay|overlayfs) ;;
    *) die "不支持的根文件系统: ${ROOT_FSTYPE:-未知}（仅支持 EXT4 / overlayfs）" ;;
esac

OVERLAY_SRC="$(df /overlay | awk 'NR==2{print $1}')"
echo "当前 /overlay 来源: $OVERLAY_SRC"
case "$OVERLAY_SRC" in
    /dev/mmcblk*|/dev/sd*|/dev/nvme*|/dev/vd*|/dev/xvd*)
        echo "检测到 /overlay 已经是独立磁盘分区，可能已经扩容过。"
        exit 0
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
[ -n "$SIZE_INPUT" ] || SIZE_INPUT="4G"
SIZE_INPUT_LOWER="$(echo "$SIZE_INPUT" | tr 'A-Z' 'a-z')"
case "$SIZE_INPUT_LOWER" in
    all)
        SIZE_MB="$MAX_MB"
        ;;
    *g)
        NUM="$(echo "$SIZE_INPUT_LOWER" | sed 's/g$//')"
        echo "$NUM" | grep -qE '^[0-9]+$' || die "大小格式不正确，例如 4G"
        SIZE_MB=$((NUM * 1024))
        ;;
    *m)
        NUM="$(echo "$SIZE_INPUT_LOWER" | sed 's/m$//')"
        echo "$NUM" | grep -qE '^[0-9]+$' || die "大小格式不正确，例如 4096M"
        SIZE_MB="$NUM"
        ;;
    *)
        echo "$SIZE_INPUT_LOWER" | grep -qE '^[0-9]+$' || die "大小格式不正确，请输入 4G、4096M 或 all"
        SIZE_MB="$SIZE_INPUT_LOWER"
        ;;
esac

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
