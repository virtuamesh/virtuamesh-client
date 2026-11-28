# =============================================================================
# VirtuaMesh Client —— 官方下载页二进制包的容器封装
# -----------------------------------------------------------------------------
# 把官方 Linux 客户端的 virtuamesh-linux-<arch>.tar.gz 解包进镜像，容器启动即
# `virtuamesh up` 接入 mesh。不在容器内编译源码。
#
# 基底：mcr.microsoft.com/dotnet/runtime-deps:10.0-noble
#       = Ubuntu 24.04 LTS (noble) + .NET 自包含程序的原生依赖。
#
# 架构：官方提供 x64 / arm64 / arm(v7) 三个 Linux 客户端包，因此本镜像支持
#       linux/amd64、linux/arm64、linux/arm/v7（由 TARGETARCH 自动选包）。
#
# 容器化前提（运行时，不是构建时）：
#   · --device /dev/net/tun  +  cap_add: NET_ADMIN, NET_RAW
#   · 建议 userspace WireGuard 模式（默认），不需要宿主内核模块
# =============================================================================

ARG BASE_IMAGE=mcr.microsoft.com/dotnet/runtime-deps:10.0-noble
FROM ${BASE_IMAGE}

ARG VM_VERSION=unknown
# 形如 https://download.virtuamesh.com/upload/download/<版本目录>
# 末尾按 TARGETARCH 拼 virtuamesh-linux-{x64|arm64|arm}.tar.gz
ARG VM_BASE_URL=""

LABEL org.opencontainers.image.title="VirtuaMesh Client" \
      org.opencontainers.image.description="VirtuaMesh 客户端（CLI + 本地控制 API），由官方 Linux 安装包封装" \
      org.opencontainers.image.version="${VM_VERSION}" \
      org.opencontainers.image.url="https://www.virtuamesh.com/download/" \
      org.opencontainers.image.source="https://github.com/virtuamesh/virtuamesh-client" \
      org.opencontainers.image.vendor="VirtuaMesh" \
      org.opencontainers.image.licenses="LicenseRef-VirtuaMesh-EULA" \
      org.opencontainers.image.base.name="docker.io/library/ubuntu:noble"

ENV DEBIAN_FRONTEND=noninteractive \
    DOTNET_EnableDiagnostics=0 \
    TZ=Asia/Shanghai \
    APP_HOME=/opt/virtuamesh \
    VIRTUAMESH_CONFIG_DIR=/etc/virtuamesh \
    VIRTUAMESH_DATA_DIR=/var/lib/virtuamesh

RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        ca-certificates \
        curl \
        tzdata \
        iproute2 \
        iptables \
        nftables \
        procps \
        kmod \
        wireguard-tools \
        iputils-ping \
        bind9-dnsutils \
        libcap2-bin; \
    rm -rf /var/lib/apt/lists/*

WORKDIR ${APP_HOME}

# ---- 官方客户端包 -----------------------------------------------------------
# TARGETARCH 只有 buildx/BuildKit 会自动注入；经典 `docker build` 下为空，
# 此时用宿主的 dpkg 架构兜底（amd64 / arm64 / armhf）。
RUN set -eux; \
    test -n "${VM_BASE_URL}" || { echo "ERROR: 必须通过 --build-arg VM_BASE_URL 指定官方下载目录" >&2; exit 1; }; \
    ARCH="${TARGETARCH:-}"; \
    if [ -z "${ARCH}" ]; then ARCH="$(dpkg --print-architecture)"; fi; \
    case "${ARCH}" in \
        amd64) PKG_ARCH=x64 ;; \
        arm64) PKG_ARCH=arm64 ;; \
        armhf|arm) PKG_ARCH=arm ;; \
        *) echo "ERROR: 不支持的架构 ${ARCH}（官方仅提供 x64/arm64/arm）" >&2; exit 1 ;; \
    esac; \
    url="${VM_BASE_URL}/virtuamesh-linux-${PKG_ARCH}.tar.gz"; \
    echo "下载 ${url}"; \
    curl -fsSL --retry 3 --retry-delay 5 --connect-timeout 20 -o /tmp/client.tgz "${url}"; \
    tar -xzf /tmp/client.tgz -C "${APP_HOME}"; \
    rm -f /tmp/client.tgz; \
    chmod +x "${APP_HOME}/virtuamesh"; \
    test -x "${APP_HOME}/virtuamesh"

# 目录要先建好：`version` 会往数据目录写审计日志、并可能初始化一份默认配置。
# 注意：
#   1) 自检必须用临时目录，否则会在镜像里留下空的 /etc/virtuamesh/config.yaml，
#      运行期入口脚本会误判为「已有配置」而跳过初始化；
#   2) 多架构构建时这条命令在 QEMU 下执行（arm64/armv7），加 timeout 防止极端情况下卡死。
RUN set -eux; \
    mkdir -p "${VIRTUAMESH_CONFIG_DIR}" "${VIRTUAMESH_DATA_DIR}" /run/virtuamesh; \
    chmod 700 "${VIRTUAMESH_DATA_DIR}"; \
    VIRTUAMESH_CONFIG_DIR=/tmp/vm-check VIRTUAMESH_DATA_DIR=/tmp/vm-check \
        timeout 300 "${APP_HOME}/virtuamesh" version; \
    rm -rf /tmp/vm-check; \
    test ! -e "${VIRTUAMESH_CONFIG_DIR}/config.yaml"

COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

VOLUME ["/etc/virtuamesh", "/var/lib/virtuamesh"]

# 52399 本地控制 API（HTTP，默认只监听回环；`up` 与 `serve-local` 都监听这个端口）
EXPOSE 52399

HEALTHCHECK --interval=30s --timeout=5s --start-period=45s --retries=3 \
    CMD curl -fsS -o /dev/null http://127.0.0.1:52399/health || exit 1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh"]
CMD ["/opt/virtuamesh/virtuamesh", "up"]
