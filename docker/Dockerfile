# LinuxPad 黄金镜像：Debian 12 (bookworm) ARM64 + 极简 XFCE4
# 构建方式见 build_rootfs.sh（--network host + --platform linux/arm64）
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=zh_CN.UTF-8 \
    LC_ALL=zh_CN.UTF-8 \
    TZ=Asia/Shanghai

# 网络加固：镜像源自动切换 + 多次重试（国内网络对单次连接偶发超时）
COPY docker-apt-retry.sh /usr/local/bin/docker-apt-retry.sh

# 0. 切换到国内 Debian 镜像并准备基础组件
RUN set -eux; \
    chmod +x /usr/local/bin/docker-apt-retry.sh; \
    /usr/local/bin/docker-apt-retry.sh \
        ca-certificates \
        curl \
        locales \
        tzdata \
        sudo \
        procps; \
    sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen; \
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen; \
    locale-gen; \
    ln -snf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime; \
    echo "Asia/Shanghai" > /etc/timezone; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# 1. 极简 XFCE4 桌面（严禁 xfce4-goodies 全家桶）
RUN set -eux; \
    /usr/local/bin/docker-apt-retry.sh \
        dbus-x11 \
        xfce4-session \
        xfwm4 \
        xfce4-panel \
        xfce4-terminal \
        xfce4-genmon-plugin \
        thunar \
        xdg-utils \
        adwaita-icon-theme \
        arc-theme \
        papirus-icon-theme \
        fonts-noto-cjk \
        fonts-jetbrains-mono \
        fontconfig \
        libgl1-mesa-dri \
        libglx-mesa0 \
        libegl-mesa0 \
        mesa-utils \
        libpulse0 \
        pulseaudio-utils; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# 2. 网页看电视（Debian 官方 Chromium）与编程 / AI Agent 基础工具链
RUN set -eux; \
    /usr/local/bin/docker-apt-retry.sh \
        chromium \
        git \
        wget \
        unzip \
        build-essential \
        ripgrep \
        fd-find \
        tmux \
        openssh-client \
        python3 \
        python3-pip \
        python3-venv \
        libnss3 \
        libatk1.0-0 \
        libatk-bridge2.0-0 \
        libcups2 \
        libdrm2 \
        libxkbcommon0 \
        libxcomposite1 \
        libxdamage1 \
        libxfixes3 \
        libxrandr2 \
        libgbm1 \
        libasound2 \
        libgtk-3-0 \
        libxshmfence1; \
    apt-get clean; \
    rm -rf /var/lib/apt/lists/*

# 3. Node.js v22 LTS（官方 ARM64 二进制，走国内 nodejs 镜像）+ pnpm
ARG NODE_VERSION=22.11.0
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "$ARCH" in \
        arm64) NODE_ARCH=arm64 ;; \
        amd64) NODE_ARCH=x64 ;; \
        *) echo "unsupported arch: $ARCH" >&2; exit 1 ;; \
    esac; \
    ok=0; \
    for base in \
        "https://mirrors.aliyun.com/nodejs-release" \
        "https://registry.npmmirror.com/-/binary/node" \
        "https://nodejs.org/dist" ; do \
        for try in 1 2 3; do \
            if curl -fsSL --retry 5 --retry-delay 3 --connect-timeout 20 -m 600 \
                -o /tmp/node.tar.xz \
                "${base}/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz"; then \
                ok=1; break 2; \
            fi; \
            echo "node download failed: ${base} (try ${try})"; sleep 5; \
        done; \
    done; \
    [ "$ok" = "1" ] || { echo "Node.js 下载失败" >&2; exit 1; }; \
    tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 \
        --exclude='*/CHANGELOG.md' --exclude='*/LICENSE' --exclude='*/README.md'; \
    rm -f /tmp/node.tar.xz; \
    node -v; \
    npm config set registry https://registry.npmmirror.com; \
    npm install -g pnpm@9; \
    npm cache clean --force; \
    pnpm --version

# 4. 默认开发用户 dev 与工作区目录
RUN set -eux; \
    useradd -m -s /bin/bash -G sudo dev; \
    echo "dev ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/dev; \
    chmod 0440 /etc/sudoers.d/dev; \
    mkdir -p /home/dev/Workspace /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml; \
    chown -R dev:dev /home/dev

# 5. 注入预置配置、封装脚本与零合成器 XFCE4 美化
COPY overlay/ /

RUN set -eux; \
    chmod +x /usr/local/bin/start-desktop.sh \
             /usr/local/bin/chromium-pad \
             /usr/local/bin/run-agent-app \
             /usr/local/bin/panel-sysmon.sh; \
    cp -a /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/. \
          /home/dev/.config/xfce4/xfconf/xfce-perchannel-xml/; \
    chown -R dev:dev /home/dev/.config; \
    fc-cache -f >/dev/null 2>&1 || true; \
    rm -rf /tmp/* /var/tmp/* /usr/local/bin/docker-apt-retry.sh

ENV DISPLAY=:0 \
    PULSE_SERVER=127.0.0.1:4713 \
    MOZ_FAKE_NO_SANDBOX=1 \
    NODE_OPTIONS="--max-old-space-size=1536"

WORKDIR /home/dev
CMD ["/usr/local/bin/start-desktop.sh"]
