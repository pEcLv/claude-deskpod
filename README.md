# DeskPod

[English](README_EN.md) | 简体中文

**DeskPod** 是一个纯净、MIT 协议开源的 **Docker 隔离 Linux 浏览器桌面环境**，基于 `LinuxServer Webtop (Ubuntu XFCE + Selkies)` 与 `sing-box TUN` 双容器架构从零独立构建。

默认开箱集成 **Google Chrome（ARM64 自动适配 Chromium）+ Claude 官方插件 + Claude Desktop + Claude Code CLI**，同时也支持一键关闭这些可选项以构建最精简的通用隔离桌面。

---

## 核心特性

- **全流量强制代理 + 断网保护（Kill-Switch）**：`desktop` 容器共享 `net` 容器的网络命名空间，没有独立网卡，也没有 `NET_ADMIN`/`SYS_ADMIN` 权限。全部 TCP/UDP/DNS 流量由 `sing-box` 的 `tun0` 接管并经由上游代理出站（DNS 通过远端 DoH 走代理）；无公网直连出口，宿主机代理一断，容器立即断网，绝不回退泄漏真实 IP。
- **零 LAN / WebRTC / DNS 泄漏**：`sing-box` 路由默认拒绝私网地址访问，Chrome/Chromium 通过系统级企业托管策略强制禁用非代理 WebRTC UDP、禁用自带 DoH 绕过、关闭遥测统计与硬件加速异常。
- **每台实例持久化随机硬件身份**：首次启动自动生成并持久化独立的随机主机名、`/etc/machine-id` 以及覆盖在只读 `tmpfs` 上的常见品牌 DMI 硬件信息（`sys_vendor`、`product_name`、`product_uuid`、`serial` 等）；重启容器保持同一指纹，新建实例则完全不同。
- **干净的英文环境 + 本机输入法直接打字**：容器固定 `en_US.UTF-8` 英文环境与独立时区（默认 `America/Los_Angeles`），不运行任何容器内输入法进程，但预装中文字体正常渲染中文页面；你在宿主机浏览器里直接用本机输入法打字，并通过 `Selkies` 实现 60FPS 高清低延迟串流。
- **一机多开**：同一台电脑可同时运行多个完全隔离的桌面实例，每个实例拥有独立本地端口、独立随机硬件身份、独立外部数据卷（不会被 `docker compose down -v` 误删）和独立的 `sing-box` 代理出口。
- **可选宿主机性能桥接（`hostrun`）**：默认完全关闭；开启后仅在 `sing-box` 中放行一条到 `host.docker.internal:<ssh_port>` 的精确 TCP 规则，通过 Ed25519 密钥把编译、视频转码等重活交回真机执行，并自动转换共享目录路径。
- **跨平台零外部依赖管理**：Windows 提供直接可双击的 `.bat` 图形向导（基于系统内置 PowerShell），macOS / Linux 提供纯 Bash 命令行 `bin/deskpod`，宿主机只需要 Docker。

---

## 系统架构

```mermaid
flowchart LR
    subgraph Host["你的电脑（宿主机：Windows / macOS / Linux）"]
        Browser["本机浏览器<br/>http://127.0.0.1:3000<br/>看桌面 · 本机输入法打字"]
        HostRun["真机性能（可选）<br/>编译 · 剪视频 · 重型工具<br/>共享目录双向可见"]
        HostProxy["代理软件 / 上游节点<br/>Clash / Mihomo / sing-box / v2ray<br/>SOCKS5 或 HTTP 端口"]
    end

    subgraph Docker["Docker 隔离层"]
        subgraph Desktop["desktop 容器（XFCE + Selkies）"]
            Apps["Chrome + 官方扩展<br/>Claude Desktop · Claude Code"]
            Iso["无独立网卡 · 无 SYS_ADMIN/NET_ADMIN<br/>en_US.UTF-8 · 独立时区 · 无输入法进程<br/>随机主机名 · 持久化伪造 DMI & machine-id"]
        end

        subgraph Net["net 容器（sing-box TUN 网关）"]
            Tun["tun0 接管全部流量与 DNS（远端 DoH）<br/>拒绝私网访问 · 无公网直连出口（Kill-Switch）"]
        end
    end

    Internet(("互联网<br/>仅可见代理出口 IP<br/>与容器内环境"))

    Browser <-->|"127.0.0.1 画面串流"| Desktop
    Desktop -.->|"hostrun SSH（默认关闭，可选）"| HostRun
    Desktop -->|"共享网络命名空间：全部流量 + DNS"| Net
    Net -->|"唯一出站"| HostProxy
    HostProxy -->|"经代理节点出站"| Internet
```

---

## 环境准备

1. 安装并启动 **Docker Desktop**（Windows / macOS）或 **Docker Engine + Compose v2**（Linux）。
   - 建议给 Docker 分配至少 **8 GB 内存**（容器默认限制 `6g`，为 Docker VM 预留 `2g` 缓冲）。
2. 准备一个可用的上游代理：
   - **本机代理客户端**（Clash Verge / Mihomo / sing-box / v2rayN 等）：务必在软件设置中开启 **「允许局域网连接 / Allow LAN」**，否则 Docker 容器无法通过 `host.docker.internal` 连到你的本地端口。
   - **远程代理服务器**：支持直接填写远程 SOCKS5 / HTTP 代理 IP、端口及账号密码，也可自行编辑 `proxy/sing-box.json` 使用 VLESS / Shadowsocks / Trojan 等任意 `sing-box` 支持的协议。

---

## 快速开始

### 方式一：AI 一句话部署（最省心，推荐）

直接复制下面任意一句话，发给你的 AI 编程助手（Claude Code / Antigravity / Cursor / Codex 等）即可全自动完成部署与自检：

**① 标准部署（本机代理软件，无需 VPS，默认推荐）：**

```text
帮我克隆并部署 https://github.com/pEcLv/claude-deskpod ：先检查 Docker 与我本机代理软件端口（并确认已开启 Allow LAN），使用无人值守模式完成初始化、构建镜像并启动，最后运行 doctor 自检把访问地址和出口 IP 发给我，全程不要改动我电脑原有的网络或系统代理设置。
```

**② VPS + 链式落地 IP 部署（中转 VPS / 本机 Clash → 落地静态或住宅 IP）：**

```text
帮我克隆并部署 https://github.com/pEcLv/claude-deskpod ：我要使用链式代理（第一跳中转：<填你的中转VPS或本机代理端口>，第二跳落地IP：<填你的落地SOCKS5 IP:端口:账号:密码>），请参考仓库里的 proxy/sing-box.chain.example.json 生成两跳链式 sing-box.json（保留 Kill-Switch 和远端 DoH，不要公网直连出口），完成初始化、构建并启动后运行 doctor 核对最终出口 IP 是否为我的落地 IP。
```

> 无人值守安装命令（供 AI 或脚本直接调用，无需交互输入）：
> - **Windows**：`powershell -NoProfile -ExecutionPolicy Bypass -File windows\deskpod.ps1 setup -Auto`
> - **macOS / Linux**：`./bin/deskpod setup --yes`
> - 也可附加 `--minimal` / `-Minimal` 构建不含 Claude 的极简通用隔离桌面，或通过 `--proxy-host` / `--proxy-port` 指定自定义代理或 VPS IP。

### 方式二：手动一键启动

#### Windows（双击即可）

1. 下载或克隆本仓库：
   ```powershell
   git clone https://github.com/pEcLv/claude-deskpod.git
   cd claude-deskpod
   ```
2. 双击运行 [`windows\setup.bat`](windows/setup.bat)：
   - 向导提供清晰二选一：**`[1]` 本机代理软件（Clash Verge / Mihomo / v2rayN，推荐，无需 VPS，自动识别端口）** 或 **`[2]` 自定义代理 / 独享 VPS IP**
   - 自动生成随机主机名、`.env`、`proxy/sing-box.json` 与独立外部数据卷
   - 自动构建桌面镜像并启动容器
3. 浏览器打开 `http://127.0.0.1:3000` 即可使用。

日常管理全部可直接双击 [`windows/`](windows) 下的批处理文件：

| 脚本 | 说明 |
| --- | --- |
| `windows\setup.bat` | 首次初始化配置与构建镜像 |
| `windows\start.bat` | 启动桌面并自动打开浏览器 |
| `windows\stop.bat` | 停止容器（保留所有登录与数据卷） |
| `windows\status.bat` | 查看所有实例状态、端口与代理 |
| `windows\doctor.bat` | 自检出口 IP、DNS、LAN 隔离与伪造身份 |
| `windows\new-instance.bat` | 创建新的多开实例 |
| `windows\update.bat` | 一键更新容器内 Claude 工具或重建镜像 |
| `windows\hostrun-setup.bat` | 开启 / 关闭可选的宿主机 SSH 桥接 |

#### macOS / Linux

```bash
git clone https://github.com/pEcLv/claude-deskpod.git
cd claude-deskpod
chmod +x bin/deskpod

# 1. 运行交互式初始化向导（支持直连本机代理软件，无需 VPS，也支持填自定义 VPS IP）
./bin/deskpod setup

# 2. 启动并在浏览器打开
./bin/deskpod up
./bin/deskpod open

# 3. 验证隔离状态、出口 IP 与随机身份
./bin/deskpod doctor
```

---

## 一机多开

每个实例完全隔离，拥有独立的端口、随机主机名、随机硬件身份、独立数据卷以及可独立指定的代理出口（方便不同实例走不同地区节点）：

```bash
# macOS / Linux
./bin/deskpod new work       # 自动分配 3001 端口与独立数据卷 deskpod_work_config
./bin/deskpod up work
./bin/deskpod open work
./bin/deskpod status         # 查看 default、work 等全部实例
./bin/deskpod stop --all     # 一键停止全部实例（保留数据）
./bin/deskpod rm work        # 删除实例配置（默认保留数据卷，加 --purge-data 才删除数据）
```

Windows 下双击 `windows\new-instance.bat`，或用 PowerShell：

```powershell
powershell -ExecutionPolicy Bypass -File windows\deskpod.ps1 new work
powershell -ExecutionPolicy Bypass -File windows\deskpod.ps1 start work
powershell -ExecutionPolicy Bypass -File windows\deskpod.ps1 status
```

---

## 模块化裁剪（打造更精简的通用桌面）

如果你想构建一个**不预装 Claude** 的极简通用隔离桌面，只需在向导中选 `n`，或在 `.env` 中设置后重新执行 `build`：

```dotenv
DP_INSTALL_CLAUDE_CODE=false
DP_INSTALL_CLAUDE_DESKTOP=false
DP_INSTALL_CHROME_EXT=false
```

---

## 代理配置与自定义协议

默认向导生成的 `proxy/sing-box.json` 使用 **sing-box 1.12 / 1.13+ 现代配置语法**（无弃用字段）：

- 全部 DNS 通过 `hijack-dns` 劫持后走 `https://1.1.1.1/dns-query`（经 `proxy` 出站），不经过本地 ISP DNS。
- `tun0` 使用 `198.18.0.1/30` 与 IPv6 ULA 网段，避免与 Docker 默认 `172.16.0.0/12` 网桥冲突。
- 路由规则默认丢弃 QUIC（防 UDP 代理不支持导致卡顿）并拒绝所有私网地址访问。

如果你想直接填写机场落地节点（如 VLESS / Shadowsocks / Trojan / WireGuard）或配置 **VPS + 链式落地 IP（中转 → 独享静态/住宅 IP）**：

- **单跳自定义协议**：参考 [`proxy/sing-box.example.json`](proxy/sing-box.example.json) 替换 `outbounds` 中 `"tag": "proxy"` 的配置；
- **两跳链式代理（VPS 中转 / 本机 Clash → 落地住宅 IP）**：直接参考 [`proxy/sing-box.chain.example.json`](proxy/sing-box.chain.example.json)，在落地出口 `proxy` 上设置 `"detour": "transit"` 指向第一跳中转节点（`transit` 可以是 VLESS/SS/Trojan/SOCKS5 中转 VPS，也可以填 `host.docker.internal:7897` 用本机 Clash 作为第一跳）。全部流量与 DoH DNS 均会经两跳从落地 IP 出站，任一跳中断都会触发 Kill-Switch 直接断网。
- 如果你已经在 Clash Verge / Mihomo 里配好了 `dialer-proxy` 链式代理，则 DeskPod 保持默认配置直连本机端口即可，无需修改 `sing-box.json`。

随时重新配置代理可运行：

```bash
./bin/deskpod proxy [实例名]
# 或 Windows:
powershell -ExecutionPolicy Bypass -File windows\deskpod.ps1 proxy
```

---

## 可选功能：`hostrun`（宿主机 SSH 桥接）

默认情况下容器与宿主机网络完全隔离，无法连接宿主机任何端口。如果你希望容器内的 Claude Code 能把编译、Docker 构建、音视频转码等重任务交回真机执行，可以按需开启 `hostrun`：

1. 在 `.env` 中配置共享目录（例如 `DP_CODE_DIR` 与 `DP_HOST_CODE_DIR`）。
2. 开启宿主机端 OpenSSH 服务：
   - **macOS**：系统设置 → 通用 → 共享 → 开启「远程登录（Remote Login）」。
   - **Windows**：以管理员身份运行 PowerShell：
     ```powershell
     Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
     Start-Service sshd
     Set-Service -Name sshd -StartupType Automatic
     ```
   - **Linux**：安装并启动 `openssh-server`。
3. 运行配置工具：
   - Windows：双击 `windows\hostrun-setup.bat`
   - macOS / Linux：`./bin/deskpod hostrun-enable`
4. 在容器终端内测试与使用：
   ```bash
   hostrun --test
   cd /workspace/code/my-project
   hostrun cargo build --release    # 自动映射到宿主机对应目录并执行
   ```
5. 随时可关闭并恢复零直连状态：
   ```bash
   ./bin/deskpod hostrun-disable
   ```

> **Windows 管理员账户注意**：如果你的 Windows 账户属于 `Administrators` 组，Windows OpenSSH 会读取 `C:\ProgramData\ssh\administrators_authorized_keys` 而不是 `%USERPROFILE%\.ssh\authorized_keys`，且该文件 ACL 仅允许 `SYSTEM` 与 `Administrators` 访问。

---

## 目录结构

```text
deskpod/
├── compose.yaml                          # 双容器核心编排（net + desktop）
├── .env.example                          # 环境变量模板
├── LICENSE                               # MIT 开源协议
├── bin/
│   └── deskpod                           # macOS / Linux 统一 CLI
├── windows/
│   ├── deskpod.ps1                       # Windows PowerShell 核心管理脚本
│   └── *.bat                             # 一键双击入口（setup/start/stop/doctor 等）
├── proxy/
│   ├── resolv.conf                       # 固定容器 DNS 配置（由 tun0 劫持转 DoH）
│   ├── sing-box.example.json             # 纯隔离 sing-box 1.12+ 配置参考
│   ├── sing-box.chain.example.json       # 两跳链式代理（中转 + 落地 IP）参考配置
│   └── sing-box.hostrun.example.json     # 开启 hostrun 时的参考配置
└── desktop/
    ├── Dockerfile                        # 多阶段构建（amd64 Chrome / arm64 Chromium）
    ├── keyfix/                           # 轻量 X11/XTest 卡键重置辅助工具（C 源码）
    └── root/
        ├── custom-cont-init.d/
        │   ├── 20-identity               # 持久化随机 machine-id 与 DMI 硬件身份
        │   └── 30-desktop-setup          # 桌面快捷方式、书签与环境变量安全传递
        ├── defaults/startwm.sh           # 清洗 DP_* 变量、初始化美式键位并启动 XFCE
        ├── etc/opt/chrome/policies/      # Google Chrome 隐私与插件托管策略
        ├── etc/chromium/policies/        # ARM64 Chromium 隐私与插件托管策略
        ├── opt/hostrun/                  # 可选 SSH 宿主机桥接脚本
        └── usr/local/bin/                # deskpod-browser / netcheck / update-claude 等
```

---

## 安全边界说明

请准确理解 DeskPod 的设计边界：

- **它擅长什么**：网络强制透明代理与断网保护、防 DNS/WebRTC/LAN 泄漏、多账号/多工作区环境隔离、独立持久化硬件特征、阻止桌面会话读取宿主机非挂载目录与 `DP_*` 编排变量。
- **它不是什么**：Docker 容器与宿主机共享 Linux 内核（或 Docker Desktop VM 内核），它不是面向恶意病毒样本或内核零日提权对抗的硬件级沙箱虚拟机；同时若你主动开启 `hostrun` 或挂载敏感宿主机目录，容器将按你的授权访问相应宿主机资源。
- **端口暴露**：桌面串流端口仅绑定 `127.0.0.1`，不会暴露给局域网其他设备。

---

## 常见问题

**1. 容器启动后连不上网，或电脑重启后突然没网（尤其是使用 Clash Verge）？**
- **无需开 Clash Verge 的 TUN 模式**：DeskPod 自身内部已经运行了 `sing-box` TUN，宿主机上只需保持 Clash Verge 运行并开启 **Allow LAN（允许局域网连接）**，关闭宿主机 TUN 反而最稳定，不会与 WSL2/Docker 产生路由冲突。
- **开机启动顺序竞争**：电脑重启后 Docker 容器有时比 Clash Verge 更早启动，执行一次 `windows\stop.bat` + `windows\start.bat`（或 `./bin/deskpod restart`）即可恢复。
- **Windows 防火墙**：如果 WSL2 虚拟网卡被识别为公用网络并拦截入站代理端口，可在管理员 PowerShell 放行 `vEthernet (WSL*)` 入站，并运行 `./bin/deskpod logs default net` 排查日志。

**2. 4K / Retina 高分屏显示太小或模糊？**
- 在 `.env` 中将 `DP_SCALE=1` 改为 `DP_SCALE=2`，然后重新启动容器即可。

**3. 切换宿主机浏览器标签页后偶尔出现 Ctrl/Shift 卡键？**
- 双击桌面上的 **Reset Stuck Keys** 图标，或在容器终端运行 `deskpod-keyfix --reset`。

**4. 如何备份或迁移某个实例的登录态与数据？**
- 所有用户数据（Chrome 配置、Claude 登录态、硬件身份、SSH 密钥）均保存在独立的外部 Docker 数据卷中（默认 `deskpod_config`），执行 `docker compose down -v` 也不会删除它。
- 你也可以在 `.env` 中设置 `DP_DATA_DIR=/path/to/host/folder` 将数据直接映射到宿主机文件夹。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源，可自由自用、修改、分发与二次开发。
