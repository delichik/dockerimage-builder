# Paseo + DeepSeek Harness (DSH) 容器镜像

[Paseo](https://github.com/getpaseo/paseo) daemon / Web UI + [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness)（DSH）的自托管镜像方案。

- 直接继承官方 Paseo 镜像，补齐 DSH 所需的 Node 24 工具链。
- 用 [`paseo-dsh-direct`](https://www.npmjs.com/package/paseo-dsh-direct) 把 DSH 接成 Paseo 的 Provider（界面中显示 **DeepSeek Harness**，Provider ID 为 `dsh-pi`）。
- GitHub Actions **只能手动触发**；每次触发都解析当时最新的 Paseo、DSH 与插件版本，构建双架构镜像并发布到 GHCR。
- DSH 自带“首次用镜像内版本、之后仅在 npm 有更新时下载”的持久化脚本：
  - 代码目录固定为 `/workspace`；
  - SDK 目录固定为 `/opt/dsh`；
  - Paseo 状态固定为 `/home/paseo`；
  - 重启、重建、删除再拉起容器，只要这三个挂载目录还在，就不会重复下载已安装的 DSH。

## 当前默认版本

以下版本是编写本文时（2026-12-19）上游最新版，也是 Dockerfile 本地构建的默认值。GitHub Actions 不依赖这些默认值，每次手动触发时都会动态解析最新兼容版本。

| 组件 | 版本 / 镜像 |
| --- | --- |
| Paseo | `0.22.0`（`ghcr.io/getpaseo/paseo:0.22.0`） |
| DeepSeek Harness | `latest`，当时解析为 `0.3.0-rc.4` |
| paseo-dsh-direct | `0.3.2` |
| Node 工具链 | `node:24.22.3-bookworm-slim` |
| DSH 兼容线 | `0.3.*` |

DSH 0.3.x 的 `engines.node` 为 `^24.22.3 || >=26.13.1`，而官方 Paseo 0.22.0 镜像内置 Node 22.24.0。本 Dockerfile 因此从官方 Node 24 镜像复制 `/usr/local` 替换基础镜像的 Node/npm；Paseo 自身支持 `node >=22.16.0`，其运行时保留在 `/opt/paseo`，原生依赖（node-pty 1.2 等）使用 N-API。

## 文件结构

```text
.
├── .github/workflows/paseo-dsh.yml  # 仅手动触发：解析版本→双架构构建→合并 manifest
└── paseo/
    ├── Dockerfile                  # Paseo + Node 24 + DSH 种子 + 插件引导
    ├── docker-compose.yml          # 固定目录、端口、健康检查、发布配置
    ├── .env.example                # 复制为 .env 后修改
    ├── .dockerignore
    ├── README.md
    ├── scripts/
    │   ├── entrypoint.sh           # 种子复制→DSH 检查/更新→启动 Paseo→对齐插件
    │   ├── dsh-update.sh           # 下载、复用、校验、切换和清理 DSH 版本
    │   └── sync-plugin.sh          # 确保 paseo-dsh-direct 安装、启用并运行
    ├── workspace/.gitkeep          # 固定代码目录，容器内 /workspace
    ├── sdk/.gitkeep                # 固定 SDK 目录，容器内 /opt/dsh
    └── data/                       # 运行时生成：Paseo 状态、插件和 DSH profile
```

## GitHub Actions：手动打包

入口：<https://github.com/delichik/dockerimage-builder/actions/workflows/paseo-dsh.yml>

1. 打开 **Actions → Build Paseo + DSH image**。
2. 点击 **Run workflow**，选择 `main` 分支并确认。
3. 等待 `resolve`、`Build linux/amd64`、`Build linux/arm64`、`Publish multi-architecture image` 四个 Job 成功。

工作流只有一个触发器：

```yaml
on:
  workflow_dispatch:
```

没有 `push`、`pull_request`、`schedule` 触发，也不会连 SSH 部署服务器；它负责构建并发布镜像，部署机随后 `docker compose pull && docker compose up -d`。

### 每次手动触发时解析什么

`resolve` Job 每一步都会请求上游；不使用仓库里写死的“最新版本”：

1. **Paseo**：读取 GitHub 最新正式 Release（`repos/getpaseo/paseo/releases/latest`），去掉 `v` 前缀，并用 `docker manifest inspect` 确认 `ghcr.io/getpaseo/paseo:<版本>` 存在。
2. **paseo-dsh-direct**：读取 npm `@latest` 版本。
3. **DSH**：读取 npm `@deepseek-ai/dsh@latest` 版本。
4. **兼容性校验**：插件的 `major.minor` 跟随支持的 DSH 线（例如插件 `0.3.x` ↔ DSH `0.3.*`）。若最新 DSH 已跨到插件尚不支持的新线，工作流在构建前直接失败并报错，不会悄悄混用不兼容版本；等兼容插件发布后再触发即可。
5. 把解析到的版本作为 `build-args` 传给两个架构的 Docker 构建；插件版本同时写入镜像环境变量。

当前一次触发会解析出的标签示例：

```text
ghcr.io/delichik/paseo-dsh:latest
ghcr.io/delichik/paseo-dsh:paseo-0.22.0-dsh-0.3.0-rc.4
ghcr.io/delichik/paseo-dsh:paseo-0.22.0-dsh-0.3.0-rc.4-amd64
ghcr.io/delichik/paseo-dsh:paseo-0.22.0-dsh-0.3.0-rc.4-arm64
```

`latest` 会在两个架构都构建成功并合并 manifest 后才更新；任一架构失败时不会发布新的 `latest`。DSH 版本里的 `+build` 元数据在 Docker 标签中会替换成 `-`。

### 权限与 GHCR

工作流声明 `contents: read`、`packages: write`，使用 `GITHUB_TOKEN` 登录 GHCR；不需要额外 PAT。

- 如果仓库是公开的但 Package 默认私有，请在 GitHub 的该 Package 设置里把可见性改成 Public，否则部署机需要先 `docker login ghcr.io`。
- 工作流用 `github.repository_owner` 的小写形式组成镜像名，并沿用本仓库“每个应用一个包”的做法，包名为 `paseo-dsh`。
- 连续点击两次会由 `concurrency` 排队，不会互相取消。

## 用 Docker Compose 部署

### 1. 准备配置

```bash
cd paseo
cp .env.example .env
```

至少修改 `.env` 中的：

```dotenv
PASEO_PASSWORD=换成一个足够长的随机密码
DEEPSEEK_API_KEY=你的 DeepSeek API Key
```

如果使用 GitHub Actions 已经发布的镜像，把 `PASEO_IMAGE` 改成：

```dotenv
PASEO_IMAGE=ghcr.io/delichik/paseo-dsh:latest
```

### 2. 启动

本地从源码构建：

```bash
docker compose up -d --build
docker compose logs -f paseo
```

使用已经发布的镜像：

```bash
docker compose pull paseo
docker compose up -d --no-build paseo
```

然后打开 <http://127.0.0.1:6767>。需要密码时输入 `.env` 里的 `PASEO_PASSWORD`。在 Paseo 中新开会话，选择 **DeepSeek Harness** Provider。

启动日志成功时能看到这些阶段：

```text
[paseo-dsh] initializing empty DSH SDK directory /opt/dsh from the image seed (no download)
[dsh-update] DSH 0.3.0-rc.4 is already installed and active; skipping download
[paseo-dsh] starting Paseo daemon ...
[paseo-plugin] installing npm:paseo-dsh-direct@0.3.2
[paseo-plugin] plugin paseo-dsh-direct@0.3.2 is running; no changes needed
```

首次启动会检查 npm、安装 `paseo-dsh-direct` 插件，可能需要几十秒到几分钟。`PASEO_PASSWORD` 在 Compose 中是必填项，未设置会直接报错。

## 固定目录与持久化

| 用途 | 宿主机默认目录（相对于 `paseo/`） | 容器内固定路径 | 内容 |
| --- | --- | --- | --- |
| 代码目录 | `./workspace` | `/workspace` | Agent 工作区、你的代码；可直接编辑宿主机目录 |
| SDK 目录 | `./sdk` | `/opt/dsh` | `versions/<版本>`、`current` 符号链接、npm 缓存 |
| Paseo 状态 | `./data/paseo-home` | `/home/paseo` | `.paseo` 配置和已安装插件、`.dsh` profile / 会话 / 凭据 |

`.env` 中可分别用 `PASEO_WORKSPACE_DIR`、`DSH_SDK_HOST_DIR`、`PASEO_HOME_DIR` 改宿主机路径；容器内路径不要改，入口脚本、插件可执行路径和健康检查均依赖这些固定位置。

这三个默认使用 **bind mount**。所以：

- `docker compose restart paseo`（进程重启）
- `docker compose down && docker compose up -d`（容器删除再拉起）
- 重新 `docker compose pull` 更新镜像后再起容器

都不会删除 `/workspace`、`/opt/dsh`、`/home/paseo` 里的内容。只要 DSH 没有更新，再次启动不会重新下载 DSH 包。

不要用 `docker run --rm` 且不给 SDK 加卷的方式跑；匿名容器文件系统随容器删除一起消失。要彻底清空状态，请先停容器再手动删除上述宿主目录（会丢会话、配置和 DSH 缓存）。

Linux 上容器内 `paseo` 用户是 `1000:1000`。如果 bind mount 目录属主不是 1000，入口脚本在 root 下会对 root 属主目录执行 chown；其他 UID 的目录请先 `sudo chown -R 1000:1000 sdk workspace data`。Docker Desktop（Windows/macOS）的默认共享不用处理。

## DSH 自动下载与更新机制

### 镜像构建时：预装“种子”

Dockerfile 在构建阶段执行 `dsh-update.sh`，从 npm 装入解析到的 DSH 版本到镜像内 `/opt/paseo-dsh/seed-dsh`。工作流每次手动触发解析到的最新 DSH 就是这里实际装进镜像的版本。种子带 `versions/<版本>/.dsh-version` 和 `current -> versions/<版本>` 符号链接；随后清掉构建期 npm 缓存减小镜像。

### 容器第一次启动：复制种子，不联网下载

`entrypoint.sh` 先准备目录。如果持久 `/opt/dsh` 里还没有 `current`，就把镜像里的种子整个复制过去，这一步只在本机磁盘复制，**不访问网络下载 DSH**。所以：

- 使用新挂载的空 `./sdk` 第一次启动仍可用镜像内含的最新版 DSH；
- 网络暂时不可用时已有种子的首次启动也能继续（后续版本检查失败会保留种子）。

如果 `/opt/dsh/current` 已存在，就完全跳过种子复制，只使用持久卷里已有版本。

### 每次启动：只检查，不盲目重下

完成目录准备后，入口以 `paseo` 用户运行 `/opt/paseo-dsh/dsh-update.sh`：

1. `DSH_VERSION=latest`（默认）时执行 `npm view @deepseek-ai/dsh@latest version`，只取元数据。
2. 目标是 `0.3.` 开头（`DSH_COMPAT_PREFIX`）的版本才允许更新；可用环境变量 `DSH_VERSION` 固定或修改。
3. 若目标版本已经是 `/opt/dsh/current`，打印 `already installed and active; skipping download` 并直接启动；**不会重新下载包**。
4. 若 `/opt/dsh/versions/<目标>` 已有完整安装，只原子切换 `current` 符号链接，也不下载。
5. 只有确实出现更新的兼容版本时，才 `npm install --prefix <.staging>` 到暂存目录，校验：
   - `package.json` 的 version 等于目标版本；
   - `dsh --version` 输出包含目标版本；
   - 通过后才写入 `.dsh-version`、移动到 `versions/<版本>`，并用 `mv -Tf` 原子替换 `current`。
6. 成功后保留前一个版本用于回退，其余旧版本会被清理。新版本在本次容器启动时生效（入口在启动 Paseo 前完成更新）。
7. 下载/校验/切换失败或 npm registry 不可达时：
   - 已有可用版本：打印 WARNING，继续使用旧版本启动；
   - 首次安装且没有任何可用版本：拒绝启动 Paseo（避免启动一个没有 DSH Provider 的容器）。

因此日常“拉起容器”只会发一次 npm 元数据查询；没有更新就没有 DSH 包下载。每次有新版本发布时，下次重启容器会自动更新持久 SDK；也可以直接 `docker compose restart paseo` 立即触发检查。

**固定版本**：把 `.env` 改为 `DSH_VERSION=0.3.0-rc.4`（精确版本），启动时不再查询/更新到其他版本。要改回自动跟随，设回 `latest`。

**兼容线升级**：如果 DSH 进入 `0.4.*`，需要同时换支持 `0.4.x` 的插件并设置 `DSH_COMPAT_PREFIX=0.4.`。使用 GitHub Actions 时它会自动从最新插件版本推导兼容线并校验；本地 Compose 手动更新 `.env` 的 `PASEO_DSH_PLUGIN_VERSION` / `DSH_COMPAT_PREFIX`。

### npm 安装脚本

Node 24.22.3 自带的 npm 11.19 默认把依赖的 `install/postinstall` 生命周期脚本放入待确认状态。DSH 的依赖（`node-pty`、`koffi` 等）需要这些脚本来准备原生组件。`dsh-update.sh` 因此明确传入 `--dangerously-allow-all-scripts`，恢复旧版 npm 默认行为。只对 npm 上的 `@deepseek-ai/dsh@<校验后的版本>` 这样安装；DSH 本身和该插件都会以不受沙箱限制的代码运行，请只使用可信 npm registry/镜像源并保护构建与部署凭据。

## Paseo 插件同步

镜像环境变量 `PASEO_DSH_PLUGIN_VERSION` 来自工作流解析到的最新 `paseo-dsh-direct`（本地是 Dockerfile 默认值）。入口在 DSH 就绪后：

1. 以 `paseo` 用户调用 `paseo daemon config set pluginsEnabled true --home "$PASEO_HOME"` 打开该容器的插件加载开关（官方 Paseo 插件是受信任、无沙箱的代码）。
2. 启动官方 `paseo-docker-entrypoint`，等 `http://127.0.0.1:6767/api/health` 返回 200。
3. 运行 `sync-plugin.sh`（`paseo --host 127.0.0.1:6767`，密码由继承的 `PASEO_PASSWORD` 提供）：
   - 没安装：`paseo plugin install npm:paseo-dsh-direct@<版本> --json`
   - 已安装但版本不同：`paseo plugin update <id> --version <版本> --yes --json`
   - 被禁用：`paseo plugin enable <id> --json`
   - 状态不是 `running`：尝试 `plugin reload`，再核对状态
   - 版本、启用状态、running 状态全部一致：`no changes needed`
4. 插件安装、配置、升级结果都持久化在 `/home/paseo/.paseo`，所以下次重启不会重复安装。

插件同步失败时入口脚本不会杀掉 Paseo，而是打印 WARNING 并留下日志方便排查；这时 Paseo 可以访问，但 **DeepSeek Harness Provider 可能不可用**。

插件为社区维护，非 Paseo 官方内置组件；其包内容和版本兼容性由上游维护。确定镜像要长期运行时可以固定镜像标签（例如 `paseo-0.22.0-dsh-0.3.0-rc.4`）并自行审查插件。

## 环境变量速查

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PASEO_IMAGE` | `paseo-dsh:local` | Compose 使用的本地/发布镜像名；部署已发布镜像时改成 GHCR 标签 |
| `PASEO_BASE_IMAGE` | `ghcr.io/getpaseo/paseo:0.22.0` | 本地构建的官方 Paseo 基础镜像（`docker build --build-arg PASEO_IMAGE=...`） |
| `PASEO_VERSION` | `0.22.0` | 本地构建时用于断言 Paseo 基础镜像版本，需与基础镜像标签一致 |
| `PASEO_NODE_IMAGE` | `node:24.22.3-bookworm-slim` | 本地构建的 Node 工具链镜像；版本需满足 DSH engines |
| `PASEO_PASSWORD` | 无（Compose 必填） | Paseo daemon/Web UI 密码，也供容器内 CLI 认证 |
| `PASEO_PUBLISH_IP` | `127.0.0.1` | 宿主机绑定地址；默认只本机访问 |
| `PASEO_HOST_PORT` | `6767` | 宿主机端口 |
| `PASEO_HOSTNAMES` | 空 | 反向代理/自定义域名白名单，逗号分隔 |
| `DSH_VERSION` | `latest` | 构建时预装版本、运行时检查目标；也可写精确版本关闭自动更新 |
| `DSH_COMPAT_PREFIX` | `0.3.` | 允许自动更新的 DSH 版本前缀，需和插件兼容线一致 |
| `PASEO_DSH_PLUGIN_VERSION` | `0.3.2` | 期望的 `paseo-dsh-direct` 版本 |
| `DEEPSEEK_API_KEY` | 空 | 传给 DSH/Paseo 的模型 API Key；DSH profile 的配置也会持久在 `/home/paseo` |
| `PASEO_HOME_DIR` | `./data/paseo-home` | Paseo 状态宿主机目录 |
| `DSH_SDK_HOST_DIR` | `./sdk` | DSH SDK 宿主机目录 |
| `PASEO_WORKSPACE_DIR` | `./workspace` | 代码宿主机目录 |
| `TZ` | `Asia/Shanghai` | 时区 |

除上表外，DSH 支持的其它 provider 环境变量可以在 `docker-compose.yml` 的 `environment` 里按需追加；不要提交含密钥的 `.env`。

## 本地手动构建

```bash
docker build -t paseo-dsh:local ./paseo
```

Dockerfile 默认使用 Paseo 0.22.0、当时最新的 DSH（`DSH_VERSION=latest`）和插件 0.3.2。需要固定或指定版本时：

```bash
docker build \
  --build-arg PASEO_IMAGE=ghcr.io/getpaseo/paseo:0.22.0 \
  --build-arg PASEO_VERSION=0.22.0 \
  --build-arg DSH_VERSION=0.3.0-rc.4 \
  --build-arg DSH_COMPAT_PREFIX=0.3. \
  --build-arg PASEO_DSH_PLUGIN_VERSION=0.3.2 \
  -t paseo-dsh:local ./paseo
```

这里的 `--build-arg DSH_VERSION` 只控制构建时预装的 DSH 种子；容器启动时仍以运行时环境变量 `DSH_VERSION`（Dockerfile 默认 `latest`）决定是否自动更新。直接 `docker run` 想固定版本时再加 `-e DSH_VERSION=0.3.0-rc.4`；Compose 部署在 `.env` 设同一个变量即可同时作用于构建和运行。

要始终“打包就用当时最新版本”，请走 GitHub Actions 手动工作流；它会在构建前解析并传入精确版本。也可参考工作流中的解析步骤在本地先查版本后传参。

## 排错

**看启动到哪一步**

```bash
docker compose logs -f paseo
```

重点搜索 `[dsh-update]`、`[paseo-plugin]`、`[paseo-dsh]`。镜像启动顺序是：目录准备 → DSH 种子/更新 → Paseo daemon → 健康检查 → 插件同步。

**检查当前 DSH / 手动触发一次更新检查**

```bash
docker compose exec -u paseo paseo /opt/dsh/current/bin/dsh --version
docker compose restart paseo
docker compose logs --tail=80 paseo
```

`docker compose exec` 不会重新运行入口脚本；重启、`up -d --force-recreate` 或 pull 后再 up 才会。

**插件没装好 / Provider 不可用**

```bash
docker compose exec -u paseo paseo paseo --host 127.0.0.1:6767 plugin ls --json
docker compose exec -u paseo paseo paseo --host 127.0.0.1:6767 plugin logs paseo-dsh-direct
```

确认日志中出现插件 `status` 为 `running`。插件安装阶段 npm 不可达、版本不兼容或持久 home 目录权限有问题都会在启动日志中打印 WARNING。

**Paseo 健康检查失败**

查看 `docker compose logs paseo` 中 daemon 的错误。首次启动 `start_period` 为 180 秒；入口只等待 90 秒让 `/api/health` 就绪，超时会跳过插件同步但 Paseo 进程继续运行。稍后恢复可 `docker compose restart paseo` 重试。确认宿主机端口、`PASEO_HOSTNAMES`（反代域名）和反向代理 WebSocket 支持。

**提示 `DSH_VERSION=... is outside DSH_COMPAT_PREFIX=...`**

`.env` 固定了不兼容的精确版本，或兼容前缀写错。把二者改到同一条 `major.minor` 线，例如插件 `0.3.x` 配 `DSH_COMPAT_PREFIX=0.3.` 和 DSH `0.3.*`。

**手动工作流在 resolve 阶段失败**

先看 job 日志里的 `::error::`。通常是上游刚发了跨线 DSH、插件还没发兼容版，或官方 Paseo GHCR 标签尚未生成；等上游发布齐后重跑 workflow，不需要改 workflow 文件。若要强制固定旧组合，可在本地按上面的 `docker build --build-arg` 方案构建。

**权限错误（Permission denied）**

Linux 主机上把 bind mount 目录交给容器用户：`sudo chown -R 1000:1000 paseo/sdk paseo/workspace paseo/data`。如果已有宿主机目录属主非 root 且不可写，入口脚本不会擅自 chown 非 root 属主目录，请自行处理。

**端口/远程访问安全**

默认端口只发布到 `127.0.0.1`。这个端口可通过 Agent 执行代码，暴露到网络前必须设置强 `PASEO_PASSWORD`，优先通过反向代理提供 HTTPS，或使用官方 Paseo relay。不要把 `.env`、真实 API Key 提交进 Git。

## 上游参考

- Paseo Docker 说明：<https://github.com/getpaseo/paseo/blob/main/docs/docker.md>
- Paseo 仓库：<https://github.com/getpaseo/paseo>
- DSH npm 包：<https://www.npmjs.com/package/@deepseek-ai/dsh>
- paseo-dsh-direct：<https://www.npmjs.com/package/paseo-dsh-direct>
- DSH 项目：<https://github.com/deepseek-ai/deepseek-harness>
