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
openwrt-easy --docker
openwrt-easy --docker-uninstall
openwrt-easy --arcane
openwrt-easy --arcane-uninstall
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
4. Docker / Arcane 管理
5. 安装 Argon 主题
6. 查看系统信息
0. 退出
```

Docker / Arcane 二级菜单：

```text
1. 安装 / 更新官方 OpenWrt Docker（含 LuCI Dockerman）
2. 一键安装 / 更新 Arcane（含 LuCI 入口）
3. 卸载 Arcane（保留 Docker 和其它容器）
4. 卸载 Docker（会停止容器，默认保留数据）
5. 查看 Docker 状态
0. 返回上级菜单
```

## 这篇教程里适合一键化的部分

- 基础初始化：设置 `Asia/Shanghai` 时区，安装 SFTP、中文语言包、常用下载工具。
- overlay 扩容：检测 overlayfs、选择磁盘、创建 ext4 分区、写入 fstab。
- iStore 软件中心：优先使用 iStore 仓库直装，失败时改用官方 `istore-reinstall.run`，只允许 `x86_64` 和 `arm64` 设备执行。
- 官方 Docker：使用当前 OpenWrt 官方软件源安装 `dockerd` / `docker` / `docker-compose` / `luci-app-dockerman`，不混用 iStoreOS 固件源，并把 Dockerman 提升到 LuCI 左侧一级「Docker」菜单，位置在「iStore」和「服务」之间。
- Arcane Docker 管理面板：安装 Docker / Compose，写入 `/opt/arcane/compose.yaml`，启动 `ghcr.io/getarcaneapp/manager:latest`，添加 LuCI 左侧一级「Arcane」入口，位置紧跟「Docker」，并支持卸载 Arcane 管理面板。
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
| `docker.sh` | 安装 / 卸载官方 OpenWrt Docker 和 LuCI Dockerman |
| `arcane.sh` | 安装 / 更新 / 卸载 Arcane Docker 管理面板 |
| `theme-argon.sh` | Argon 主题安装 |
| `doctor.sh` | 查看系统、架构、空间信息 |

## 注意

- 当前重点适配 OpenWrt 25.12+ / `apk`。
- overlay 扩容会修改分区表，执行前先备份配置。
- 基础初始化会恢复 OpenWrt 默认的 `uclient-fetch` wget；OpenWrt 25.12 的 apk 在部分机型上会被完整 wget / wget-nossl 影响。
- iStore 安装会先补 `curl` / `ca-bundle`，再从 `istore.linkease.com` / `istore.istoreos.com` / `repo.istoreos.com` 仓库直装，避开 GitHub 官方脚本超时。
- iStore 安装完成后会刷新 LuCI 菜单缓存、重启 Web 相关服务并启动 `tasks`，让软件中心尽量不重启系统就出现在菜单里。
- iStore 官方安装脚本只支持 `x86_64` 和 `arm64` 设备，其它架构会直接退出。
- 官方 OpenWrt 上不建议混用 iStoreOS 固件的软件源来安装“iStoreOS 版 Docker”；脚本的 Docker 入口只安装当前系统官方源里的 Docker、Compose 和 LuCI Dockerman，并把 Dockerman 从 LuCI「服务」提升到左侧一级「Docker」，菜单名称也统一为「Docker」，排序在「iStore」和「服务」之间。
- Docker 菜单迁移会同步修正 Dockerman 前端资源里的内部跳转路径，避免页面已经放到「Docker」一级菜单后，按钮和卡片仍跳回旧的 `admin/services/dockerman` 路径。
- Docker 菜单迁移还会写入一组隐藏兼容路由，让旧的 `admin/services/dockerman/container_new` 等缓存 URL 自动指向新的 `admin/docker/...` 路径。
- Docker 安装/更新后会删除 OpenWrt UCI 里的 `docker` 网络接口配置，只保留 Docker 自己运行时创建的 `docker0` bridge，并把防火墙 docker zone 直接绑定到 `docker0` 设备，避免重启后多出一个 LuCI「接口」并干扰代理分流；脚本还会安装 `openwrt-easy-docker-detach` 开机清理服务，防止 `dockerd` 重启时再次把 `network.docker` 写回。
- Docker 卸载会停止 Docker 服务并移除 Docker / Dockerd / Compose / LuCI Dockerman 包，菜单内会询问是否同时删除 `/opt/docker` 和 `/var/lib/docker` 数据目录；也可用 `DOCKER_UNINSTALL_DELETE_DATA=1 openwrt-easy --docker-uninstall` 跳过询问并直接删除数据。
- Arcane 依赖 Docker，脚本会安装 `dockerd` / `docker` / `docker-compose` 并启动 `/etc/init.d/dockerd`。建议先完成 overlay 扩容，避免 Docker 镜像占满系统空间。
- Arcane 官方容器镜像支持 `x86_64` / `arm64` / `armv7` / `riscv64`，其它架构会直接退出。
- Arcane 默认访问地址是 `http://<LAN-IP>:3552`，也会添加到 LuCI 左侧一级「Arcane」；默认账号 `arcane`，默认密码 `arcane-admin`，首次登录后请立即修改密码。
- Arcane 卸载会移除 Arcane 管理面板容器和 LuCI 入口，不会卸载 Docker，也不会删除其它容器/项目；菜单 5 会询问是否同时删除 `/opt/arcane`、`arcane_arcane-data` volume 和 Arcane 镜像缓存。`openwrt-easy --arcane-uninstall` 会优先使用本地缓存脚本执行，不会每次先下载；也可用 `ARCANE_UNINSTALL_DELETE_DATA=1 openwrt-easy --arcane-uninstall` 跳过询问并直接彻底删除。
- Arcane 默认使用 Docker host 网络模式，避开 OpenWrt Docker 端口映射在防火墙/nft 兼容层下可能无法从 LAN 访问的问题；如需恢复端口映射，可设置 `ARCANE_NETWORK_MODE=bridge`。
- Arcane 安装时会补齐 OpenWrt 防火墙 Docker zone 和 `lan -> docker` 转发，方便通过 Arcane 安装的普通 Compose 项目直接用 `http://<LAN-IP>:<映射端口>` 访问；该 zone 绑定 `docker0` 设备和 Docker 子网，不再依赖 OpenWrt 的 `network.docker` 接口。
- 通过 Arcane 安装 Docker 项目时，Arcane 会通过 `/var/run/docker.sock` 调用宿主机 Docker Engine；镜像实际由 OpenWrt 本机 `dockerd` 拉取，不是 Arcane 容器自己拉取。
- Arcane 默认清空 Docker registry mirror，让 `dockerd` 直连 Docker Hub / GHCR / LSCR / Quay 等官方 registry，按 OpenWrt 本机当前科学上网出口走，避免已有国外出口时反而绕到国内镜像源；如果你明确需要 mirror，可通过 `DOCKER_REGISTRY_MIRRORS="https://mirror1 https://mirror2"` 自定义，设置 `DOCKER_REGISTRY_MIRRORS_MODE=replace` 强制替换旧 mirror。预设值：`DOCKER_REGISTRY_MIRRORS=direct|foreign|global|proxy` 表示直连官方 registry；`DOCKER_REGISTRY_MIRRORS=istore` 使用 iStoreOS 旧配置中常见的 `http://mirror.baidubce.com`，`DOCKER_REGISTRY_MIRRORS=cn` 使用脚本内置国内候选。若你确实想保留已有 mirror，可设置 `DOCKER_REGISTRY_MIRRORS_MODE=keep`。
- 如果你的代理插件没有代理 OpenWrt 本机透明流量，但提供本机 HTTP 代理端口，可显式配置 Docker daemon 拉镜像代理，例如：`DOCKER_DAEMON_PROXY=http://127.0.0.1:7890 openwrt-easy --arcane`；清除代理可用 `DOCKER_DAEMON_PROXY=direct openwrt-easy --arcane`。
- Arcane 默认把项目镜像拉取超时 `DOCKER_IMAGE_PULL_TIMEOUT` 放宽到 `3600` 秒，避免国内网络拉大镜像时被 Arcane 10 分钟默认超时取消；可用 `ARCANE_DOCKER_IMAGE_PULL_TIMEOUT` 覆盖。
- Docker Hub mirror 只对 Docker Hub 镜像生效，不会加速 `ghcr.io/getarcaneapp/manager:latest` 这类 GHCR 镜像。
- Arcane 配置默认写入 `/opt/arcane`，可通过 `ARCANE_DIR`、`ARCANE_PORT`、`ARCANE_PROJECTS_DIR`、`ARCANE_APP_URL`、`ARCANE_NETWORK_MODE`、`ARCANE_DOCKER_IMAGE_PULL_TIMEOUT` 覆盖。

## 致谢

- iStore: <https://github.com/linkease/istore>
- Argon: <https://github.com/jerrykuku/luci-theme-argon>
- Arcane: <https://github.com/getarcaneapp/arcane>
