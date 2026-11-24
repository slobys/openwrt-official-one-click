# EXT4 扩容验证记录

## 修复基线与范围

- 基线：`81c9fe8e9e27a327a50070aef046c34acbeceeb6`。
- 已复现：`/dev/root on / type ext4` 在旧脚本第二步退出，尚未进行软件包安装或分区修改。
- 最终扩容脚本 SHA-256：`1bc5d4fcc153302a5a81c23af320cea12b39c0b519abc17f015223e731ed4fd4`。
- Shell：全部项目 Shell 脚本 `sh -n`、扩容脚本 BusyBox `ash -n`、ShellCheck 0.9.0（扩容与菜单脚本，warning 级别）、`git diff --check` 通过。
- `python3 tests/test_expand.py`：54 项测试通过（BusyBox ash / dash 各 27 项）。无真实磁盘连接的临时 chroot，覆盖保护分支、已知在线失败后的只读维护、维护拒绝和只读切换失败；不以模拟结果代替固件实测。

## 真实固件虚拟机

使用 QEMU/KVM、256 MiB RAM、2 vCPU、virtio 磁盘；官方镜像解压后的独立测试磁盘扩到 2 GiB，不连接用户路由器或宿主机物理磁盘。

| 系统 | 镜像 / 分区表 | 工具包 | 实测结果 |
|---|---|---|---|
| OpenWrt 25.12.6 x86_64 | ext4-combined-efi / GPT（含编号 128 的 BIOS 分区） | apk：parted 3.6-r2、resize2fs 1.47.3-r1、losetup 2.41.5-r1 | 通过：104 MiB 分区扩大至 1024 MiB，已知在线错误后只读维护扩容，重启容量正确，重复运行和再次重启通过 |
| OpenWrt 24.10.8 x86_64 | ext4-combined / MBR | opkg：parted 3.6-r1、resize2fs 1.47.0-r2、losetup 2.40.2-r1 | 通过：104 MiB 分区扩大至 1024 MiB，已知在线错误后只读维护扩容，重启容量/配置/数据校验正确，重复运行和再次重启通过 |

25.12.6 关键输出（最终脚本校验后运行；24.10.8 同样核验配置/数据与分区容量）：

```text
Filesystem at /dev/vda2 is mounted on /; on-line resizing required
resize2fs: Invalid argument While checking for on-line resizing support
只读维护扩容已执行，正在重启；重启后请用 df -h / 核对容量。
/etc/config/network: OK
/root/expand-sentinel: OK
/dev/root              1030924     28856    985684   3% /
2097152
PASS 25.12.6 GPT
PASS 24.10.8 MBR
```

`2097152` 为内核暴露的 512 字节扇区数量，即 1 GiB 分区；`df` 显示的是文件系统容量，扣除元数据后约 1006.8 MiB。校验配置和数据哨兵文件的 SHA-256，重复运行同一 1G 大小不重新创建或格式化分区。

## 镜像来源与测试网络

从 [25.12.6 官方目录](https://downloads.openwrt.org/releases/25.12.6/targets/x86/64/) 和 [24.10.8 官方目录](https://downloads.openwrt.org/releases/24.10.8/targets/x86/64/) 下载，下载文件的 SHA-256 与同目录 sha256sums 比对：

- `openwrt-25.12.6-x86-64-generic-ext4-combined-efi.img.gz`：`1ef06b324d04490a90de26d6f2a292111854f05e3c946648fad70c339b52f739`。
- `openwrt-24.10.8-x86-64-generic-ext4-combined.img.gz`：`23872c64fdb66d0765e0d17f71453a66e7a91e9ecb10606d5f738e6d166e14ae`。

24.10.8 下载文件的 gzip 图像流后存在 34 字节尾随数据；核对完整下载摘要后，仅解压校验通过的 gzip 图像流用于测试，不执行尾随内容。

测试 VM 的直连下载受环境限制，因此仅在隔离 VM 中临时使用宿主机 HTTP 下载桥转发官方源；保持原始包和索引字节、保留包管理器签名验证，不使用 allow-untrusted / 强制依赖。桥必须返回 Content-Length，避免 wget 将无长度 HTTP 200 响应判为下载失败。测试后恢复 feed；这不是生产脚本的源配置修改。测试过程还修正了早期串口提示符、未消费缓冲和输入时序问题，相关测试通道失败不计为产品通过。

## 未验证边界

- 未连接用户路由器，不能宣称其磁盘已完成扩容。
- 未对 ARM/MIPS/RISC-V 实机、真实 NVMe/eMMC、4K 逻辑扇区磁盘执行写入；这些设备名 / 扇区处理仅完成模拟回归。
- 原 overlayfs 新建 extroot 路径未新增实机验证，只验证其检测分支和已有独立 overlay 的兼容性。
- LVM/RAID、MBR 逻辑根分区、非末尾根分区和缩容明确不自动支持。

## 并行工作隔离

验证的 EXT4 入口源为上述 SHA-256。原 overlayfs 迁移加固在另一个已授权任务中独立进行；本提交不包含其工作树变更。MBR 测试的首次扩容校验为上述 SHA，重复运行期间下载了另一任务加固后的文件（SHA 40434607ed9b1fee327c1faa9b4b0c6b4700db4ce8910d56085f422cf550d4cc）；两者 EXT4 前缀一致，变化只在未执行的 legacy overlay 分支。GPT 的首次扩容和重复运行均为上述最终 SHA。
