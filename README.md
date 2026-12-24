# GoldCage

在 Docker 中运行的隔离 Linux 桌面，预装 Claude Desktop、Claude Code 和 Chrome，通过浏览器访问。网络流量经 sing-box 转发至宿主机代理，登录状态保存在独立数据卷中。

## 环境要求

- macOS 或 Windows 10/11（WSL 2），安装 Docker Desktop。
- 支持 SOCKS5 和 HTTP 的代理，推荐使用混合端口。
- Chrome 或 Edge 浏览器；建议宿主机内存 16 GB 以上、可用磁盘 15 GB 以上。

## 快速开始

- Windows：双击 `windows/start.bat`。
- macOS：双击 `mac/start.command`。

首次运行会生成配置，并询问代理端口和共享目录。启动后访问 <http://127.0.0.1:3000>。

手动启动：

```bash
cp .env.example .env
cp proxy/sing-box.json.example proxy/sing-box.json
```

编辑以下配置：

- `proxy/sing-box.json`：将 `outbounds[0].server_port` 设为宿主机 SOCKS5 代理端口。
- `.env`：将 `PROXY_URL` 设为 HTTP 代理地址，例如 `http://host.docker.internal:7890`；为 `BOX_HOSTNAME` 设置独立主机名。
- 按需调整 `SKILLS_DIR`、`DESKTOP_DIR`、`DOWNLOADS_DIR`、`CODE_DIR` 等共享目录。

```bash
docker volume create desktop_config  # 与 .env 中 DATA_VOLUME 一致
docker compose build
docker compose up -d
```

手动部署时，如 Docker 虚拟机提供 DMI 信息，需按 [技术架构](docs/architecture.md) 启用 `compose.dmi.yaml` 覆盖层。

## 常用操作

| 操作 | Windows | macOS |
| --- | --- | --- |
| 启动 | `windows/start.bat` | `mac/start.command` |
| 停止 | `windows/stop.bat` | `mac/stop.command` |
| 更新应用 | `windows/update.bat` | `mac/update.command` |
| 网络与环境自检 | `windows/check.bat` | `mac/check.command` |
| 修改目录 | `windows/config.bat` | `mac/config.command` |
| 重建镜像 | `windows/rebuild.bat` | `mac/rebuild.command` |
| 新建独立实例 | — | `mac/new-instance.command` |

修改 `desktop/` 后需要重建镜像。只重启容器不会应用镜像内的修改。

## 使用限制

- 默认仅监听本机 `127.0.0.1:3000`，网页桌面默认无登录密码；远程访问需自行配置 HTTPS 和访问控制。
- 容器不是恶意代码沙箱。启用 `hostrun` 后，容器可以用你的身份在宿主机执行命令。
- Claude Desktop 的 Cowork 依赖 KVM，在此容器中不可用。
- 中文输入仍可能偶发丢字；可先重启 Claude Desktop。
- 多套实例应使用独立项目名、端口和数据卷，避免覆盖已有实例。

详细说明：[技术架构](docs/architecture.md) · [中文输入排查](docs/input-drop.md)。
