#!/usr/bin/env bash
# =============================================================================
# 本地复现 CI 的构建 + 冒烟测试（需要在有 Docker 的机器上运行）
#
#   ./scripts/verify-local.sh
#
# 与 .github/workflows/publish.yaml 的 smoke test 保持一致：
#   1) 未注册状态下起容器，必须以退出码 78 退出并打印引导
#   2) `virtuamesh version` 可执行（证明二进制与依赖完整）
# =============================================================================
set -euo pipefail

cd "$(dirname "$0")/.."

IMAGE="${IMAGE:-virtuamesh/virtuamesh-client:local-verify}"
PY="${PYTHON:-python3}"
command -v "${PY}" >/dev/null 2>&1 || PY=python

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

command -v docker >/dev/null 2>&1 || die "未找到 docker，请先安装/启动 Docker"
docker info >/dev/null 2>&1 || die "Docker 守护进程不可用（Docker Desktop 是否已启动？）"

step "解析官方下载页"
json=$("${PY}" scripts/resolve-release.py --json)
pick() { printf '%s' "${json}" | "${PY}" -c "import json,sys;print(json.load(sys.stdin).get('$1',''))"; }
version=$(pick version)
base_url=$(pick base_url)
platforms=$(pick platforms)

[ -n "${version}" ] || die "没解析到版本号"
[ -n "${base_url}" ] || die "没解析到下载目录"
printf '  版本: %s\n  下载目录: %s\n  官方架构: %s\n' "${version}" "${base_url}" "${platforms}"

step "构建镜像 ${IMAGE}（宿主架构）"
docker build \
    --build-arg VM_VERSION="${version}" \
    --build-arg VM_BASE_URL="${base_url}" \
    -t "${IMAGE}" .

step "冒烟 A：未注册状态应退出 78 并给出引导"
set +e
out=$(docker run --rm --cap-add NET_ADMIN --cap-add NET_RAW "${IMAGE}" 2>&1)
rc=$?
set -e
printf '%s\n' "${out}" | tail -n 12
if [ "${rc}" != "78" ]; then
    printf '\n!! 期望退出码 78，实际 %s\n' "${rc}" >&2
    exit 1
fi
printf '%s' "${out}" | grep -q "节点仍未注册" || die "缺少未注册引导提示"
printf '  OK: 退出码 78 + 引导提示\n'

step "冒烟 B：二进制可执行"
docker run --rm --entrypoint /opt/virtuamesh/virtuamesh "${IMAGE}" version

step "冒烟 C：真实入网（可选，需提供服务端与邀请码）"
if [ -n "${VIRTUAMESH_SERVER_URL:-}" ] && [ -n "${VIRTUAMESH_NETWORK_CODE:-}" ]; then
    docker run -d --name vm-client-verify \
        --cap-add NET_ADMIN --cap-add NET_RAW \
        --device /dev/net/tun \
        -e VIRTUAMESH_SERVER_URL="${VIRTUAMESH_SERVER_URL}" \
        -e VIRTUAMESH_NETWORK_CODE="${VIRTUAMESH_NETWORK_CODE}" \
        -e VIRTUAMESH_NODE_NAME=verify-local \
        "${IMAGE}" >/dev/null
    sleep 20
    docker exec vm-client-verify virtuamesh status || true
    docker rm -f vm-client-verify >/dev/null 2>&1 || true
else
    printf '  跳过（设置 VIRTUAMESH_SERVER_URL 与 VIRTUAMESH_NETWORK_CODE 可跑真实入网）\n'
fi

printf '\n✓ 本地验证通过（镜像 %s，版本 %s）\n' "${IMAGE}" "${version}"
