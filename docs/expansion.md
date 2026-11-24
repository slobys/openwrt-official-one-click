# 磁盘扩容说明

菜单 2 / `openwrt-easy --expand-overlay` 自动区分 EXT4 根文件系统和 overlayfs。

## EXT4 固件

原版 x86 EXT4 固件常显示 `/dev/root on / type ext4`。旧版本只支持 overlayfs，因而在检测阶段退出；这不代表磁盘已经没有剩余空间。

1. 虚拟机先在宿主机扩大虚拟磁盘；实体磁盘需要根分区后存在未分配空间。已有其他分区的空间不会自动回收。
2. 把重要数据、配置备份到其他设备。
3. 更新脚本后运行 `openwrt-easy --expand-overlay`，输入 `4G`、`4096M` 或 `all`。**这里是扩容后根分区的总大小，不是新增大小**；默认 `all`，保留约 16 MiB 尾部余量。
4. 核对自动识别出的根分区、磁盘和扇区范围，输入 `yes`。
5. 脚本备份磁盘首尾各 1 MiB 及分区表到 `/root/openwrt-easy-expand.XXXXXX/`，扩大原分区后运行 `resize2fs`。不格式化、不更改起点、分区编号或 fstab。
6. 如果提示内核尚未识别新大小，先手动 `reboot`，然后重新运行同一选项、选择相同大小（或 `all`）完成文件系统扩容。仅修改分区表不等于全部完成。
7. 部分官方 EXT4 镜像会遇到上游已知的在线扩容错误 `reserve_backup_gdb` / `Invalid argument`。脚本仅在匹配该在线错误时，另行询问是否进行只读维护并立即重启；确认后安装缺失的 losetup，要求根分区所有挂载均已只读，再按官方文档的 loop 方式扩容。切只读失败则停止，不会强行继续。
8. 维护后立即重启，不把旧内核缓存重新挂为可写。重启后用 `df -h /` 核对容量。其他文件系统错误不会自动使用 `-f`，应保留日志并在救援系统检查，不要格式化。

仅自动处理 GPT/MBR 的普通磁盘末尾根分区，支持 512 / 4096 字节逻辑扇区；通过实际挂载的设备号和 sysfs 识别磁盘，支持 SATA、virtio、NVMe、eMMC 命名。不支持跨越其他分区、缩容、LVM、RAID、MBR 逻辑根分区、只读根和整盘无分区文件系统。

只安装缺失的 `parted` / `resize2fs`，沿用现有官方软件源和 apk/opkg。`resize2fs` 在 OpenWrt 中是独立软件包，会自行依赖 e2fsprogs。

首尾备份只是分区表恢复材料，不是完整数据备份；不要在运行中的系统上盲目用 dd 写回备份。sysupgrade 后应重新检查容量，不能假定升级保留扩容布局。

## overlayfs 固件

保留原流程：使用磁盘尾部未分配空间新建 EXT4 分区，迁移 overlay 并写入 fstab。此路径会格式化新建分区，与 EXT4 根分区的原地扩容不同；已使用独立磁盘分区作 overlay 时仍不重复创建。

## 验证与边界

隔离回归：`python3 tests/test_expand.py`，需要 Linux、BusyBox、dash 和 root 或免密 sudo（只在临时 chroot 中创建假设备，不连接真实磁盘）。覆盖真实脚本入口、`/dev/root`、设备名、4K 扇区、确认/EOF、容量校验、禁止缩容、非末尾分区、只读/非普通设备、备份失败、分区/文件系统失败、独立 resize2fs 包安装、GPT 警告、重启续跑及已有独立 overlay。

真实固件验证结果见 [验证记录](validation-ext4.md)。设备命名模拟和 Shell 检查不等于全部 CPU 架构、设备固件实测。

## 上游依据

- [OpenWrt x86 官方文档的根文件系统扩容方法](https://openwrt.org/docs/guide-user/installation/openwrt_x86#expanding_root_filesystem)：先扩大分区，再通过 loop 设备扩展 EXT4。
- [OpenWrt 上游在线扩容问题 #7729](https://github.com/openwrt/openwrt/issues/7729)：记录 `reserve_backup_gdb` / `Invalid argument` 的失败形式。
- [GNU Parted resizepart](https://www.gnu.org/software/parted/manual/html_node/resizepart.html)：只改变分区边界，不扩展文件系统。
