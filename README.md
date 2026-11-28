# VirtuaMesh Client · Docker 镜像

[![publish-docker-image](https://github.com/virtuamesh/virtuamesh-client/actions/workflows/publish.yaml/badge.svg)](https://github.com/virtuamesh/virtuamesh-client/actions/workflows/publish.yaml)

把 **VirtuaMesh 客户端**（CLI + 本地控制 API + 用户态 WireGuard）打包成容器镜像，让 Linux 容器/服务器接入 mesh 网络。

- 镜像内容来自**官网下载页的官方安装包** `virtuamesh-linux-<arch>.tar.gz`，构建时才从官网拉取，仓库内不含任何厂商二进制。
- 基底是 **Ubuntu 24.04 LTS (noble)**（`mcr.microsoft.com/dotnet/runtime-deps:10.0-noble`），客户端是 self-contained 发布，自带 .NET 运行时。
- 多架构：`linux/amd64`、`linux/arm64`、`linux/arm/v7`（官方三个 Linux 客户端包全覆盖）。
- 默认 **userspace WireGuard**，宿主不需要装 wireguard 内核模块。

```bash
docker pull virtuamesh/virtuamesh-client:latest
```

> 本仓库只是**打包项目**，客户端本体是闭源软件，受厂商 EULA 约束（见 `NOTICE.md`）。本仓库脚本与文档以 Apache-2.0 授权。

---

## 目录

- [快速开始](#快速开始)
- [容器权限要求](#容器权限要求)
- [端口](#端口)
- [环境变量](#环境变量)
- [第一次启动：节点注册](#第一次启动节点注册)
- [三种典型用法](#三种典型用法)
- [持久化与迁移](#持久化与迁移)
- [镜像标签](#镜像标签)
- [自动发布工作流](#自动发布工作流)
- [限制与已知问题](#限制与已知问题)
- [故障排查](#故障排查)

---

## 快速开始

```bash
docker run -d --name virtuamesh-client \
  --cap-add NET_ADMIN --cap-add NET_RAW \
  --device /dev/net/tun \
  -v "$PWD/client-config:/etc/virtuamesh" \
  -v "$PWD/client-data:/var/lib/virtuamesh" \
  -e VIRTUAMESH_SERVER_URL=https://mesh.example.com:58443 \
  -e VIRTUAMESH_NETWORK_CODE=ABC123 \
  -e VIRTUAMESH_NODE_NAME=docker-01 \
  virtuamesh/virtuamesh-client:latest

docker logs -f virtuamesh-client
docker exec -it virtuamesh-client virtuamesh status
```

Compose：

```bash
cp .env.example .env      # 填服务端地址 + 邀请码
docker compose up -d
docker compose logs -f client
```

---

## 容器权限要求

| 需要 | 为什么 | 不给会怎样 |
| --- | --- | --- |
| `--device /dev/net/tun` | 用户态 WireGuard 通过 TUN 设备收发虚拟网卡流量 | `up` 建立隧道失败，状态显示 WireGuard 未建立 |
| `cap_add: NET_ADMIN` | 创建接口、增删路由、改 MTU、DNAT/转发 | 无法配置网络，直接失败 |
| `cap_add: NET_RAW` | ICMP / 探测 / 部分 socket 操作 | 连通性测试、部分探测失败 |
| `sysctls: net.ipv4.ip_forward=1` | 作子网路由器 / 出口节点时必须 | 转发不生效，其它节点访问不到该子网 |
| `/lib/modules:ro` + `SYS_MODULE` | **仅** kernel 模式（`VIRTUAMESH_WIREGUARD_MODE=kernel`）需要 | kernel 模式加载模块失败；用默认 userspace 模式则完全不需要 |

容器以 root 运行（需要改路由表）。若坚持非 root，请自行给二进制 `setcap cap_net_admin,cap_net_raw+ep` 并保证能打开 `/dev/net/tun`。

---

## 端口

| 端口 | 协议 | 方向 | 用途 | 配置键 | 说明 |
| --- | --- | --- | --- | --- | --- |
| `52399` | TCP | 入（本机） | **本地控制 API**（HTTP REST）：`status`/`traffic`/`top`/`exit-node`/`acl` 等命令和 GUI 都通过它读取状态 | `api.local_api_port` | 默认**只监听 127.0.0.1**；容器内 `docker exec` 可直连。要宿主机访问需 `VIRTUAMESH_LOCAL_API_BIND=0.0.0.0` |
| `52399` | TCP | — | `virtuamesh serve-local` 也监听这个端口（单独提供 REST 服务） | `api.local_api_port` 或 `serve-local --port` | 与 `up` 二选一，不要同时跑 |
| 随机高位端口 | UDP | 出 | 用户态 WireGuard 数据面（到对端/DERP 的连接） | — | 出站即可，**不需要**映射端口 |
| `51820` 等 | UDP | 双向 | kernel 模式下 WireGuard 的实际监听端口 | 配置文件 `network.*` | 仅 kernel 模式且需要被动直连时才要放行 |
| `50051` | TCP | — | 历史文档里的 CLI gRPC 端口 | — | **当前版本 CLI 不监听**，仅在 README 里残留；不要依赖 |

> 也就是说：**这个镜像正常情况下一个端口都不用对外映射**。它主动向外连服务端和中继，出站流量走 NAT 即可。

---

## 环境变量

### 1. 入口脚本用的（初始化 + 自动注册）

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `VIRTUAMESH_SERVER_URL` | `https://control.virtuamesh.com` | 控制面地址。也直接被客户端读取，覆盖 `config.yaml` 里的 `control.server_url` |
| `VIRTUAMESH_NETWORK_CODE` | 空 | 邀请码，首次启动自动 `register --network-code` |
| `VIRTUAMESH_NETWORK_ID` | 空 | 网络 GUID，配合账号登录时用 `register --network-id` |
| `VIRTUAMESH_EMAIL` | 空 | 账号邮箱，非交互 `login` |
| `VIRTUAMESH_PASSWORD` | 空 | 账号密码，非交互 `login`（建议用 secret 挂载而不是明文写进 compose） |
| `VIRTUAMESH_NODE_NAME` | 容器 hostname | 写进配置的 `node.hostname`，决定管理台里显示的节点名 |
| `VIRTUAMESH_INTERFACE` | `virtuamesh0` | 虚拟网卡名 |
| `VIRTUAMESH_MTU` | `1280` | MTU。跨公网/多层封装建议 ≤1280 |
| `VIRTUAMESH_WIREGUARD_MODE` | `userspace` | `userspace`（WireGuard.NET，无需内核模块）或 `kernel`（需宿主 wireguard 模块） |
| `VIRTUAMESH_LOG_LEVEL` | `info` | 写进配置的 `logging.level`（程序读配置，不直接读这个变量） |
| `VIRTUAMESH_ALLOW_INSECURE` | `false` | `true` 时注册跳过证书校验（等价 `VIRTUAMESH_DEV=1`），**仅自签内网测试** |
| `VIRTUAMESH_REGISTER_RETRY_SECONDS` | `30` | 注册失败后的重试间隔 |
| `VIRTUAMESH_REGISTER_MAX_TRIES` | `5` | 注册最多尝试次数（等管理员审批的场景可调大） |
| `TZ` | `Asia/Shanghai` | 时区 |
| `VM_IMAGE` / `VM_TAG` | `virtuamesh/virtuamesh-client` / `latest` | 仅 compose 用 |

### 2. 客户端程序自己读取的

| 变量 | 默认值 | 作用 |
| --- | --- | --- |
| `VIRTUAMESH_CONFIG_DIR` | `~/.config/virtuamesh`（镜像内 `/etc/virtuamesh`） | 配置目录，`config.yaml` 所在位置 |
| `VIRTUAMESH_DATA_DIR` | `~/.virtuamesh`（镜像内 `/var/lib/virtuamesh`） | 数据目录：节点私钥、日志、审计、流量历史、`local-api.port` |
| `VIRTUAMESH_SERVER_URL` | — | 覆盖 `control.server_url` |
| `VIRTUAMESH_NETWORK_ID` | — | 覆盖 `network.network_id` |
| `VIRTUAMESH_NODE_TOKEN` | — | 覆盖 `control.node_token`（已有节点令牌时可用它跳过注册） |
| `VIRTUAMESH_LOCAL_API_BIND` | 回环 | 本地 API 绑定地址；`0.0.0.0` 会对整个网络开放控制权限（有安全警告） |
| `VIRTUAMESH_DEV` | 未设置 | 开发模式；`1` 时允许跳过 TLS 校验。**生产不要设** |

> `VIRTUAMESH_GRPC_PORT` / `VIRTUAMESH_HTTP_PORT` 只出现在旧文档里，当前 CLI **不读取**，不要依赖。

---

## 第一次启动：节点注册

`virtuamesh up` 要求配置里已有 `virtual_ip`（由控制面在注册时下发）。所以容器首启会按下面的顺序处理：

1. 配置不存在 → 用环境变量生成 `/etc/virtuamesh/config.yaml`
2. 没有 `virtual_ip` → 尝试 `login`（有账号）+ `register`（有邀请码或网络 ID）
3. 注册成功 → `virtual_ip` 落盘 → `exec virtuamesh up`
4. 仍失败 → 打印引导并以退出码 **78** 退出（`restart: unless-stopped` 会重试）

三条路，任选：

```bash
# A) 邀请码（最省事）
-e VIRTUAMESH_NETWORK_CODE=ABC123

# B) 账号 + 网络 ID
-e VIRTUAMESH_EMAIL=me@example.com -e VIRTUAMESH_PASSWORD=*** -e VIRTUAMESH_NETWORK_ID=<GUID>

# C) 手工（配置卷会持久化，之后重启即复用）
docker exec -it virtuamesh-client virtuamesh login --server https://mesh.example.com:58443 --email me@example.com
docker exec -it virtuamesh-client virtuamesh register --network-code ABC123
docker restart virtuamesh-client
```

若网络开启了「新节点需管理员审批」：审批通过后重启容器，入口脚本会再注册一次（凭据已在，直接拿到虚拟 IP）。

---

## 三种典型用法

### 1. 业务容器借用隧道（最常用）

让业务容器共享客户端的网络命名空间，业务进程的所有流量自动走 mesh，且能直接访问 mesh 内其它节点的虚拟 IP：

```yaml
services:
  client:
    image: virtuamesh/virtuamesh-client:latest
    cap_add: [NET_ADMIN, NET_RAW]
    devices: ["/dev/net/tun:/dev/net/tun"]
    volumes: ["./client-config:/etc/virtuamesh", "./client-data:/var/lib/virtuamesh"]
    environment:
      VIRTUAMESH_SERVER_URL: https://mesh.example.com:58443
      VIRTUAMESH_NETWORK_CODE: ABC123

  app:
    image: nginx:alpine
    network_mode: "service:client"   # 关键：共享 client 的网络栈
    depends_on: [client]
```

### 2. 子网路由器（把整个局域网接进 mesh）

- 用 `network_mode: host` 启动客户端（容器直接改宿主路由表）
- 管理台把该节点设为 **Subnet Router** 并宣告网段
- 宿主放行转发：`iptables -A FORWARD -i virtuamesh0 -j ACCEPT`

### 3. 出口节点（Exit Node）

管理台把节点设为 Exit Node（或 `virtuamesh exit-node use <节点>`），再把其它节点的默认路由指向它。作出口节点的容器需要 `net.ipv4.ip_forward=1`（compose 已带）和对 `virtuamesh0` 的 NAT 规则。

---

## 持久化与迁移

```
/etc/virtuamesh/config.yaml   # 节点 ID、虚拟 IP、接口名、日志级别（含敏感身份信息）
/var/lib/virtuamesh/          # 私钥、日志、审计、流量历史、local-api.port
```

两个卷一起备份/迁移，就等价于搬走一台已入网的机器：

```bash
docker compose stop client
tar czf client-backup-$(date +%F).tar.gz client-config client-data
```

⚠️ `config.yaml` 与数据目录里的私钥等同节点身份，泄露等于别人可以冒充该节点。建议 `chmod 600`，不要进 Git。

---

## 镜像标签

| 标签 | 含义 |
| --- | --- |
| `latest` | 最新发布版本（多架构 manifest） |
| `1.0.20261122.222600` | 精确版本 |
| `1.0` | 当前 minor 线最新补丁 |

同一版本同时推到 `ghcr.io/virtuamesh/virtuamesh-client`。

---

## 自动发布工作流

`.github/workflows/publish.yaml`：

- 触发：每天 `03:40 UTC`、手动、`v*` tag、推 `main`（**推 main 只验证，不推送镜像**）
- 未配置 `DOCKERHUB_TOKEN` 时自动降级为验证模式：`docker build`（宿主架构）+ 冒烟，不推送、不发 Release

1. 每天 `03:40 UTC` 定时 + 手动 + `v*` tag 触发
2. `scripts/resolve-release.py` 读下载页接口，取版本号与版本目录，**逐个 HEAD 探测** x64/arm64/arm 三个包是否存在
3. Docker Hub 已有同版本 tag 且非强制 → 跳过
4. `docker buildx` 多架构构建（amd64 / arm64 / arm/v7），Dockerfile 按 `TARGETARCH` 选对应 tar 包
5. 冒烟测试：未注册状态下必须打印引导并以 78 退出；`virtuamesh version` 必须可执行
6. `gh release create` 发版

Secrets：`DOCKERHUB_USERNAME`、`DOCKERHUB_TOKEN`（Access Token，权限 Read & Write）。
命名空间不是 `virtuamesh` 时，用仓库变量 `DOCKERHUB_NAMESPACE` 覆盖，无需改代码。

本地构建：

```bash
python3 scripts/resolve-release.py --json     # 拿 base_url
docker build --build-arg VM_VERSION=1.0.20261122.222600 \
  --build-arg VM_BASE_URL=https://download.virtuamesh.com/upload/download/1.0.20261122.222600 \
  -t virtuamesh/virtuamesh-client:dev .
```

一条命令复现 CI 的「构建 + 冒烟」（需要本机有 Docker）：

```bash
./scripts/verify-local.sh

# 顺带跑一次真实入网（可选）
VIRTUAMESH_SERVER_URL=https://mesh.example.com:58443 \
VIRTUAMESH_NETWORK_CODE=ABC123 \
./scripts/verify-local.sh
```

---

## 限制与已知问题

| 限制 | 说明 |
| --- | --- |
| 没有 GUI | 镜像里只有 CLI；桌面端（Windows/macOS GUI）不在容器里运行 |
| kernel 模式依赖宿主 | 需要宿主已加载 wireguard 模块并挂 `/lib/modules`，且容器加 `SYS_MODULE`；否则用默认 userspace |
| Android/iOS 不适用 | 移动端走系统 VPN API，不能容器化 |
| `docker stop` 收尾 | 默认 `stop_grace_period: 30s`；若宿主 10 秒就 SIGKILL，可能残留路由（下次 `up` 会自动清理 Windows 侧残留，Linux 侧重启容器即可） |
| 本地 API 无强鉴权 | 除 `/health` 外都要求 `X-Auth-Token`（token 文件分发给同机进程），所以**不要把 52399 暴露到公网** |
| 与宿主 VPN 共存 | 容器内路由改动都发生在容器网络命名空间；`network_mode: host` 时才会影响宿主 |

---

## 故障排查

| 现象 | 处理 |
| --- | --- |
| 退出码 78 + “节点仍未注册” | 检查 `VIRTUAMESH_NETWORK_CODE` 是否有效/过期，或网络是否要求审批 |
| `login` 报证书错误 | 自签服务端：挂载 CA 到 `/usr/local/share/ca-certificates/virtuamesh-extra/xxx.crt`；临时可用 `VIRTUAMESH_ALLOW_INSECURE=true` |
| 状态显示 WireGuard 未建立 | 多半是缺 `/dev/net/tun` 或 `NET_ADMIN`；`docker inspect` 看 Devices/CapAdd |
| MTU 导致大包不通（SSH/HTTPS 卡住） | 把 `VIRTUAMESH_MTU` 降到 1280 或 1200 |
| 业务容器连不上 mesh | 业务容器没写 `network_mode: "service:client"`，或客户端未 connected |
| 需要看实时状态 | `docker exec -it virtuamesh-client virtuamesh status` / `virtuamesh peers` / `virtuamesh traffic` |
| 日志太少 | `VIRTUAMESH_LOG_LEVEL=debug` 后重启；或 `virtuamesh logs --follow` |

---

## 许可

- 本仓库构建脚本与文档：Apache-2.0
- VirtuaMesh 客户端二进制：厂商 EULA（`NOTICE.md`）
- 系统包与基底镜像：各自原有许可
