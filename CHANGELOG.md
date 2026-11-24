# Changelog

## 0.4.12

- 修复菜单 2 在 EXT4 固件上直接退出：根据真实挂载设备自动识别根分区，原地扩大分区后使用独立的 `resize2fs` 包扩展文件系统，不格式化、不迁移数据、不改 fstab。
- EXT4 分支仅允许 GPT/MBR 的末尾普通根分区向后扩容；校验分区起点、扇区大小和内核容量，确认后备份磁盘首尾分区表，支持重启后重新运行完成扩容。大小表示根分区扩容后的总容量。
- 处理官方 EXT4 镜像的在线扩容限制：匹配已知 Invalid argument 错误后，需再次确认只读维护与立即重启；只读验证失败或其他文件系统错误不强制扩容。
- 保留原 overlayfs 扩容流程；验证范围与操作说明见 [扩容说明](docs/expansion.md)。

## 0.4.11

- Arcane 安装 / 更新会删除 OpenWrt UCI 里的 `network.docker` 接口，避免 OpenClash / PassWall 等分流插件把 Docker 当作普通接口后影响国内直连；同时规范唯一 Docker 防火墙 zone，并直接关联 `docker0`、Docker Compose 的 `br-*` bridge 和 Docker 子网，普通 Compose 项目继续使用 `ports: 主机端口:容器端口` 即可。
- Arcane 安装 / 更新会自动选择适合 Docker `overlay2` 的数据目录：优先独立挂载的 `/opt/docker`，否则使用真实 ext4/xfs/btrfs 的 `/overlay/docker`；已有非 Arcane 容器或镜像时不会自动切换，避免影响现有项目。
- Arcane 安装 / 更新时会显示 Docker 存储驱动、Docker Root Dir、所在分区和可用空间；检测到 `vfs` 或 Docker 数据目录位于 `overlayfs:/overlay` 时会提示空间虚胖和大镜像拉取风险。
- 移除单独的官方 OpenWrt Docker / LuCI Dockerman 管理入口，不再下载 `docker.sh`，也不再提供 `openwrt-easy --docker` / `openwrt-easy --docker-uninstall`。
- 菜单 4 改回直接安装 / 更新 Arcane，菜单 5 保留卸载 Arcane；命令行继续保留 `openwrt-easy --arcane` 和 `openwrt-easy --arcane-uninstall`。
- Arcane 安装 / 更新时会清理旧版脚本和 Dockerman 写入的 LuCI 菜单文件，LuCI 左侧只保留「Arcane」入口。

## 0.4.10

- 菜单 4 改为 Docker / Arcane 管理二级菜单，可选择安装官方 OpenWrt Docker、安装 Arcane、卸载 Arcane、卸载 Docker、查看 Docker 状态。
- 新增 `docker.sh` 和命令行参数 `openwrt-easy --docker` / `openwrt-easy --docker-uninstall`，安装当前 OpenWrt 官方源里的 `dockerd` / `docker` / `docker-compose` / `luci-app-dockerman`，不混用 iStoreOS 固件源。
- 官方 Docker 安装后会把 LuCI Dockerman 从「服务」提升到左侧一级「Docker」菜单，并把菜单名称统一为「Docker」；Arcane 的 LuCI 入口改为左侧一级「Arcane」。
- Docker / Arcane 一级菜单排序固定在「iStore」和「服务」之间，避免继承 Dockerman 原始排序后跑到左侧菜单底部。
- Docker 菜单会额外写入脚本自己的 LuCI 父菜单定义，显式固定 `admin/docker` 的标题和排序，避免 LuCI 从 Dockerman 子菜单推导顶层位置。
- Docker 菜单迁移会同步修正 Dockerman 前端资源里的内部 URL，避免页面迁到 `admin/docker` 后按钮、卡片、编辑/导出等操作仍跳向旧的 `admin/services/dockerman` 路径。
- Docker 菜单迁移会额外写入隐藏兼容路由，把旧的 `admin/services/dockerman/*` 入口 alias 到新的 `admin/docker/*`，避免浏览器或 LuCI 缓存旧 URL 时出现 404。
- Docker 安装会显式补装 Dockerman 常用运行依赖 `ttyd`、`ucode-mod-socket`、`luci-lib-docker`，避免包管理器依赖状态异常时 LuCI 功能缺失。
- Docker 安装/Arcane 安装会删除 OpenWrt UCI 里的 `network.docker` 和 `device docker0` 配置，只保留 Docker 自己运行时创建的 `docker0` bridge；防火墙 docker zone 改为直接绑定 `docker0` 设备，避免重启后 LuCI「接口」多出 docker 并干扰代理分流。
- 新增 `openwrt-easy-docker-detach` 开机清理服务，修复 `dockerd` 重启时再次执行 `uciadd`、把 `network.docker` 写回 LuCI「接口」的问题；同时会合并重复的 Docker 防火墙 zone，避免 `fw4` 因重复 `docker_devices` 失败。
- Docker 卸载流程会在菜单内询问是否删除 `/opt/docker` 和 `/var/lib/docker` 数据目录，避免普通卸载后还要再手动输入环境变量命令。
- 菜单移除 KSpeeder 安装入口，`bootstrap.sh` 不再下载 `kspeeder.sh`，并会清理设备上旧缓存的 `kspeeder.sh`；README 移除 KSpeeder 用法说明。
- 菜单新增 Arcane 卸载入口，命令行新增 `openwrt-easy --arcane-uninstall`；卸载默认只移除 Arcane 管理面板容器和 LuCI 入口，保留 Docker、其它容器/项目以及 `/opt/arcane` 数据。
- 保留一个兼容空壳 `kspeeder.sh`，避免旧版 `/usr/bin/openwrt-easy` 启动器继续请求该文件时报 404；新版 bootstrap 会自动覆盖 `/usr/bin/openwrt-easy` 本体，减少旧下载列表残留。
- Arcane 安装时明确提示镜像拉取路径：通过 `/var/run/docker.sock` 调用宿主机 Docker Engine，实际由 OpenWrt 本机 `dockerd` 拉取镜像。
- Arcane 默认清空 Docker registry mirror，让 `dockerd` 按 OpenWrt 本机当前网络出口直连官方 registry；如需保留旧 mirror，可设置 `DOCKER_REGISTRY_MIRRORS_MODE=keep`。
- 新增可选 Docker daemon 代理配置：`DOCKER_DAEMON_PROXY=http://127.0.0.1:7890 openwrt-easy --arcane`，用于代理插件只提供本机 HTTP 代理、不代理 OpenWrt 本机透明流量的场景。
- `openwrt-easy --arcane-uninstall` 优先使用本地缓存脚本执行，避免卸载这种本地操作每次都先刷新下载。
- `ARCANE_UNINSTALL_DELETE_DATA=1 openwrt-easy --arcane-uninstall` 现在会同时删除 Arcane 镜像缓存；也可单独用 `ARCANE_UNINSTALL_DELETE_IMAGE=1` 删除镜像缓存。
- Arcane 卸载流程会在菜单内询问是否彻底删除配置、volume 和镜像缓存，避免菜单 5 普通卸载后还要再手动输入环境变量命令。
- Arcane 安装/重跑时会合并重复的 Docker 防火墙 zone，避免 firewall4 因重复生成 `docker_devices` 而无法重启防火墙。

## 0.4.9

- 增加 KSpeeder 可选 Docker 本地加速入口：菜单新增选项 5，命令行新增 `--kspeeder`。
- 新增 `kspeeder.sh`，自动安装 Docker 依赖、下载官方 `ks-cli`、用 Docker Compose 部署 KSpeeder，并把 Docker mirror 设置为 `https://registry.linkease.net:5443`。
- `arcane.sh` 新增 `DOCKER_REGISTRY_MIRRORS=istore|cn|kspeeder` 预设；其中 `istore` 使用 iStoreOS 旧配置中常见的 `http://mirror.baidubce.com`。
- Arcane 默认不再主动写入 Docker Hub mirror，并会清除本脚本曾经写入的国内 / KSpeeder mirror；新增 `DOCKER_REGISTRY_MIRRORS=direct|foreign|global|proxy` 预设，配合 `DOCKER_REGISTRY_MIRRORS_MODE=replace` 可清除所有旧 mirror，让 Docker 走当前网络出口。
- Arcane 默认把项目镜像拉取超时 `DOCKER_IMAGE_PULL_TIMEOUT` 放宽到 3600 秒，并补充 `REGISTRY_TIMEOUT` / `DOCKER_API_TIMEOUT`，避免国内网络拉镜像时被 Arcane 默认 10 分钟超时取消。
- README 补充 Docker mirror 预设、KSpeeder 用法、管理端口和与 Arcane 的配合说明。

## 0.4.8

- 增加 Arcane Docker 管理面板一键安装入口：菜单新增选项 4，命令行新增 `--arcane`。
- 新增 `arcane.sh`，自动安装 `dockerd` / `docker` / `docker-compose`，生成 `/opt/arcane/compose.yaml` 和密钥配置，并启动官方 `ghcr.io/getarcaneapp/manager:latest` 容器。
- Arcane 安装后会自动添加 LuCI「服务 -> Arcane」入口，页面内嵌 Arcane 并提供新窗口打开按钮。
- README 补充 Arcane 使用命令、默认访问地址、默认账号密码和 Docker 空间注意事项。
- Bootstrap 默认刷新已缓存脚本，避免旧 `menu.sh` 留在设备上导致新增菜单项不可见；下载失败时仍会回退本地缓存。
- Arcane 安装时增强 Docker 启动流程：等待 daemon 就绪，必要时停服后补跑 `dockerd uciadd`，失败时输出 init 状态、`docker info`、系统日志和内核日志。
- Arcane 密钥生成增加 `hexdump` / `sha256sum` fallback，并在缺少随机数工具时尝试补装 `openssl-util` 或 `coreutils-od`。
- 修正 Arcane 访问地址生成：当 OpenWrt LAN IP 带 CIDR 后缀时，自动去掉 `/24`，并修复旧 `.env` 中已经写入的错误 URL。
- Arcane 默认改用 Docker host 网络模式，避开 OpenWrt Docker 端口映射在防火墙/nft 兼容层下可能无法从 LAN 访问的问题；安装后会检测本机 Web 端口并输出容器日志诊断。
- Arcane 安装时会补齐 OpenWrt 防火墙 Docker zone 和 `lan -> docker` 转发，解决通过 Arcane 安装的普通 Docker Compose 项目端口映射后从局域网打不开的问题。
- Arcane 安装时曾补充 Docker Hub 镜像加速；0.4.9 起默认改为走当前网络出口，避免已有国外出口时被国内 mirror 拖慢。

## 0.4.7

- iStore 安装后改为明确重启 `rpcd` / `uhttpd` / `nginx`，并启动 `tasks` 服务，解决只清缓存后仍要重启系统才显示菜单的问题。
- PassWall `.run` 安装完成后刷新防火墙和 dnsmasq 运行态，并 enable/start `passwall`、`passwall_server` 服务，减少必须重启软路由才稳定的问题。

## 0.4.6

- iStore 安装完成后刷新 LuCI 菜单缓存并 reload Web 相关服务，减少必须重启系统才显示软件中心的问题。
- 基础初始化增加时区设置，统一写入 `Asia/Shanghai` / `CST-8`。
- PassWall `.run` 安装前先补装并校验 `kmod-nft-socket`、`kmod-nft-tproxy`，避免安装完成后运行时报 nftables 透明代理基础依赖缺失。

## 0.4.5

- 修复 PassWall `.run` 手动执行 postinst 时，OpenWrt `/lib/functions.sh` 在 `set -u` 下因 `IPKG_INSTROOT` 未定义导致安装中断的问题。

## 0.4.4

- README 将国内首装命令改为 Gitee + `wget` 优先，避免新刷机系统没有 `curl` 时复制推荐命令直接失败。

## 0.4.3

- PassWall `.run` 安装时抑制 APK 自带的 `rpcd reload`，避免通过 iStore 安装仍触发 LuCI “丢失登录状态”弹窗。
- PassWall 安装后补齐默认核心路径，并校验 `/usr/bin/xray`、`/usr/bin/sing-box`，避免 VLESS 订阅因核心未识别被全部跳过。
- 通用 LuCI 刷新逻辑改为只清缓存，不再重启或 reload Web 登录相关服务。

## 0.4.2

- iStore 安装默认改为仓库直装，避开 GitHub 官方 `istore-reinstall.run` 在国内网络下长时间超时。
- iStore 安装前主动补装 `curl` / `ca-bundle`，解决新刷机后只有 `wget` 时后续安装不完整的问题。
- README 增加无 `curl` 环境下的 Gitee `wget` 首装命令。

## 0.4.1

- PassWall `.run` 安装包不再重启 `rpcd` / `uhttpd`，避免通过 iStore 安装时触发 LuCI “丢失登录状态”弹窗。

## 0.4.0

- 菜单移除 PassWall 在线安装、本地 APK 安装和 `/tmp/passwall-run` 安装入口，PassWall 改由 iStore 安装。
- bootstrap 不再下载 PassWall 相关脚本，避免国内网络下被 Gitee 451 或 GitHub 超时拖慢菜单启动。
- 下载函数增加总超时，避免 iStore 某个下载源长时间卡住不切换。

## 0.3.7

- PassWall 在线、本地 APK 和 `.run` 安装后自动补装 `kmod-nft-socket`、`kmod-nft-tproxy`。
- 更新 `.run` 打包模板，新打包的 PassWall 安装包会检查 nftables 透明代理内核依赖。

## 0.3.6

- 修复 `download_file` 内部变量覆盖调用方 `tmp` 的问题，避免 iStore 官方脚本下载后被误判为空文件。

## 0.3.5

- iStore 安装增加多 URL 尝试，GitHub 官方 `.run` 下载失败时自动回退。
- 增加 iStore 仓库直装 fallback，从 `luci-app-store` 中提取 `is-opkg` 后安装核心包。
- 通用下载函数不再无条件调用不兼容的 `wget --no-check-certificate`。

## 0.3.4

- 修正 wget 恢复逻辑：OpenWrt 默认应恢复到 `uclient-fetch`，不是 BusyBox。
- 只有 BusyBox 确认带 wget applet 时才回退使用 BusyBox，避免 `wgetwget: applet not found`。

## 0.3.3

- 基础初始化改为先恢复 BusyBox wget，再执行 `apk update`。
- 不再安装 `wget-ssl`；完整 wget / wget-nossl 在部分 OpenWrt 25.12 设备上会导致 apk 下载索引失败。
- 清理上次失败安装残留在 apk world 里的初始化包名，避免后续安装一直被缺失包阻塞。

## 0.3.2

- bootstrap 下载顺序改为主源、Gitee、GitHub，避免指定 Gitee 后无法回退 GitHub。
- 下载失败不再使用不兼容的 `wget --no-check-certificate`，除非当前 wget 明确支持。
- PassWall 相关脚本被 Gitee 返回 451 时不再阻塞菜单启动。

## 0.3.1

- bootstrap 下载子脚本时增加 GitHub/Gitee 双源 fallback，国内网络可直接用 `RAW_BASE` 指定 Gitee。
- 基础初始化不再安装会影响 HTTPS 下载的 `wget-nossl`，改用 `wget-ssl`。
- apk 安装失败时清理缓存、更新列表并重试一次，减少截断包导致的连续失败。

## 0.3.0

- 增加 iStore 软件中心安装入口，调用官方 `istore-reinstall.run`。
- 安装前限制架构，只允许 `x86_64` 和 `arm64` 设备继续执行。
- 菜单、命令行和 README 增加 `--istore` 用法。

## 0.2.0

- 增加 PassWall 自解压 `.run` 包构建脚本，默认打包 `x86_64`、`aarch64_generic`、`aarch64_a53`、`aarch64_a72`。
- 菜单增加 `/tmp/passwall-run` 本地 `.run` 安装入口。
- README 增加 `.run` 离线安装和维护者打包说明。

## 0.1.0

- 新建官方原版 OpenWrt 首次安装辅助项目。
- 增加菜单入口、基础初始化、overlay 扩容、PassWall 安装、Argon 主题、系统信息检查。
- 增加 Windows 电脑端 PassWall APK 离线下载工具。
