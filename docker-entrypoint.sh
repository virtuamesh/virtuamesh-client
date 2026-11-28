#!/bin/sh
# =============================================================================
# VirtuaMesh Client 容器入口
# 职责：
#   1. 确保 /dev/net/tun 存在（容器里需要 --device 挂载，缺失时尝试 mknod）
#   2. 首次启动生成 config.yaml（server_url / 主机名 / userspace WG）
#   3. 节点未注册时自动 login + register（凭据来自环境变量）
#   4. exec virtuamesh up（PID 1，能收到 docker stop 的 SIGTERM）
# =============================================================================
set -eu

log() { printf '[entrypoint] %s\n' "$*"; }
die() { printf '[entrypoint] ERROR: %s\n' "$*" >&2; exit 1; }

APP_HOME="${APP_HOME:-/opt/virtuamesh}"
CONF_DIR="${VIRTUAMESH_CONFIG_DIR:-/etc/virtuamesh}"
DATA_DIR="${VIRTUAMESH_DATA_DIR:-/var/lib/virtuamesh}"
CFG="${CONF_DIR}/config.yaml"

mkdir -p "${CONF_DIR}" "${DATA_DIR}"
chmod 700 "${DATA_DIR}" 2>/dev/null || true
# /run 在极小镜像或只读根文件系统里可能不可写，失败不影响运行
if [ -d /run ]; then mkdir -p /run/virtuamesh 2>/dev/null || true; fi

[ -x "${APP_HOME}/virtuamesh" ] || die "${APP_HOME}/virtuamesh 不存在，镜像构建不完整"

# ---------------------------------------------------------------------------
# 1) TUN 设备
#    docker 需要 --device /dev/net/tun；若宿主没有该节点，尝试自己创建一个
#    （需要 CAP_MKNOD）。失败不致命：kernel 模式下不需要 TUN，用户态模式才需要。
# ---------------------------------------------------------------------------
if [ ! -e /dev/net/tun ]; then
    if mkdir -p /dev/net 2>/dev/null && mknod /dev/net/tun c 10 200 2>/dev/null; then
        chmod 666 /dev/net/tun 2>/dev/null || true
        log "已创建 /dev/net/tun"
    else
        log "WARN: /dev/net/tun 不存在且创建失败，请用 --device /dev/net/tun 启动"
    fi
fi

# ---------------------------------------------------------------------------
# 2) 额外 CA（自建服务端用自签证书时，把 CA 放进这个目录即可）
# ---------------------------------------------------------------------------
if [ -d /usr/local/share/ca-certificates/virtuamesh-extra ]; then
    found=$(find /usr/local/share/ca-certificates/virtuamesh-extra -name '*.crt' -type f 2>/dev/null | wc -l | tr -d ' ')
    if [ "${found}" -gt 0 ]; then
        log "导入 ${found} 张自定义 CA 证书"
        update-ca-certificates >/dev/null 2>&1 || log "WARN: update-ca-certificates 失败"
    fi
fi

# ---------------------------------------------------------------------------
# 3) 初始配置
#    兼容历史镜像：如果配置存在但没有 server_url（空的默认配置），视为未初始化
# ---------------------------------------------------------------------------
if [ -f "${CFG}" ] && ! grep -q '^[[:space:]]*server_url:[[:space:]]*"[^"]' "${CFG}" 2>/dev/null; then
    log "检测到无 server_url 的空壳配置，重新生成"
    rm -f "${CFG}"
fi

if [ ! -f "${CFG}" ]; then
    SERVER_URL="${VIRTUAMESH_SERVER_URL:-}"
    if [ -z "${SERVER_URL}" ]; then
        log "WARN: 未设置 VIRTUAMESH_SERVER_URL，先写一份空配置，稍后可在容器内手工 init/login"
        SERVER_URL="https://control.virtuamesh.com"
    fi
    NODE_NAME="${VIRTUAMESH_NODE_NAME:-$(hostname)}"
    IFACE="${VIRTUAMESH_INTERFACE:-virtuamesh0}"
    MTU="${VIRTUAMESH_MTU:-1280}"
    WG_MODE="${VIRTUAMESH_WIREGUARD_MODE:-userspace}"
    API_PORT="${VIRTUAMESH_LOCAL_API_PORT:-52399}"
    LOG_LEVEL="${VIRTUAMESH_LOG_LEVEL:-info}"

    umask 077
    cat > "${CFG}" <<YAML
version: "1.0"

node:
  id: ""
  private_key: ""
  hostname: "${NODE_NAME}"

control:
  server_url: "${SERVER_URL}"
  node_token: ""
  servers: []

network:
  interface_name: "${IFACE}"
  virtual_ip: ""
  mtu: ${MTU}
  wireguard_mode: "${WG_MODE}"
  magic_dns:
    enabled: true
    suffix: "virtuamesh.com"
  exit_node:
    enabled: false
  subnet_router:
    enabled: false
    advertised_routes: []

api:
  local_api_port: ${API_PORT}

derp:
  servers: []

nat_traversal:
  stun_servers:
    - "stun://control.virtuamesh.com:53478"
  turn_servers: []

logging:
  level: "${LOG_LEVEL}"
  file_path: ""
  console_output: true
  max_file_size_mb: 10
  max_file_count: 7
  retained_days: 30
  json_format: false
  enable_audit_log: true
YAML
    log "已生成初始配置 ${CFG}（server=${SERVER_URL} host=${NODE_NAME} mode=${WG_MODE}）"
else
    log "复用已有配置 ${CFG}"
fi

# ---------------------------------------------------------------------------
# 4) 节点注册
#    `up` 要求配置里有 virtual_ip（由控制面在注册时下发），否则直接退出。
#    支持两条自动化路径：
#      A. 邀请码：VIRTUAMESH_NETWORK_CODE
#      B. 账号 + 网络 ID：VIRTUAMESH_EMAIL / VIRTUAMESH_PASSWORD / VIRTUAMESH_NETWORK_ID
# ---------------------------------------------------------------------------
has_vip() {
    grep -Eq '^[[:space:]]*virtual_ip:[[:space:]]*"?[0-9a-fA-F][0-9a-fA-F:.]*"?' "${CFG}" 2>/dev/null
}

if ! has_vip; then
    SERVER_URL="${VIRTUAMESH_SERVER_URL:-}"
    if [ -z "${SERVER_URL}" ]; then
        # 回退到配置里已有的 control.server_url（手工改过 config.yaml 的场景）
        SERVER_URL=$(sed -n 's/^[[:space:]]*server_url:[[:space:]]*"\([^"]*\)".*/\1/p' "${CFG}" | head -n 1)
    fi
    [ -n "${SERVER_URL}" ] || die "节点未注册，且无法确定服务端地址（设置 VIRTUAMESH_SERVER_URL 或手工 login）"
    INSECURE_FLAG=""
    if [ "${VIRTUAMESH_DEV:-}" = "1" ] || [ "${VIRTUAMESH_ALLOW_INSECURE:-}" = "true" ]; then
        INSECURE_FLAG="--insecure"
        log "WARN: 已启用证书校验跳过（仅用于自签证书的内网环境）"
    fi

    if [ -n "${VIRTUAMESH_EMAIL:-}" ] && [ -n "${VIRTUAMESH_PASSWORD:-}" ]; then
        log "登录控制面 ${SERVER_URL} ..."
        "${APP_HOME}/virtuamesh" login --server "${SERVER_URL}" \
            --email "${VIRTUAMESH_EMAIL}" --password "${VIRTUAMESH_PASSWORD}" \
            ${INSECURE_FLAG} || log "WARN: login 失败（可能已登录，继续尝试注册）"
    fi

    RETRY="${VIRTUAMESH_REGISTER_RETRY_SECONDS:-30}"
    TRIES="${VIRTUAMESH_REGISTER_MAX_TRIES:-5}"
    if [ -n "${VIRTUAMESH_NETWORK_CODE:-}" ] || [ -n "${VIRTUAMESH_NETWORK_ID:-}" ]; then
        attempt=1
        while [ "${attempt}" -le "${TRIES}" ] && ! has_vip; do
            log "注册节点（第 ${attempt}/${TRIES} 次）..."
            if [ -n "${VIRTUAMESH_NETWORK_CODE:-}" ]; then
                "${APP_HOME}/virtuamesh" register --server "${SERVER_URL}" \
                    --network-code "${VIRTUAMESH_NETWORK_CODE}" ${INSECURE_FLAG} || true
            else
                "${APP_HOME}/virtuamesh" register --server "${SERVER_URL}" \
                    --network-id "${VIRTUAMESH_NETWORK_ID}" ${INSECURE_FLAG} || true
            fi
            if has_vip; then
                break
            fi
            attempt=$((attempt + 1))
            # 需要管理员审批的场景：等一会儿再试（注册通过后配置里才会出现 virtual_ip）
            if [ "${attempt}" -le "${TRIES}" ]; then
                sleep "${RETRY}"
            fi
        done
    else
        log "未提供 VIRTUAMESH_NETWORK_CODE / VIRTUAMESH_NETWORK_ID，跳过自动注册"
    fi
fi

if ! has_vip; then
    cat >&2 <<'MSG'
[entrypoint] 节点仍未注册（配置里没有 virtual_ip），无法启动隧道。
  三种处理方式：
    1) 用邀请码自动注册：-e VIRTUAMESH_NETWORK_CODE=XXXXXX
    2) 用账号自动注册：  -e VIRTUAMESH_EMAIL=... -e VIRTUAMESH_PASSWORD=... -e VIRTUAMESH_NETWORK_ID=<GUID>
    3) 手工注册（容器内执行，配置卷持久化后下次启动直接复用）：
         docker exec -it <容器名> virtuamesh login --server https://你的服务端 --email 你的账号
         docker exec -it <容器名> virtuamesh register --network-code XXXXXX
         docker restart <容器名>
  如果是“等待管理员审批”，审批通过后重启容器会再次尝试注册。
MSG
    exit 78
fi

log "配置就绪，启动 virtuamesh ..."
cd "${APP_HOME}"
exec "$@"
