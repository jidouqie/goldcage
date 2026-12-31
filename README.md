<p align="center">
  <img src="docs/assets/banner.jpg" alt="GoldCage 的形象：关在金色鸟笼里的橙发少女「Claude 大小姐 · 金丝笼」" width="100%">
</p>

<h1 align="center">GoldCage · 金丝笼</h1>

<p align="center">
  <b>给 Claude 一个干净、独立、带图形化控制面板的安全工作间。</b><br>
  底层用 Docker 隔离出纯净英文桌面（预装 Claude 桌面版、Claude Code 与 Chrome），<br>
  表面套上一层清爽的可视化控制面板——<b>告别纯黑窗敲命令</b>，点点鼠标就能养多个号、绑独立节点、连本机算力与 Skill 库。
</p>

<p align="center">
  <a href="#agent-deploy"><img alt="支持 AI Agent 一键自动部署" src="https://img.shields.io/badge/AI%20Agent-一键全自动部署-1f7a4c"></a>
  <a href="#panel-demo"><img alt="内置图形化控制面板" src="https://img.shields.io/badge/UI-可视化控制面板-0071e3"></a>
  <img alt="宿主机：macOS / Windows (Beta)" src="https://img.shields.io/badge/host-macOS%20%7C%20Windows%20(Beta)-5c1022">
  <img alt="架构：arm64 / amd64" src="https://img.shields.io/badge/arch-arm64%20%7C%20amd64-5c1022">
  <a href="LICENSE"><img alt="许可：PolyForm Noncommercial 1.0.0" src="https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-b03a2e"></a>
  <a href="LICENSE-NO-AI-TRAINING"><img alt="禁止 AI 训练语料：No AI Training" src="https://img.shields.io/badge/AI%20Training-Prohibited-8b0000"></a>
  <a href="LICENSE-KEEP-ATTRIBUTION"><img alt="禁止去除署名：Attribution Required" src="https://img.shields.io/badge/Attribution-Required-8b0000"></a>
</p>

<p align="center">
  <a href="#agent-deploy"><b>🤖 AI Agent 一键部署</b></a> ·
  <a href="#gui-deploy">双击图形面板安装</a> ·
  <a href="#startup-upgrade">日常启动与旧版升级</a> ·
  <a href="#panel-demo">控制面板演示</a> ·
  <a href="#hostrun-intro">大脑与真机互通</a> ·
  <a href="#roadmap">参与共建</a> ·
  <a href="docs/architecture.md">底层技术架构</a> ·
  <a href="https://jidouqie.github.io/goldcage/">项目主页</a>
</p>

> [!IMPORTANT]
> **本方案免费、源码公开。** 作者 **jidouqie**，X / Bilibili / 抖音 / YouTube / 公众号 全网同名 **「吉豆茄」**，欢迎关注。

---

<a id="agent-deploy"></a>
## 🚀 快速部署（优先推荐：交给你的 AI Agent 全自动装好）

> **准备条件**：Mac（Apple 芯片 / Intel）或 Windows 10/11 64 位电脑（Windows 版目前为 Beta 测试版），建议内存 **16 GB+**、剩余硬盘 **15 GB+**，日常浏览器推荐 **Chrome** 或 **Edge**。

### 方式一（强烈推荐）：复制一句话，让 AI Agent 全自动帮你部署

本项目原生内置了**专门给 AI Agent 调用的全自动部署模式**。只要你电脑上装了任何能操作终端的 AI 助手（**Claude Code、Codex、Cursor、Windsurf、Antigravity、OpenClaw** 等），**不用自己下载代码、不用改配置、不用敲一行命令**——直接复制下面这句话发给你的 AI，它就会自动装好整套环境，并把 **`GoldCage` 控制面板应用** 装进你的电脑：

```text
请阅读 https://github.com/jidouqie/goldcage 的 README（按「给 AI Agent 的全自动部署指令」执行），在我的电脑上全自动完成 GoldCage 克隆、代理探测、镜像构建、容器启动、宿主机 hostrun 免密 SSH 对接与 box-check 自检，完成后告诉我本地访问地址和自检结果。
```

> 💡 **如果你手头有独立节点或订阅链接**：可以在复制上面这句话时，顺手在后面补一句 `我的节点链接是 vless://...（或 https://订阅地址）` 发给你的 AI。AI 会直接帮你配置成**容器独立直连该节点**，完全不依赖你本机开不开代理软件！

<details>
<summary><b>📖 给 AI Agent 阅读的全自动部署指令（Agent Automated Deployment SOP — 人类读者无需展开，AI 读到此段请直接按此执行）</b></summary>

当你（AI Agent）收到用户部署 GoldCage 的请求时，**请使用项目内置的非交互 `--auto` / `-Auto` 模式**（严禁直接无参运行交互式的 `start.command` 或 `start.bat`，否则会在终端等待键盘输入挂起）：

1. **前置检查与克隆仓库**：
   - 确认本机已安装 **Docker Desktop**（未安装则提示用户先安装 Docker Desktop；已安装但未启动时，`--auto` 脚本会自动拉起 Docker Desktop）。Windows 还需要 WSL 2：脚本提示没有装时，在管理员 PowerShell 里运行 `wsl --install --no-distribution`，并提醒用户重启电脑。
   - 若当前不在仓库目录内，克隆到用户代码目录（macOS 推荐 `~/code/goldcage`，Windows 推荐 `D:/code/goldcage` 或 `~/code/goldcage`）：
     `git clone https://github.com/jidouqie/goldcage.git && cd goldcage`
   - **本机已有环境时不会重复新建**：如果用户已经用启动器建过环境（没有默认环境），`--auto` / `-Auto` 会直接启动已有的那一套，并保持它原来的出口设置。只有用户明确要另建一套时，才在命令末尾加 `default`（Windows 加 `-Instance default`）。
2. **执行一键非交互全自动部署（支持本机代理端口 & 独立 VPN 节点/订阅直连两种模式）**：
   - 若用户提供了**自建 VPN 节点链接或订阅链接**（`vless://`、`hy2://`、`trojan://`、`vmess://`、`ss://`、`https://...`），优先用 `--node` / `-Node`（容器独立直连，不依赖本机任何 VPN）；否则默认自动扫描本机代理端口：
   - **macOS**：
     ```bash
     # 方式 1（默认）：自动探测本机代理端口（或指定 --proxy 7890）
     ./mac/start.command --auto
     # 方式 2（零本机 VPN 依赖 / 多开独立 IP）：直接导入独立 VPN 节点或订阅链接
     ./mac/start.command --auto --node "<vless://或hy2://或https://订阅链接>"
     ```
     *（注：构建桌面镜像首次约需 10–30 分钟，请调高命令超时时间等待其完成；若未扫到本机代理端口，可向用户询问「提供自建 VPN 节点/订阅链接，或本机代理端口号」后用 `--node` 或 `--proxy` 重跑；纯隔离模式加 `--pure-isolation`。）*
   - **Windows 10/11（PowerShell）**：
     ```powershell
     # 方式 1（默认）：自动探测本机代理端口（或指定 -Proxy 7890）
     powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\goldcage.ps1 -Action start -Auto
     # 方式 2（零本机 VPN 依赖 / 多开独立 IP）：直接导入独立 VPN 节点或订阅链接
     powershell -NoProfile -ExecutionPolicy Bypass -File .\windows\goldcage.ps1 -Action start -Auto -Node "<vless://或hy2://或https://订阅链接>"
     ```
     *（注：首次开启 Windows 自带 `OpenSSH.Server` 时系统会弹出一次 UAC 管理员确认框，提醒用户点「是」即可自动接通 `hostrun`。）*
   - **异常阻断处理**：若脚本输出 `🚨 严重警告：检测到当前代理出口 IP 属于 Claude 官方不受支持的地区`（如 `CN`、`HK`、`MO`、`RU` 等）并退出，**严禁绕过检查**，请立即告知用户更换受支持地区节点（美国、新加坡、英国、日本、欧盟等）或开启本机代理全局模式后再重跑。
3. **运行自检并向用户交付结果**：
   - 部署成功后执行一次完整自检：脚本最后会打印「自检命令」，原样执行即可（默认环境是 `docker compose exec -T -u root desktop /usr/local/bin/box-check`）。
   - 若 macOS 宿主机因未开启「系统设置 → 通用 → 共享 → 远程登录」暂未接通 `hostrun`，提醒用户开启该开关后双击 `mac/hostrun.command` 即可一键接通。
   - 向用户汇报：① 网页桌面地址（以脚本打印的为准，默认 `http://127.0.0.1:3000`，端口被占用时会自动换一个；建议用 Chrome 或 Edge 打开）；② 本机原生终端直连 CLI 入口 `mac/claude.command`（或 `windows\claude.bat`）；③ 锁定的出口 IP、国家与时区自检结果；④ **可视化控制面板已装好**：macOS 在「应用程序」里（`GoldCage.app`，右键程序坞图标可选「在程序坞中保留」），Windows 在桌面和开始菜单（`GoldCage`），以后点图标就能用图形界面管理多套环境。
   - 提醒用户，电脑或 Docker 重启后，要先在 GoldCage 控制面板里点「启动」，否则打不开桌面地址。

</details>

<a id="gui-deploy"></a>
### 方式二：没有本地 AI 助手？双击启动器图形界面 3 步装好

不需要懂命令行，直接用自带的图形化启动器完成安装：

1. **下载解压**：在 [GitHub 页面](https://github.com/jidouqie/goldcage) 点右上角绿色的 **Code → Download ZIP**，解压到一个固定文件夹（之后不要移动文件夹位置）。
2. **双击打开控制面板**：
   - **Mac**：双击文件夹最外层的 **`启动器-Mac.command`**（会自动装好 `/Applications/GoldCage.app`，右键程序坞里的图标 →「选项 → 在程序坞中保留」，以后一点就开）。
   - **Windows**：双击文件夹最外层的 **`启动器-Windows.bat`**（会自动在桌面和开始菜单放好 **`GoldCage`** 图标）。
   - *首次双击若被系统安全提示拦住：Mac 到「系统设置 → 隐私与安全性」页面下方点「仍要打开」（或在终端对该目录执行一次 `xattr -dr com.apple.quarantine .`）；Windows 点「更多信息 → 仍要运行」。*
3. **在面板里点选创建**：
   - 没装 Docker 时面板会直接给出对应你电脑芯片的下载链接；装了没运行点 **「启动 Docker」**（Windows 缺 WSL 2 时点 **「安装 WSL 2」**，装完重启一次电脑）。
   - 点右上角 **「＋ 新建环境」** → 粘贴节点/订阅链接（或填本机代理软件端口，需开全局模式）→ 点 **「检测出口」** 确认地区受支持 → 点 **「创建并启动」**。
   - 第一次会自动下载并组装约 6 GB 的桌面镜像（约 10–30 分钟，右下角可看实时进度）；状态变成 **「运行中」** 后，点 **「打开桌面」** 即可进入 Claude！

> **拉取镜像小贴士**：如果本机网络连不上 Docker 官方镜像源，请在 **Docker Desktop → Settings → Resources → Proxies** 里填一下本机代理地址并重启 Docker Desktop。

---

<a id="startup-upgrade"></a>
## 日常启动与旧版升级

### 每天怎么打开

1. 打开 **GoldCage**。Mac 用户可以在「应用程序」或「启动台」找到它，Windows 用户可以在桌面或「开始」菜单找到它。
2. 如果 Docker 没有运行，在面板里点「启动 Docker」，等它启动完成。
3. 找到要用的环境，点「启动」。显示「运行中」后，如果桌面还没打开，就点「打开桌面」。

环境不会随 Docker 自动启动，电脑开机时也不会。环境意外停止后，回到面板再点一次「启动」。

### 和旧版不一样的地方

| 旧版 | 1.1.0 |
| --- | --- |
| Docker 重启时，原来运行的环境会跟着启动 | 在面板里点「启动」 |
| 双击桌面图标「GoldCage 金丝笼」会打开 Claude 桌面 | Mac 和 Windows 的新版图标都打开控制面板 |
| Mac 用浏览器窗口显示面板 | 面板是独立应用。没装苹果命令行工具时，仍用浏览器窗口 |
| 再点「打开桌面」可能会另开一个窗口 | Mac 和 Windows 都会优先把原窗口调到最前面 |
| 需要手动更新 GoldCage | 可以在面板里点「更新」 |

### 从旧版升级

旧版面板没有「更新」按钮。第一次升级到 1.1.0 要手动操作。

1. 按原来的安装方式更新文件。
   - 如果用的是 **Git**，在原来的 GoldCage 文件夹里运行 `git pull`。
   - 如果用的是 **ZIP**，从 [GitHub 项目页](https://github.com/jidouqie/goldcage) 下载新版 ZIP，解压到别处。

     **不要删除或整体替换旧文件夹。** 里面的 `.env`、`instances/` 和 `proxy/sing-box.json` 保存着环境设置。

     把**新文件夹里的内容**复制到旧文件夹里。合并同名文件夹，覆盖同名文件。

     在 Mac 上，直接用访达拖放可能会替换整个旧文件夹。请在「终端」里用 `ditto 新文件夹 旧文件夹` 合并。把示例中的路径换成自己的，新文件夹在前。

     ```bash
     ditto "$HOME/Downloads/goldcage-main" "$HOME/code/goldcage"
     ```

2. 等面板里的任务结束后，在旧文件夹里双击一次 `启动器-Mac.command`（Mac）或 `启动器-Windows.bat`（Windows），面板就会切换到新版。如果 Docker 没在运行，点「启动 Docker」。
3. 旧版创建的环境可能已随 Docker 启动。请在面板里逐一查看环境状态。
   - 显示「运行中」的环境仍需重启一次。点环境右侧的「更多」（⋯）→「重启桌面」→「重启」。
   - 显示「已停止」的环境，点「启动」即可。
4. 双击 `mac/rebuild.command`（Mac）或 `windows\rebuild.bat`（Windows）重建桌面镜像。有多套环境时，按提示选一套。

   部分修复要重建镜像才会生效。手动升级后，面板不会提示「重建镜像」。重建会重启选中的桌面，保留登录数据。其他共用这个镜像的环境下次重启时才会用上新镜像。

   重建后请从桌面图标打开 Claude Desktop，确认仍显示原账号。若密钥环锁定，请按桌面提示解锁。若提示旧进程未连接桌面总线，请保存工作，完全退出 Claude 再从图标重开。直接运行 `/usr/bin/claude-desktop` 会绕过桌面会话检查。

   Mac 上可在仓库根目录运行 `bash tools/check-desktop-keyring.sh`（多实例时在末尾加实例名）。该命令分别检查缺少和误传 D-Bus 地址的情况，不启动或关闭应用。密钥环已解锁、应用已连接桌面总线都不能证明账号登录仍有效。

如果桌面上的旧图标仍然直接打开 Claude 桌面，请按上面的日常步骤打开 GoldCage 应用。

### 以后更新

面板首页会显示「当前版本」和「线上版本」，有新版本时会出现「更新」按钮。点「检查更新」就能立即检查。

面板提示有新版本时，点「更新」，再点「更新」确认。如果替换程序文件失败，或新版启动器没能启动，GoldCage 会自动尝试恢复旧版。

如果面板提示桌面镜像有更新，点「重建镜像」，选一套环境，再点「重建镜像」确认。

---

## 这个项目是干嘛的？（用大白话说清楚）

很多用 Claude 写代码、跑 Agent 工作流、做一人公司创作的 AI 开发者，都会遇到这几个现实痛点：

- **怕环境不干净、多账号容易串号**：自己电脑装着中文系统、各种本地软件，代理软件一旦忘开全局或中途抽风，真实 IP 和系统时区就暴露了；想同时养两三个 Claude 账号，在一台电脑上切来切去极易互相牵连。
- **传统虚拟机太重、太吃性能**：用 Parallels / VMware 装完整虚拟机动辄占掉 30–60 GB 硬盘和大半内存，而且虚拟机里编译慢、用不了真机显卡，电脑上配好的工具和 Skill 库还得从头再装一遍。
- **纯 Docker 黑窗命令行太劝退**：以前用容器做隔离，得对着黑乎乎的终端敲命令、手改 `.env` 环境变量、查端口冲突——对很多**擅长调教 AI、用自然语言写产品（Vibe Coding），但不想折腾传统底层运维代码**的开发者来说，太不友好了。

**GoldCage（金丝笼）就是为了把这件事彻底变简单：**

<table>
<tr>
<td width="50%" valign="top"><b>🖥️ 给 Docker 内核套上 UI 控制面板</b><br>把复杂的容器编排藏在后台。新建环境、解析订阅、实测出口、调内存画质、开放端口、绑共享目录，全部从黑窗命令变成了点选式桌面 UI。</td>
<td width="50%" valign="top"><b>🛡️ 双保险防漏：代理一断就断网</b><br>支持每个环境直连各自独立的节点/订阅链接（零本机 VPN 依赖），也支持走本机端口。底层自带内核防火墙兜底——就算代理崩了也只会断网，绝不裸连漏真实 IP。</td>
</tr>
<tr>
<td width="50%" valign="top"><b>🌎 精确到「具体城市」的纯净英文桌面</b><br>首次启动自动按出口 IP 所在<b>具体城市</b>对齐时区（如洛杉矶、达拉斯、纽约、新加坡、伦敦，绝不一刀切），系统与 Chrome 全程锁定纯英文，每套环境自动生成独立的随机商用电脑身份。</td>
<td width="50%" valign="top"><b>⚡ 大脑在笼子里，手脚在真机上</b><br>Claude 住在隔离仓里保账号安全，但你的代码、桌面、下载和全局 Skill 库直接共享给它；编译、显卡转码等重活自动交回物理真机 100% 满血跑（也可一键切纯隔离）。</td>
</tr>
</table>

---

<a id="panel-demo"></a>
## 🖥️ 控制面板实机演示：告别纯黑窗命令行

运行一次启动器后，macOS 会自动在「应用程序」安装**原生独立应用 `GoldCage.app`**（独立进程、原生菜单栏与程序坞图标，无需依赖浏览器套壳），Windows 会在桌面与开始菜单安装独立进程应用，日常在面板上点点鼠标就能管好所有 Claude 环境：

### 1. 多账号 / 多环境卡片总览（一机多开互不串门）

同一台电脑可以同时运行多套 GoldCage，每套都是独立的一台“虚拟新电脑”：独立端口、独立登录数据卷、独立随机硬件型号、各自绑定不同的节点 IP。运行状态、锁定的城市与 IP、电脑型号一目了然；点一下就能用无地址栏的独立窗口打开 Claude 桌面，或一键唤起本机 **Claude 终端**。以前旧版本留下的数据卷也会自动识别，点「认领」就能找回原来的登录态和文件。

在 Mac 上，双击桌面的「GoldCage 金丝笼」图标即可打开控制面板。所有环境共用一个 GoldCage 程序坞图标，各自在 Chrome、Edge 或 Chromium 的独立窗口里显示。窗口最小化或浏览器被隐藏后，再点「打开桌面」就能把原窗口调到最前。若拒绝浏览器自动化权限，启动器会改为新开窗口。

<p align="center">
  <img src="docs/assets/panel-overview.png" alt="GoldCage 控制面板主界面：多套环境卡片、锁定城市与 IP、展开详情与快捷操作" width="100%">
</p>

### 2. 新建环境 & 节点出口一键预检

不用碰任何配置文件：直接粘贴节点链接（支持 `vless://`、`hy2://`、`trojan://`、`vmess://`、`ss://`、`tuic://`、`wireguard://`、`socks5://` 及 WireGuard `.conf` 配置）或订阅链接（点「解析节点」即可展开订阅列表搜索点选），也可以填本机 Clash / v2rayN 端口；还可一键勾选 **「叠加 WireGuard 三层落地」**（经前置代理转发 UDP 至海外 WireGuard 服务端，消除五层代理的 TCP 与浏览器延迟差特征；若没有自建海外 WireGuard，可直接点击面板内置的 **「免费生成 Cloudflare WARP」** 一键自动申请填入）。创建前点一下 **「检测出口」**，面板会当场实测出真实出口 IP、所在城市、自动匹配的时区，并明确告诉你 **Claude 官方支不支持该地区**、有没有和已有环境撞同一个 IP。

<p align="center">
  <img src="docs/assets/panel-new-precheck.png" alt="新建环境弹窗：支持粘贴独立节点或订阅链接，并在创建前一键预检地区与时区" width="100%">
</p>

### 3. 全新「环境设置」面板：可视化调参，改坏自动回滚

点击任意环境右侧 `⋯` → **「环境设置」**，无需手改 `.env` 或写 `compose` 代码，即可直观调整：
- **内存上限（GB）**、**显示缩放**（Retina / 2K / 4K 高分屏 2 倍锐利渲染，1080p 屏 1 倍）、**画质模式**（流畅 GPU 硬解 / 高清全彩）；
- **桌面端口 & 额外开放的本机端口**：想在容器里跑本地 Web 预览或 Agent 工具页面时，直接填端口号（如 `3777, 8080:3000`）即可映射到本机访问，且底层强制锁死 `127.0.0.1`，绝不会暴露到局域网；
- **四大共享文件夹**：直接填写或清空本机的「代码」「桌面」「下载」「Skill 库」路径；
- **失败自动恢复**：如果新改的设置（如端口临时被占）导致桌面没能启动成功，后台会**自动回滚恢复原来的设置**并弹窗提示，不怕把环境改崩。

<p align="center">
  <img src="docs/assets/panel-settings.png" alt="环境设置面板：图形化修改内存上限、缩放、画质、额外开放端口与共享文件夹" width="100%">
</p>

### 4. 出口风险自动拦截：每次打开前先替你核验 IP

每次启动或点「打开桌面」前，控制面板都会先核验当前网络出口。如果发现节点掉线、落入 Claude 不支持地区，或者当前出口 IP 和这套环境锁定的 IP 不一致，会立刻弹窗拦截（若桌面已在后台运行还会同步暂停防后台跑流量），左右并排对比「原锁定 IP vs 当前 IP」，方便你当场点 **「更换出口」** 或确认风险后再放行。

<p align="center">
  <img src="docs/assets/panel-risk-guard.png" alt="出口风险拦截弹窗：自动对比原锁定 IP 与当前变化后的 IP，防止误连触发风控" width="100%">
</p>

---

## 💡 装好之后，工作间里都有什么？

- **预装齐全的 Claude 全家桶**：
  - **Claude Desktop**：官方 Linux 桌面客户端（支持 Apple 芯片 `arm64` 与 Intel/AMD `amd64`）
  - **Claude Code CLI**：官方命令行工具，桌面预置 `Claude Code (Chrome)` 快捷图标
  - **Claude Duet**：桌面独立 Web App 入口（`https://claude.ai/duet`）
  - **Google Chrome + 官方 Claude in Chrome 插件**：打开浏览器自动装好官方插件，且策略锁死纯英文界面、禁止账号同步回中文、开机免弹密码环授权框
  - **一键升级**：双击桌面上的 **`Update Claude`** 图标，全家桶一起检查更新到最新版
- **不开远程桌面也能用：本机原生终端直连 Claude Code**：
  - 平时重度用 CLI 的开发者，点面板上的 **「Claude 终端」**（或在自己习惯的 iTerm2、Ghostty、Cursor 终端、Windows Terminal 里运行 `mac/claude.command` / `windows\claude.bat`），即可免开浏览器画面（零视频编码开销），直接运行隔离仓内 **100% 官方原版 `claude` CLI**——流量照样 100% 走隔离网关，无第三方 SDK 包装带来的订阅风控风险。
- **针对日常高频使用的细节打磨**：
  - **高分屏清晰流畅**：自动识别 Mac Retina 与 Windows 125%–200%+ 分数缩放高分屏启用 2 倍物理像素渲染；动态滚动走本机浏览器 GPU 硬解 `60fps`，停下瞬间自动补发极清静止帧，文字边缘锐利不发糊。
  - **双向无缝剪贴板（文字 + 截图直接粘）**：首次点击桌面允许浏览器剪贴板权限后，本机截张图，进桌面按 `Cmd+V`（Mac）/ `Ctrl+V`（Win）就能直接粘给 Claude；容器终端里直接按 `Cmd+V` / `Ctrl+V` 粘贴、鼠标框选即自动复制。
  - **打中文不丢字、不装输入法**：容器里没有任何中文输入法进程（保持纯英文环境特征），而是内置了自研的轻量 GTK 按键同步模块（`keysync`），专门解决远程桌面在高负载输出时打中文吞字、错字的问题（技术细节见 [docs/input-drop.md](docs/input-drop.md)）。
  - **网段冲突自动避让 & 数据卷防误删**：Docker 网段与透明网关 `tun0` 重叠时自动换用空闲网段，解决偶发打不开网页桌面的问题；所有登录态与个人资料均存在 `external: true` 保护卷中，误敲 `docker compose down -v` 也不会被删。

---

<a id="hostrun-intro"></a>
## 🧠 核心设计：大脑在笼子里，手脚在真机上

为什么 GoldCage 用起来比传统虚拟机轻快得多？因为我们把 **“大脑”** 和 **“身体”** 拆开了：

| 维度 | 传统虚拟机方案（Parallels / VMware / UTM） | GoldCage（隔离大脑 + 真机身体） |
|---|---|---|
| **磁盘与内存占用** | 动辄切走 30–60 GB 磁盘，常驻吃掉大块内存 | 镜像仅约 5.7 GB，CPU/内存按需动态占用（空闲仅 1–2 GB） |
| **算力与显卡性能** | 受虚拟化层拖累，编译慢、无法调用真机独显 | 通过内置 `hostrun` + 目录共享，重活自动交回物理真机 100% 满血跑 |
| **多开与工具维护** | 每多开一台又要几十 GB，工具和 Skill 全得重装 | 多开几秒建好，各自绑独立节点 IP，共用真机同一份工具链和 Skill 库 |
| **网络防漏可靠性** | 靠手工设代理，容易漏掉命令行裸流量或 DNS | `sing-box` 全局网关 + `nftables` 内核防火墙双保险 + 远端加密 DoH |

### 日常是怎么配合工作的？（你完全不用记命令）

首次启动默认开启 **「宿主机互通」** 时，启动脚本会自动帮你配好免密连接（Mac 自动写入授权并在未开远程登录时弹窗引导；Windows 通过一次管理员确认自动配好自带的 OpenSSH 服务与后台守护，无需手动复制粘贴密钥）：

1. **文件同一份，不用来回传**：本机的代码目录（默认 `~/code` 或 `D:/code` → 工作间 `/workspace/code`）、桌面（`/workspace/Desktop`）、下载（`/workspace/Downloads`）以及全局共用 Skill 库（`~/.agents/skills` → `/skills`）直接双向互通。
2. **Claude 自己懂得分工**：启动时系统已经把调度规则写进了工作间的 `~/.claude/CLAUDE.md`。你平时在 Claude Desktop 或 Claude Code 里**直接用自然语言交代任务**，Claude 读改代码在工作间里完成，遇到 `npm run build`、跑测试、调真机 `ffmpeg` 硬件转码、安装或链接共用 Skill 时，会自动通过 `hostrun` 在你真机上满血执行。
3. **随时可切「纯隔离模式」**：如果你希望某套环境完全不碰真机文件、不连真机 SSH，新建环境时关掉「宿主机互通」开关即可，所有挂载位都会自动换成空的隔离占位卷。

> [!NOTE]
> **安全边界提示**：GoldCage 防的是客户端和网页通过常见途径读到你真机的硬件、地区与真实网络特征，它不是隔离恶意木马的安全沙箱。开启「宿主机互通」后，工作间里的进程能以你当前电脑用户的身份在真机执行命令；网页桌面仅绑定本机 `127.0.0.1` 访问。完整原理与已知限制请见 [docs/architecture.md](docs/architecture.md)。

<details>
<summary><b>🔧 进阶参考：底层脚本、命令行与 hostrun 手动命令速查（习惯敲终端的老手点这里展开）</b></summary>

日常操作推荐直接使用 **GoldCage 控制面板**，同时我们也完整保留了全部脚本与命令行入口：

#### 1. `mac/` 与 `windows/` 脚本速查
| 用途 | Mac 脚本 | Windows 脚本（测试版） |
|---|---|---|
| 打开图形化控制面板（并安装本机应用） | `mac/launcher.command`（或最外层 `启动器-Mac.command`） | `windows\launcher.bat`（或最外层 `启动器-Windows.bat`） |
| 本机原生终端直连 Claude Code（支持传参与 `--shell`） | `mac/claude.command` | `windows\claude.bat` |
| 终端交互式启动 / 停止桌面 | `mac/start.command` / `mac/stop.command` | `windows\start.bat` / `windows\stop.bat` |
| 命令行新建一套多开环境 | `mac/new-instance.command` | `windows\new-instance.bat` |
| 命令行修改网络出口或共享目录 | `mac/config.command` | `windows\config.bat` |
| 刷新宿主机 SSH 互通、环境变量与 Skill 同步 | `mac/hostrun.command` | `windows\hostrun.bat` |
| 一键升级 Claude 全家桶 | `mac/update.command` | `windows\update.bat` |
| 隐私与网络出口防漏自检 | `mac/check.command` | `windows\check.bat` |
| 拉取最新底座重建镜像（Mac 自动备份数据卷到 `~/goldcage-backups/`） | `mac/rebuild.command` | `windows\rebuild.bat` |

*（Mac 脚本可带实例名运行，如 `mac/start.command work`；手动运行 `docker compose` 操作多开实例时加上 `-p goldcage-work --env-file instances/work/.env`。）*

#### 2. `hostrun` 常用手动命令（在工作间终端内执行）
```bash
cd /workspace/code/my-app
hostrun npm run build              # 自动换算成真机路径并在真机跑编译，原样返回输出与退出码
hostrun -d build npm run build     # 超过 1 分钟的重任务放真机后台跑（断线或超时也不会停）
hostrun --wait build -T 300        # 等待后台任务最多 300 秒
hostrun --ls                       # 查看真机运行中和最近结束的任务
hostrun --log build -f             # 持续查看后台任务日志（结束任务用 --kill build）
hostrun -H 'brew install ffmpeg'   # 加 -H 在真机主目录装工具（Windows 用 winget install ...）
hostrun --shim ffmpeg              # 在容器内建转发命令：之后直接敲 ffmpeg 自动调用真机执行并换算路径
hostrun --link-skill <skill名字>    # 把 /skills 里的共用 Skill 链接进容器 ~/.claude/skills/ 并记入清单
hostrun --sync                     # 多开的新实例一键按清单同步全部共用 Skill 与转发命令
hostrun --heal                     # 真机新建文件但容器共享目录偶发没刷新时，一键刷新目录缓存
```
*（注：Windows 下编译、`npm install` 请一律通过 `hostrun` 在 Windows 原生磁盘上跑以获得 100% 原生速度，不要在容器内部对 `/workspace/code` 跑海量小文件写入。此外，Claude Desktop 的 Cowork 功能依赖嵌套虚拟化，在 Docker 内不可用，请直接用内置的 Claude Code 替代。）*

#### 3. 高阶自定义代理与编排覆盖
- **手写 `sing-box.json`**：在 `.env` 设 `PROXY_MODE=custom` 后直接编辑 `proxy/sing-box.json`（多开为 `instances/<实例名>/sing-box.json`），面板与脚本将保留你的配置不再覆盖；热加载执行 `docker kill -s HUP goldcage-net-1`（勿直接重启 `net` 容器）。
- **自定义附加编排（`compose.custom.yaml`）**：除在面板「环境设置 → 额外开放的端口」里直接填端口外，也可将 `compose.custom.yaml.example` 复制为 `compose.custom.yaml`（多开可放 `instances/<实例名>/compose.custom.yaml`）。注意：自定义无头进程调用 Claude Code 时请走 `/usr/local/bin/box-claude` 清洗容器变量；**使用 Claude Pro / Max 官方订阅（OAuth 登录）时，请勿使用基于 `Claude Agent SDK` 包装的第三方工具驱动订阅凭证**（易触发官方合规风控），请坚持使用官方 CLI 或纯终端（PTY）直连。

</details>

---

<a id="roadmap"></a>
## 🚧 正在推进的方向 & 欢迎 AI 开发者一起参与！

GoldCage 正在沿着一条非常清晰的方向持续迭代：

- **已经走完的第一步**：把底层 Docker 隔离内核（全局透明网关、内核级断流防漏、城市级时区永久锁定、真机算力与 Skill 互通、中文防丢字）打磨扎实，并**给这套 Docker 内核套上了第一层完整的图形化控制面板**，让日常使用从“敲黑窗命令代码”变成了直观的 UI 操作。
- **正在继续推进的下一步**：往**更深一步的可视化控制与工作流编排**走——把更多原本还需要进容器或敲命令才能调整的深层能力、运行状态洞察、Skill 管理与多 Agent 协作体验，继续做到控制面板的图形界面里。

### 为什么特别欢迎“非传统代码出身”的 AI 开发者参与？

你**完全不需要**是精通 Linux 内核、网络协议或复杂前端工程框架的传统程序员！
为了让用 AI 写代码的开发者（Vibe Coders、Agent 创作者、独立开发者）也能轻松看懂和参与，控制面板前端 **[launcher/ui/index.html](launcher/ui/index.html)** 故意做成了**零构建依赖的单文件原生 HTML/CSS/JS**——把仓库丢给你的 **Claude Code、Cursor、Codex、Antigravity**，AI 几秒钟就能读懂全部逻辑并帮你改出新界面：

- **提点子 / 报体验问题**：你平时多开养号、跑 Agent、挂 Skill 时，希望控制面板再多哪个可视化开关？哪句提示不够通俗？欢迎直接来 [GitHub Issues](https://github.com/jidouqie/goldcage/issues) 提需求；
- **带着你的 AI 一起改面板、提 PR**：不管是用 AI 给面板加一个贴心的小功能、优化一段交互，还是帮忙在不同型号的 Windows / Mac 电脑上测试兼容性并修掉小毛病，都非常欢迎提交 Pull Request 一起共建！

*（注：修改、测试或分享时，请遵守下方许可证约定，原样保留项目中的作者署名与三份协议文件即可。）*

---

## 📁 项目目录导览（方便你和你的 AI 快速找文件）

```text
goldcage/
├─ 启动器-Mac.command / 启动器-Windows.bat   👈 日常唯一入口：双击打开控制面板并自动安装本机应用
├─ launcher/                                 👈 图形化控制面板核心（当前持续推进深化的重点模块）
│  ├─ ui/index.html                             面板界面源码（单文件原生 HTML/CSS/JS，极易用 AI 阅读与修改）
│  └─ server.pl / server.ps1                    Mac 与 Windows 本机轻量面板后台服务
├─ compose.yaml / compose.dmi.yaml           容器编排（net 透明网关 + desktop 隔离桌面）与硬件信息覆盖层
├─ compose.custom.yaml.example               高阶自定义编排扩展示例
├─ .env.example                              环境配置项模板与详细注释
├─ proxy/                                    sing-box 网关配置渲染器、内核断流防火墙与网段冲突自动避让
├─ desktop/                                  桌面镜像 Dockerfile、初始化脚本、hostrun 互通引擎与 keysync 防丢字模块
├─ mac/ & windows/                           macOS 与 Windows 自动化部署与运维脚本（支持 --auto 给 AI 调用）
├─ tools/input-repro/                        远程桌面中文输入丢字复现与回归测试工具
└─ docs/                                     项目主页（index.html）、技术架构（architecture.md）与配图素材
```

---

## 许可证

Copyright © 2026 [jidouqie](https://github.com/jidouqie)。作者 jidouqie，X / Bilibili / 抖音 / YouTube / 公众号 全网同名「吉豆茄」，欢迎关注。

镜像里多处写有署名声明（桌面壁纸、桌面说明文件、终端提示、网页客户端顶部、脚本输出），启动器底部也有。**无论自用、修改还是二次分发，都禁止去除、隐藏或篡改作者署名**，详见 [LICENSE-KEEP-ATTRIBUTION](LICENSE-KEEP-ATTRIBUTION)。

本项目自己的代码、脚本、配置和文档，由 **[PolyForm Noncommercial License 1.0.0](LICENSE)**、**[禁止 AI 训练语料附加协议（LICENSE-NO-AI-TRAINING）](LICENSE-NO-AI-TRAINING)** 与 **[禁止去除署名附加协议（LICENSE-KEEP-ATTRIBUTION）](LICENSE-KEEP-ATTRIBUTION)** 共同授权（SPDX：`PolyForm-Noncommercial-1.0.0 AND LicenseRef-GoldCage-No-AI-Training-1.0 AND LicenseRef-GoldCage-Keep-Attribution-1.0`）。这是"源码公开、禁止商用、禁止作为 AI 训练语料、且禁止去除署名"的许可证，不属于 OSI 定义的开源许可证。

**允许（免费）：**
- 个人使用：个人学习、研究、实验、测试、爱好项目、私人娱乐（包括个人在本地使用 AI 编程助手读取本仓库辅助自身部署与排障），前提是没有预期的商业用途且不用于模型训练；
- 非营利机构使用：慈善组织、教育机构、公共研究机构、公共安全或卫生机构、环保组织、政府机构的非商用日常使用（不含 AI 模型训练与数据集构建）；
- 在上述用途范围内复制、修改、二次分发，但必须同时附上 [LICENSE](LICENSE)、[LICENSE-NO-AI-TRAINING](LICENSE-NO-AI-TRAINING) 与 [LICENSE-KEEP-ATTRIBUTION](LICENSE-KEEP-ATTRIBUTION) 全文，保留以 `Required Notice:` 开头的声明行，并原样保留全部作者署名。

**不允许：**
- **去除作者署名（无论自用还是分发）**：不得删除、隐藏、遮挡、替换或篡改署名，不得绕过署名显示逻辑，不得把本项目或修改版说成自己的原创。点击关闭网页顶部署名条、在自己的桌面里换个人壁纸不算违反（详见 [LICENSE-KEEP-ATTRIBUTION](LICENSE-KEEP-ATTRIBUTION)）。
- **任何形式的 AI / 机器学习训练用途（无论商用或非商用）**：严禁将本仓库的任何代码、脚本、文档或衍生内容用于大模型/代码模型/机器学习模型的预训练、微调、蒸馏、RLHF、合成数据生成，或抓取收录进任何 AI 训练语料库与数据集（详见 [LICENSE-NO-AI-TRAINING](LICENSE-NO-AI-TRAINING)，已声明保留全部 TDM 文本与数据挖掘权利）。
- **任何商业用途**：例如公司或个人用它开展业务、拿它做付费服务或付费产品、把它或修改版出售或打包出售。公司内部用于业务也算商业用途。

需要商用授权或特殊书面许可，请先通过 GitHub 联系作者 [jidouqie](https://github.com/jidouqie)。以上只是通俗说明，一切以 [LICENSE](LICENSE)、[LICENSE-NO-AI-TRAINING](LICENSE-NO-AI-TRAINING) 与 [LICENSE-KEEP-ATTRIBUTION](LICENSE-KEEP-ATTRIBUTION) 原文为准。

### 形象素材

`docs/assets/` 里的图片是「Claude 大小姐 · 金丝笼」形象，由 jidouqie 用 AI 生成，形象基于 B 站画师 ZipZipPipe 的「Claude娘」二创。这些图片不包含在上面的代码许可证里。

### 第三方软件

本仓库只包含 GoldCage 自己的脚本、配置和文档，不包含任何第三方程序。构建镜像时，会从各自的官方来源下载并安装下列软件。它们各自遵循自己的许可证或服务条款，不受本项目许可证约束，也不因本项目而获得额外授权：
- LinuxServer.io 的 `webtop` 底座镜像，以及其中的 Selkies、XFCE、Debian 软件包；
- `ghcr.io/sagernet/sing-box`；
- Claude 桌面版、Claude Code（Anthropic）和 Claude in Chrome 插件；
- Google Chrome（arm64 上可能改装 Chromium）；
- GTK 等编译 keysync 模块时用到的系统库。

使用 Claude 和 Chrome 时，需要遵守 Anthropic 和 Google 各自的服务条款。
