# DeskPod

English | [简体中文](README.md)

**DeskPod** is a clean-room, MIT-licensed **isolated Linux desktop environment in Docker** built on `LinuxServer Webtop (Ubuntu XFCE + Selkies)` and a transparent `sing-box` TUN egress gateway.

Every packet (TCP, UDP, and DNS) from the desktop container is forced through the `net` sidecar via TUN with **no direct internet fallback (Kill-Switch)**. Each instance runs with its own persistent randomized hardware identity (`hostname`, `/etc/machine-id`, and `tmpfs`-masked DMI fields) and can be run side-by-side in multiple isolated instances on a single machine.

---

## Architecture

![DeskPod Architecture](docs/architecture_en.png)

---

## Features

- **Mandatory Transparent Proxy + Kill-Switch**: `desktop` shares `net`'s network namespace (`network_mode: "service:net"`), has no network interface of its own, and has no `NET_ADMIN` or `SYS_ADMIN` capabilities. All DNS queries are hijacked by `tun0` and sent via DoH (`1.1.1.1`) through your upstream proxy. If the upstream proxy drops, the desktop loses network instead of leaking your real IP.
- **No WebRTC / DNS / LAN Leaks**: Managed Chrome/Chromium policies disable non-proxied WebRTC UDP, disable browser-level DoH bypasses, and turn off telemetry. `sing-box` rejects private LAN ranges by default.
- **Persistent Randomized Identity per Instance**: On first start, `20-identity` generates and persists a unique `/etc/machine-id` and realistic OEM DMI metadata mounted on a read-only `tmpfs` at `/sys/devices/virtual/dmi/id`. Reboots keep the same identity; new instances get a fresh one.
- **Clean US Locale + Native Host IME**: Runs `en_US.UTF-8` with configurable timezone (default `America/Los_Angeles`), no in-container IME daemons, full CJK display fonts, and 60 FPS browser streaming via Selkies so you type directly with your host OS input method.
- **Preinstalled & Modular AI Workspace**: Includes Google Chrome (`amd64`) / non-snap Chromium (`arm64`), official **Claude in Chrome** extension, **Claude Desktop** (official Anthropic Linux APT repo with community fallback), and **Claude Code CLI**—all toggleable via build args (`DP_INSTALL_*`) if you want a minimal generic desktop.
- **Multi-Instance Ready**: Run several independent desktops on one host, each with its own port, external data volume (safe from `docker compose down -v`), hardware identity, and upstream proxy.
- **Optional `hostrun` SSH Bridge**: Off by default. When enabled, adds a single surgical TCP rule to `host.docker.internal:<ssh_port>` so you can delegate heavy builds or media jobs to your host machine with automatic path translation.

---

## Quick Start

### Option 1: One-Sentence AI Deployment (Recommended)

Copy and paste either single-sentence prompt into your AI coding assistant (Claude Code, Antigravity, Cursor, Codex, etc.):

**Standard (Local Proxy App — No VPS Required):**

```text
Clone and set up https://github.com/pEcLv/claude-deskpod: check Docker and my local proxy port (with Allow LAN enabled), run unattended setup (windows/deskpod.ps1 setup -Auto on Windows or ./bin/deskpod setup --yes on macOS/Linux), build and start the container, then run doctor and report the local URL and exit IP without modifying my host system network settings.
```

**Chained Proxy (Transit VPS / Local Proxy -> Landing Static or Residential IP):**

```text
Clone and set up https://github.com/pEcLv/claude-deskpod using a chained proxy based on proxy/sing-box.chain.example.json: route landing outbound 'proxy' (<landing SOCKS5 host:port:user:pass>) via 'detour' through first-hop 'transit' (<transit VPS or host.docker.internal:7897>), keep Kill-Switch and remote DoH intact with no direct internet outbound, build and start the container, then run doctor to verify the final exit IP matches my landing IP.
```

### Option 2: Manual Setup

#### Prerequisites

- Docker Desktop (Windows / macOS) or Docker Engine + Compose v2 (Linux), ideally with >= 8 GB RAM allocated.
- An upstream SOCKS5 or HTTP proxy: **no VPS required** — use your local Clash Verge / Mihomo / sing-box / v2rayN (with **Allow LAN** enabled), or enter a custom remote VPS/proxy IP in the wizard.

#### Windows

Double-click [`windows\setup.bat`](windows/setup.bat) (or [`windows\chain-setup.bat`](windows/chain-setup.bat) for a local masked GUI supporting VLESS/Trojan/SS/SOCKS5 chained proxies), then run [`windows\create-shortcut.bat`](windows/create-shortcut.bat) for a one-click Desktop app shortcut (or use `windows\start.bat`, `windows\stop.bat`, `windows\doctor.bat`, and `windows\new-instance.bat`).

#### macOS / Linux

```bash
git clone https://github.com/pEcLv/claude-deskpod.git
cd claude-deskpod
chmod +x bin/deskpod
./bin/deskpod setup       # or: ./bin/deskpod setup --yes
./bin/deskpod up
./bin/deskpod open
./bin/deskpod doctor
```

Open `http://127.0.0.1:3000` in your browser (bound strictly to loopback `127.0.0.1`).

---

## Multi-Instance Management

```bash
./bin/deskpod new work       # creates instances/work/ with next free port & dedicated volume
./bin/deskpod up work
./bin/deskpod open work
./bin/deskpod status
./bin/deskpod stop --all
./bin/deskpod rm work        # preserves data volume unless --purge-data is passed
```

---

## Optional `hostrun` Bridge

Disabled by default. To offload heavy compilation or CLI tasks back to the host over SSH:

```bash
# macOS / Linux
./bin/deskpod hostrun-enable

# Inside the DeskPod container
hostrun --test
cd /workspace/code/my-app
hostrun cargo build --release

# Disable anytime to restore zero direct egress
./bin/deskpod hostrun-disable
```

On Windows, run `windows\hostrun-setup.bat` and ensure Windows OpenSSH Server (`sshd`) is running.

---

## Security Scope

DeskPod is designed for **network/proxy leak prevention, clean browser/desktop isolation, and multi-instance separation**. Because Docker containers share the host (or VM) kernel, it is not intended as a hardened malware detonation sandbox.

---

## License

Released under the [MIT License](LICENSE).
