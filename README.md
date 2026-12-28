# 借鉴修改
-[参考项目链接Docker ZeroTier Planet](https://github.com/xubiaolin/docker-zerotier-planet)
在此项目上进行修改完善，修复了上面项目的部分安全风险和漏洞


# 自建 ZeroTier Planet 与管理界面

本项目把 ZeroTier 根节点、Moon、Planet 文件以及 ztncui 管理界面放在一个 Docker 容器中。部署脚本默认只对外开放 ZeroTier 的 TCP/UDP 端口；管理界面和文件下载服务仅绑定宿主机 `127.0.0.1`。

编译和运行镜像均基于 Alpine 3.25，运行镜像会升级该分支的系统包。部署时应定期重建镜像，以获取安全更新。构建后可以导出镜像，用 Trivy 扫描而无需向扫描容器提供 Docker 套接字：

```bash
docker save -o /tmp/zerotier-planet.tar zerotier-planet:local
docker run --rm -v /tmp/zerotier-planet.tar:/scan/image.tar:ro aquasec/trivy:latest \
  image --input /scan/image.tar --scanners vuln --severity HIGH,CRITICAL
```

2026-12-28 的本地扫描中，Alpine 系统包为 0 项严重、0 项高危；ztncui 的旧版 JavaScript 依赖仍报告 3 项高危，分别涉及 `ip-address`、`semver` 和 `validator`。这些依赖需要结合上游 API 兼容性另行升级和测试。详细结果见 [扫描摘要](reports/trivy-2026-12-28.md)。

## 准备

- Linux 主机、Docker 和 Bash；镜像构建需要访问 ZeroTier 与 ztncui 的源码仓库。Windows Docker Desktop 可以构建镜像；在 Windows 上运行部署脚本时建议使用已接入 Docker Desktop 的 WSL2 Linux 发行版。
- 一个可从客户端访问的公网 IPv4 或 IPv6 地址，并在防火墙放行选定的 ZeroTier TCP 与 UDP 端口。若使用 NAT，还需将这两个端口转发到宿主机。
- 备份 `data/zerotier`。其中的身份文件、控制器数据及 World 签名密钥决定现有网络能否继续使用。

## 构建与首次安装

在项目目录执行：

```bash
docker build --build-arg TAG=1.14.2 -t zerotier-planet:local .
bash deploy.sh install
```

安装程序会询问三个端口、公网地址、管理用户名和密码。密码至少 10 个字符。凭据仅通过挂载的临时文件交给容器，ztncui 将密码哈希后删除临时文件；不会把明文密码放入 Docker 环境变量。首次启动时，请用 `docker logs myztplanet` 查看生成结果。

`TAG` 应选与你的客户端兼容、且包含本项目所需 `attic/world` 构建工具的 ZeroTier 版本。上例的 `1.14.2` 包含该工具；其他版本请先验证。手动构建时不要省略这个参数。

## 创建 tag 后自动发布到 Docker Hub

仓库中的 [发布工作流](.github/workflows/docker-publish.yml) 在 GitHub 收到新 tag 的 push 时运行，构建 `linux/amd64` 与 `linux/arm64` 镜像，并推送到 `<Docker Hub 用户名>/zerotier-planet:<项目 tag>`。形如 `v1.0.0` 或 `1.0.0` 的正式版本 tag 还会更新 `latest`。这里的项目 tag 是镜像版本，与构建参数 `TAG` 所指的 ZeroTier 源码版本相互独立。

首次使用前，在 Docker Hub 中创建名为 `zerotier-planet` 的仓库，并按以下步骤配置凭据：

1. 在 Docker Hub 的 **Account settings → Personal access tokens** 创建访问令牌，仓库权限选择 **Repo Read & Write**，复制生成的令牌。这里建议使用令牌代替 Docker Hub 登录密码。
2. 在 GitHub 仓库的 **Settings → Secrets and variables → Actions → Variables → New repository variable** 中添加 `DOCKERHUB_USERNAME`，值为 Docker Hub 用户名。
3. 在同一页面的 **Secrets → New repository secret** 中添加 `DOCKERHUB_TOKEN`，值为上一步生成的 Docker Hub 访问令牌。不要把令牌或账户密码写进工作流文件、README 或 Git 历史。
4. 可选：在 **Variables** 中添加 `ZEROTIER_VERSION`，指定要编译的 ZeroTier 源码版本；未设置时使用已验证的 `1.14.2`。更换版本前先确认该源码仍包含 `attic/world` 构建工具。

把工作流提交并推送到 GitHub 后，在包含该工作流的提交上创建并推送项目 tag：

```bash
git tag v1.0.0
git push origin v1.0.0
```

在 GitHub 仓库的 **Actions** 页面查看构建结果。成功后可以运行 `docker pull <Docker Hub 用户名>/zerotier-planet:v1.0.0`。建议只允许可信维护者创建或推送发布 tag，因为该工作流会在 tag 对应的代码上运行并使用 Docker Hub 发布令牌。若要在服务器上使用发布镜像，可设置 `DOCKER_IMAGE=<Docker Hub 用户名>/zerotier-planet:v1.0.0` 后执行部署脚本。

## 访问管理界面

在服务器本机打开 `http://127.0.0.1:3443/login`。从其他电脑访问时，先建立 SSH 隧道：

```bash
ssh -L 3443:127.0.0.1:3443 用户@服务器地址
```

随后在本机浏览器访问 `http://127.0.0.1:3443/login`。这里的 `3443` **仍是 HTTP**，端口号本身不表示已启用 TLS。需要公网网页访问时，请在同一宿主机配置 HTTPS 反向代理和访问控制，并让代理连接本机管理端口。

修改管理用户名与密码：

```bash
bash deploy.sh reset-password
```

这会先备份数据，再把账号文件替换为新账号。已有其他管理用户会被移除。日常增加用户或修改密码也可在 ztncui 的 Users 页面完成。

## 获取 Planet 和 Moon

生成的文件位于 `data/zerotier/dist/`，可直接通过 SSH/SCP 复制。文件服务使用独立的限时下载令牌，每个设备可签发一个；令牌只在创建或轮换时显示一次，服务端仅保存哈希。创建一个有效期为 24 小时的令牌：

```bash
bash deploy.sh token create laptop 24
```

命令会显示令牌 ID、到期时间和令牌。把显示的令牌设置为 `TOKEN` 后，可在服务器本机下载：

```bash
TOKEN='创建命令显示的令牌'
curl -H "Authorization: Bearer $TOKEN" -o planet http://127.0.0.1:3000/planet
MOON=$(basename "$(find data/zerotier/dist -maxdepth 1 -name '*.moon' -print -quit)")
curl -H "Authorization: Bearer $TOKEN" -o "$MOON" "http://127.0.0.1:3000/$MOON"
```

查看、撤销或轮换某个设备的令牌：

```bash
bash deploy.sh token list
bash deploy.sh token revoke 令牌ID
bash deploy.sh token rotate 令牌ID 24
```

轮换会立即撤销旧令牌并打印新令牌。有效期为 1–720 小时，到期后自动失效。旧版的 `file_server.key` 不再提供下载权限。用 `ls data/zerotier/dist/*.moon` 查看实际 Moon 文件名。下载服务只允许 `planet` 和十六进制文件名的 `.moon` 文件；不接受 URL 中的令牌，也不提供其他目录的文件。文件服务默认只在宿主机本地可访问。若通过 SSH 隧道下载，可增加 `-L 3000:127.0.0.1:3000`。下载令牌只允许获取 Planet/Moon 文件，不授予网络接入权限。

## 维护与恢复

```bash
bash deploy.sh info             # 查看端口及文件位置，不显示密钥
bash deploy.sh backup           # 备份 data/zerotier 到 backups/
bash deploy.sh upgrade          # 升级到 DOCKER_IMAGE 指定的镜像
bash deploy.sh uninstall        # 只删除容器，保留数据
bash tests/test_rollback.sh     # 在隔离目录验证快照恢复逻辑
```

升级前先构建新镜像。升级流程会停止旧容器、生成并校验数据快照、启动新容器并等待服务就绪。若升级失败，脚本会从快照恢复整个数据目录，再启动旧镜像并确认服务就绪；失败版本的数据会保存在 `data/.failed-upgrade.*` 供检查。若快照恢复或旧服务启动失败，脚本会明确报错并给出备份路径。`uninstall` 不删除 `data/zerotier`。容器不在但数据仍在时，可运行 `bash deploy.sh install` 复用原数据。

恢复备份前先停止并删除容器，再将备份解压到 `data/zerotier/`，保留原有目录结构和权限，最后运行 `bash deploy.sh install`。不要随意删除或重新生成 `identity.secret`、`previous.c25519`、`current.c25519` 和控制器数据。

可通过环境变量覆盖本地镜像与容器名称，例如：

```bash
DOCKER_IMAGE=zerotier-planet:test CONTAINER_NAME=myztplanet bash deploy.sh upgrade
```

如果自定义管理或文件服务的宿主机绑定地址，可设置 `ADMIN_BIND` 或 `FILE_BIND`。默认均为 `127.0.0.1`。
