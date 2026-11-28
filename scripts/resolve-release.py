#!/usr/bin/env python3
"""解析 VirtuaMesh 官方下载页数据接口，输出 Linux 客户端包的下载目录与可用架构。

数据源：https://api.virtuamesh.com/client/download/releases

与 server 项目的脚本区别：
  · 客户端是**多架构**（x64 / arm64 / arm），构建时由 Dockerfile 按 TARGETARCH 选包；
    因此这里只算出一个「版本目录 URL」，并逐个探测三种架构的包是否存在。
  · 官方三个架构的包都在同一版本目录下，目录名不一定等于 latest.version，
    所以用实际 filePath 反推目录，不能自己拼版本号。

用法：
  python3 scripts/resolve-release.py            # GitHub Actions outputs
  python3 scripts/resolve-release.py --json     # 本地调试
  python3 scripts/resolve-release.py --version 1.0.20261122.222600
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request

API_URL = "https://api.virtuamesh.com/client/download/releases"
DOWNLOAD_ROOT = "https://download.virtuamesh.com/upload/download"
UA = "virtuamesh-docker-build/1.0 (+https://github.com/virtuamesh/virtuamesh-client)"

# 官方包名 -> Docker 平台
ARCH_PACKAGES = {
    "x64": "virtuamesh-linux-x64.tar.gz",
    "arm64": "virtuamesh-linux-arm64.tar.gz",
    "arm": "virtuamesh-linux-arm.tar.gz",
}
PLATFORM_BY_ARCH = {
    "x64": "linux/amd64",
    "arm64": "linux/arm64",
    "arm": "linux/arm/v7",
}


def fetch_json(url: str) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def url_exists(url: str) -> bool:
    """探测文件是否存在。

    不用 HEAD：对象存储/CDN 在 CI 出口常对 HEAD 返回 403/405 或直接断开，
    本地能通、runner 上失败的情况真实发生过。改用 Range GET（只取 1 字节），
    200/206 都算存在，对 CDN 更友好。
    """
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Range": "bytes=0-0"})
    try:
        with urllib.request.urlopen(req, timeout=25) as resp:
            return resp.status in (200, 206)
    except urllib.error.HTTPError as exc:
        return exc.code in (200, 206)
    except Exception:
        return False


def find_path(files: list[dict], suffix: str) -> str | None:
    for item in files:
        path = (item.get("filePath") or "").strip()
        if path.endswith("/" + suffix):
            return path
    return None


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", default="", help="强制指定版本（默认取下载页最新）")
    parser.add_argument("--json", action="store_true", help="输出 JSON 而不是 Actions outputs")
    args = parser.parse_args()

    try:
        payload = fetch_json(API_URL)
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(f"ERROR: 下载页数据接口不可用: {exc}", file=sys.stderr)
        return 1

    latest = payload.get("latest") or {}
    files = latest.get("files") or []
    version = args.version.strip() or (latest.get("version") or "").strip()
    if not version:
        print("ERROR: 接口未返回版本号", file=sys.stderr)
        return 1

    x64_path = find_path(files, ARCH_PACKAGES["x64"])
    if args.version or not x64_path:
        base_url = f"{DOWNLOAD_ROOT}/{version}"
        # 钉版本时接口只给最新一版的 filePath，只能按约定路径逐个探测
        available = {
            arch: f"{base_url}/{pkg}"
            for arch, pkg in ARCH_PACKAGES.items()
            if url_exists(f"{base_url}/{pkg}")
        }
    else:
        base_url = x64_path[: -len("/" + ARCH_PACKAGES["x64"])]
        # 正常路径：接口已列出全部产物，直接用，零额外请求（最稳）
        available = {
            arch: path
            for arch, pkg in ARCH_PACKAGES.items()
            if (path := find_path(files, pkg))
        }

    if "x64" not in available:
        print(f"ERROR: 版本 {version} 没有可用的 x64 客户端包（{base_url}）", file=sys.stderr)
        return 1

    platforms = [PLATFORM_BY_ARCH[a] for a in ("x64", "arm64", "arm") if a in available]

    result = {
        "version": version,
        "base_url": base_url,
        "platforms": ",".join(platforms),
        "archs": ",".join(a for a in ("x64", "arm64", "arm") if a in available),
        "x64_url": available.get("x64", ""),
        "arm64_url": available.get("arm64", ""),
        "arm_url": available.get("arm", ""),
    }

    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
        return 0

    out = os.environ.get("GITHUB_OUTPUT")
    lines = [f"{k}={v}" for k, v in result.items()]
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    else:
        print("\n".join(lines))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
