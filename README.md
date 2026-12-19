# dockerimage-builder

用于构建并发布自托管应用容器镜像的仓库。

## Paseo + DeepSeek Harness (DSH)

在官方 Paseo daemon / Web UI 镜像中加入可自动下载与更新的 DeepSeek Harness，并通过 `paseo-dsh-direct` 插件把 DSH 接成 Paseo 的 Provider。

- [Dockerfile](paseo/Dockerfile)：官方 Paseo 镜像 + Node 24 + 构建时预装 DSH 种子 + 持久 SDK 目录。
- [手动构建工作流](.github/workflows/paseo-dsh.yml)：只支持 `workflow_dispatch`；每次触发自动解析当时的 Paseo、DSH、插件最新兼容版本，构建并推送 `linux/amd64` / `linux/arm64` 到 GHCR。
- [部署与使用说明](paseo/README.md)：`docker compose` 启动、持久目录、DSH 自动更新机制、环境变量和排错。

镜像默认发布为 `ghcr.io/<owner>/paseo-dsh`：

- `latest`
- `paseo-<Paseo 版本>-dsh-<DSH 版本>`（例如 `paseo-0.22.0-dsh-0.3.0-rc.4`）
- 上述标签的 `-amd64` / `-arm64` 单架构版本

手动触发入口：<https://github.com/delichik/dockerimage-builder/actions/workflows/paseo-dsh.yml>

## nanobot

## cultivation-world-simulator
