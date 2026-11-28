# NOTICE / 分发与许可说明

本仓库（Dockerfile、入口脚本、GitHub Actions 工作流、文档）以 **Apache License 2.0** 授权。

镜像内包含的 **VirtuaMesh Client 二进制**是厂商的闭源软件，**不适用** Apache-2.0，使用受厂商最终用户许可协议（EULA，随安装包提供）约束。EULA 授予的是「在你拥有或控制的设备上安装并运行」的权利，**未明确授予公开再分发（redistribution）的权利**。

## 发布公开镜像前请确认

1. 你是否为版权持有人或其授权方；
2. 若不是，建议：把镜像设为 **private**，或只在构建阶段从官网拉取安装包（本仓库即此形态，仓库内不含任何厂商二进制）；
3. 公开镜像须在仓库描述中显著标注 **非官方镜像 / unofficial**。

## 本仓库不含厂商二进制

所有二进制都在 `docker build` 阶段从 `download.virtuamesh.com` 下载，仓库内不提交任何 `.tar.gz` / `.deb`。

## 商标

VirtuaMesh 名称与标识归其权利人所有，本仓库仅作描述性使用。
