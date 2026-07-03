# OpenWrt Official One Click

官方原版 OpenWrt 首次安装辅助脚本，面向 25.12+ / `apk` 环境。

## 一键使用

国内用户推荐用 Gitee + `wget` 安装菜单命令，后续直接输入 `openwrt-easy`：

```sh
wget -qO /usr/bin/openwrt-easy https://gitee.com/naiyou88/openwrt-official-one-click/raw/main/bootstrap.sh && chmod +x /usr/bin/openwrt-easy && RAW_BASE=https://gitee.com/naiyou88/openwrt-official-one-click/raw/main openwrt-easy
```

如果系统已经有 `curl`，也可以用 Gitee：

```sh
curl -kfsSL -o /usr/bin/openwrt-easy https://gitee.com/naiyou88/openwrt-official-one-click/raw/main/bootstrap.sh && chmod +x /usr/bin/openwrt-easy && RAW_BASE=https://gitee.com/naiyou88/openwrt-official-one-click/raw/main openwrt-easy
```

GitHub 源：

```sh
wget -qO /usr/bin/openwrt-easy https://raw.githubusercontent.com/slobys/openwrt-official-one-click/main/bootstrap.sh && chmod +x /usr/bin/openwrt-easy && openwrt-easy
```

GitHub `curl` 源：

```sh
curl -kfsSL -o /usr/bin/openwrt-easy https://raw.githubusercontent.com/slobys/openwrt-official-one-click/main/bootstrap.sh && chmod +x /usr/bin/openwrt-easy && openwrt-easy
```

完整项目方式：

```sh
git clone https://github.com/slobys/openwrt-official-one-click.git
cd openwrt-official-one-click
sh menu.sh
```

常用命令：

```sh
openwrt-easy --init
openwrt-easy --expand-overlay
openwrt-easy --istore
openwrt-easy --arcane
openwrt-easy --kspeeder
openwrt-easy --argon
openwrt-easy --doctor
```

如果之前已经安装过旧版菜单，先强制刷新一次：

```sh
OPENWRT_EASY_FORCE_UPDATE=1 openwrt-easy
```

国内网络刷新可直接走 Gitee：

```sh
OPENWRT_EASY_FORCE_UPDATE=1 RAW_BASE=https://gitee.com/naiyou88/openwrt-official-one-click/raw/main openwrt-easy
```

## 菜单功能

```text
1. 基础初始化（时区 / 中文界面 / SFTP / 常用下载工具）
2. 自定义 overlay 扩容
3. 安装 / 更新 iStore 软件中心
4. 一键安装 / 更新 Arcane（含 LuCI 入口）
5. 安装 / 更新 KSpeeder（可选 Docker 本地加速）
6. 安装 Argon 主题
7. 查看系统信息
0. 退出
```

## 这篇教程里适合一键化的部分

- 基础初始化：设置 `Asia/Shanghai` 时区，安装 SFTP、中文语言包、常用下载工具。
- overlay 扩容：检测 overlayfs；如果 `/overlay` 已经是独立 ext4 分区，则继续扩展当前分区和文件系统；否则选择磁盘、创建 ext4 分区、写入 fstab。
- iStore 软件中心：优先使用 iStore 仓库直装，失败时改用官方 `istore-reinstall.run`，只允许 `x86_64` 和 `arm64` 设备执行。
- Arcane Docker 管理面板：安装 Docker / Compose，写入 `/opt/arcane/compose.yaml`，启动 `ghcr.io/getarcaneapp/manager:latest`，并添加 LuCI「服务 -> Arcane」入口。
- KSpeeder Docker 镜像加速：可选安装 KSpeeder，把 Docker mirror 切到本机加速服务。
- Argon 主题：下载并安装教程里的主题 APK。

不建议脚本硬做的部分：

- 刷写固件和 Rufus 操作，保留人工确认更稳。
- 首次登录密码、LAN 网段、上级路由位置，这些要按现场网络决定。
- 默认强制重启，脚本只在扩容最后询问。

## 文件说明

| 文件 | 作用 |
|------|------|
| `bootstrap.sh` | 安装并启动 `openwrt-easy` 菜单 |
| `menu.sh` | 菜单入口 |
| `system-init.sh` | 时区、中文界面、SFTP、常用工具 |
| `expand-overlay.sh` | overlay 扩容 |
| `istore.sh` | 安装 / 更新 iStore 软件中心 |
| `arcane.sh` | 安装 / 更新 Arcane Docker 管理面板 |
| `kspeeder.sh` | 安装 / 更新 KSpeeder Docker 镜像加速 |
| `theme-argon.sh` | Argon 主题安装 |
| `doctor.sh` | 查看系统、架构、空间信息 |

## 注意

- 当前重点适配 OpenWrt 25.12+ / `apk`。
- overlay 扩容会修改分区表，执行前先备份配置。若 `/overlay` 已经挂载在 `/dev/mmcblk1p4`、`/dev/sda4` 这类独立 ext4 分区上，脚本会在该分区是最后一个分区且磁盘末尾仍有空闲空间时继续扩容当前分区。
- 基础初始化会恢复 OpenWrt 默认的 `uclient-fetch` wget；OpenWrt 25.12 的 apk 在部分机型上会被完整 wget / wget-nossl 影响。
- iStore 安装会先补 `curl` / `ca-bundle`，再从 `istore.linkease.com` / `istore.istoreos.com` / `repo.istoreos.com` 仓库直装，避开 GitHub 官方脚本超时。
- iStore 安装完成后会刷新 LuCI 菜单缓存、重启 Web 相关服务并启动 `tasks`，让软件中心尽量不重启系统就出现在菜单里。
- iStore 官方安装脚本只支持 `x86_64` 和 `arm64` 设备，其它架构会直接退出。
- Arcane 依赖 Docker，脚本会安装 `dockerd` / `docker` / `docker-compose` 并启动 `/etc/init.d/dockerd`。建议先完成 overlay 扩容，避免 Docker 镜像占满系统空间；如果设备系统分区本身较小，可把 Docker 数据目录放到外置盘或大分区，例如：`DOCKER_DATA_ROOT=/mnt/sda1/docker openwrt-easy --arcane`。
- Arcane 官方容器镜像支持 `x86_64` / `arm64` / `armv7` / `riscv64`，其它架构会直接退出。
- Arcane 默认访问地址是 `http://<LAN-IP>:3552`，也会添加到 LuCI「服务 -> Arcane」；默认账号 `arcane`，默认密码 `arcane-admin`，首次登录后请立即修改密码。
- Arcane 默认使用 Docker host 网络模式，避开 OpenWrt Docker 端口映射在防火墙/nft 兼容层下可能无法从 LAN 访问的问题；如需恢复端口映射，可设置 `ARCANE_NETWORK_MODE=bridge`。
- Arcane 安装时会补齐 OpenWrt 防火墙 Docker zone 和 `lan -> docker` 转发，方便通过 Arcane 安装的普通 Compose 项目直接用 `http://<LAN-IP>:<映射端口>` 访问。
- Arcane 默认不再主动写入 Docker Hub mirror，并会清除本脚本曾经写入的国内 / KSpeeder mirror，避免已有国外出口时反而绕到国内镜像源；如果你明确需要 mirror，可通过 `DOCKER_REGISTRY_MIRRORS="https://mirror1 https://mirror2"` 自定义，设置 `DOCKER_REGISTRY_MIRRORS_MODE=replace` 强制替换旧 mirror。预设值：`DOCKER_REGISTRY_MIRRORS=direct|foreign|global|proxy` 表示直连官方 registry，配合 `DOCKER_REGISTRY_MIRRORS_MODE=replace` 会清除所有旧 mirror；`DOCKER_REGISTRY_MIRRORS=istore` 使用 iStoreOS 旧配置中常见的 `http://mirror.baidubce.com`，`DOCKER_REGISTRY_MIRRORS=cn` 使用脚本内置国内候选，`DOCKER_REGISTRY_MIRRORS=kspeeder` 使用本机 KSpeeder mirror。
- Arcane 默认把项目镜像拉取超时 `DOCKER_IMAGE_PULL_TIMEOUT` 放宽到 `3600` 秒，避免国内网络拉大镜像时被 Arcane 10 分钟默认超时取消；可用 `ARCANE_DOCKER_IMAGE_PULL_TIMEOUT` 覆盖。
- Docker Hub mirror 只对 Docker Hub 镜像生效，不会加速 `ghcr.io/getarcaneapp/manager:latest` 这类 GHCR 镜像。
- Arcane 配置默认写入 `/opt/arcane`，可通过 `ARCANE_DIR`、`ARCANE_PORT`、`ARCANE_PROJECTS_DIR`、`ARCANE_APP_URL`、`ARCANE_NETWORK_MODE`、`ARCANE_DOCKER_IMAGE_PULL_TIMEOUT` 覆盖。Docker 镜像、容器层和数据卷默认由 OpenWrt `dockerd` 写入 `data_root`，通常是 `/opt/docker`；它和系统 overlay 在同一分区时，几个镜像就可能占满空间。可用 `openwrt-easy --doctor` 查看 Docker Root Dir 和 `docker system df` 占用。
- KSpeeder 是可选本地 Docker 镜像加速工具。脚本会下载官方 `ks-cli`，用 Docker Compose 启动 KSpeeder，并把 Docker mirror 设置为 `https://registry.linkease.net:5443`。管理面板默认是 `http://<LAN-IP>:5003`，加速服务默认监听 `5443`。
- 如果你已经装了 Arcane，可以执行 `openwrt-easy --kspeeder` 测试本地加速；之后通过 Arcane 或命令行拉 Docker Hub 镜像都会优先走 KSpeeder。更多仓库加速能力取决于 KSpeeder 当前版本和账号能力。

## 致谢

- iStore: <https://github.com/linkease/istore>
- KSpeeder: <https://kspeeder.com/>
- Argon: <https://github.com/jerrykuku/luci-theme-argon>
- Arcane: <https://github.com/getarcaneapp/arcane>
