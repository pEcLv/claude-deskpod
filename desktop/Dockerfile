# syntax=docker/dockerfile:1

# ==============================================================================
# Stage 1: Build lightweight X11 keyfix helper against the same Ubuntu base
# ==============================================================================
FROM lscr.io/linuxserver/webtop:ubuntu-xfce AS keyfix-builder

ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG http_proxy
ARG https_proxy
ARG NO_PROXY
ARG no_proxy

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      gcc \
      make \
      libc6-dev \
      libx11-dev \
      libxtst-dev && \
    rm -rf /var/lib/apt/lists/*

COPY keyfix /tmp/keyfix
RUN make -C /tmp/keyfix

# ==============================================================================
# Stage 2: DeskPod isolated XFCE + Selkies desktop image
# ==============================================================================
FROM lscr.io/linuxserver/webtop:ubuntu-xfce

ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG http_proxy
ARG https_proxy
ARG NO_PROXY
ARG no_proxy

ARG NODE_MAJOR=22
ARG INSTALL_CLAUDE_CODE=true
ARG INSTALL_CLAUDE_DESKTOP=true
ARG INSTALL_CHROME_EXT=true

ENV DEBIAN_FRONTEND=noninteractive

# 1. Core packages, US locale, CJK display fonts (NO local IME daemons)
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      wget \
      gnupg \
      lsb-release \
      software-properties-common \
      locales \
      tzdata \
      git \
      jq \
      ripgrep \
      fd-find \
      tmux \
      openssh-client \
      unzip \
      zip \
      dnsutils \
      iproute2 \
      netcat-openbsd \
      python3 \
      python3-pip \
      python3-venv \
      xclip \
      xdotool \
      x11-xkb-utils \
      x11-utils \
      libxtst6 \
      libx11-6 \
      gnome-keyring \
      libsecret-1-0 \
      libsecret-tools \
      dbus-x11 \
      libnotify-bin \
      fonts-liberation \
      fonts-noto-cjk \
      fonts-noto-color-emoji && \
    locale-gen en_US.UTF-8 && \
    update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 && \
    apt-get purge -y 'ibus*' 'fcitx*' 'uim*' 2>/dev/null || true && \
    apt-get autoremove -y && \
    rm -rf /var/lib/apt/lists/*

# 2. Node.js LTS (amd64 & arm64)
RUN mkdir -p /usr/share/keyrings && \
    rm -f /etc/apt/sources.list.d/nodesource.sources /etc/apt/sources.list.d/nodesource.list && \
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
      | gpg --batch --yes --dearmor -o /usr/share/keyrings/nodesource.gpg && \
    echo "deb [signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
      > /etc/apt/sources.list.d/nodesource.list && \
    apt-get update && \
    apt-get install -y --no-install-recommends nodejs && \
    rm -rf /var/lib/apt/lists/*

# 3. Browser: Google Chrome Stable on amd64, native non-snap Chromium on arm64
RUN ARCH="$(dpkg --print-architecture)" && \
    if [ "${ARCH}" = "amd64" ]; then \
      curl -fsSL https://dl.google.com/linux/linux_signing_key.pub \
        | gpg --batch --yes --dearmor -o /usr/share/keyrings/google-chrome.gpg && \
      echo "deb [arch=amd64 signed-by=/usr/share/keyrings/google-chrome.gpg] https://dl.google.com/linux/chrome/deb/ stable main" \
        > /etc/apt/sources.list.d/google-chrome.list && \
      apt-get update && \
      apt-get install -y --no-install-recommends google-chrome-stable; \
    else \
      add-apt-repository -y ppa:xtradeb/apps && \
      apt-get update && \
      apt-get install -y --no-install-recommends chromium; \
    fi && \
    rm -rf /var/lib/apt/lists/*

# 4. Optional: Claude Code CLI (installed globally outside /config volume)
RUN if [ "${INSTALL_CLAUDE_CODE}" = "true" ]; then \
      npm install -g @anthropic-ai/claude-code && \
      npm cache clean --force; \
    fi

# 5. Optional: Claude Desktop (official Anthropic APT repo, community fallback)
RUN if [ "${INSTALL_CLAUDE_DESKTOP}" = "true" ]; then \
      set -e; \
      if curl -fsSLo /usr/share/keyrings/claude-desktop-archive-keyring.asc \
           https://downloads.claude.ai/claude-desktop/key.asc && \
         echo "deb [signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
           > /etc/apt/sources.list.d/claude-desktop.list && \
         apt-get update && \
         apt-get install -y --no-install-recommends claude-desktop; then \
        echo "Installed official claude-desktop package"; \
      else \
        rm -f /etc/apt/sources.list.d/claude-desktop.list; \
        curl -fsSL https://pkg.claude-desktop-debian.dev/KEY.gpg \
          | gpg --batch --yes --dearmor -o /usr/share/keyrings/claude-desktop-unofficial.gpg && \
        echo "deb [signed-by=/usr/share/keyrings/claude-desktop-unofficial.gpg arch=amd64,arm64] https://pkg.claude-desktop-debian.dev/ stable main" \
          > /etc/apt/sources.list.d/claude-desktop-unofficial.list && \
        apt-get update && \
        apt-get install -y --no-install-recommends claude-desktop-unofficial; \
      fi && \
      rm -rf /var/lib/apt/lists/*; \
    fi

# 6. Copy keyfix binary and container rootfs overlay
COPY --from=keyfix-builder /tmp/keyfix/deskpod-keyfix /usr/local/bin/deskpod-keyfix
COPY root/ /

# Webtop's wrapper hardcodes chromium.desktop and discards the requested URL.
# Restore the packaged XFCE command only on images with that wrapper.
RUN if [ -x /usr/bin/exo-open-real ] && grep -qF '/usr/share/applications/chromium.desktop' /usr/bin/exo-open; then \
      ln -sf /usr/bin/exo-open-real /usr/bin/exo-open; \
    fi

# Optionally remove Chrome extension auto-install policy
RUN if [ "${INSTALL_CHROME_EXT}" != "true" ]; then \
      rm -f /etc/opt/chrome/policies/managed/claude-extension.json \
            /etc/chromium/policies/managed/claude-extension.json; \
    fi && \
    chmod 0755 \
      /custom-cont-init.d/* \
      /defaults/startwm.sh \
      /usr/local/bin/deskpod-* \
      /usr/local/bin/hostrun \
      /opt/hostrun/*.sh

# Clear build-time proxy variables so runtime never sees them
ENV HTTP_PROXY="" \
    HTTPS_PROXY="" \
    http_proxy="" \
    https_proxy="" \
    NO_PROXY="" \
    no_proxy=""
