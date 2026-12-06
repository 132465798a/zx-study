# 正贤学习平台（zx-study）容器化部署
#
# 这是 Electron 桌面应用，没有服务端。方案是：容器里用 Xvfb 提供虚拟显示，
# 跑真实 Electron 应用，再用 x11vnc + noVNC 把画面投到浏览器里操作。
# 好处：应用代码零改动，题库/ASR/打印/跟读评分全部保留。
#
# 构建：docker compose build
# 运行：docker compose up -d
# 访问：http://<NAS_IP>:6081/vnc.html?autoconnect=true&resize=scale

FROM node:22-bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    ELECTRON_MIRROR=https://npmmirror.com/mirrors/electron/ \
    ELECTRON_SKIP_BINARY_DOWNLOAD=0 \
    npm_config_build_from_source=false

# Electron 运行时依赖 + 虚拟显示 + VNC + 中文字体
# 源用阿里云镜像：容器网络里 deb.debian.org 只有 ~78KB/s 且会反复重试，
# 实测阿里云 HTTP 源快一个数量级。基础镜像没有 CA 证书，所以只能用 HTTP 源。
RUN set -eux; \
    rm -f /etc/apt/sources.list.d/*.sources /etc/apt/sources.list.d/*.list; \
    printf '%s\n' \
        'deb http://mirrors.aliyun.com/debian bookworm main' \
        'deb http://mirrors.aliyun.com/debian bookworm-updates main' \
        'deb http://mirrors.aliyun.com/debian-security bookworm-security main' \
        > /etc/apt/sources.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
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
        libpango-1.0-0 \
        libcairo2 \
        libgtk-3-0 \
        libx11-xcb1 \
        libxshmfence1 \
        libxss1 \
        xvfb \
        x11vnc \
        x11-utils \
        fluxbox \
        novnc \
        websockify \
        fonts-noto-cjk \
        fonts-noto-color-emoji \
        ca-certificates \
        python3 \
        make \
        g++ \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

# 先只拷依赖清单，命中 Docker 层缓存
COPY .npmrc package.json package-lock.json ./

# 安装依赖。
# 注意：这里必须 --ignore-scripts —— package.json 的 postinstall 会执行
#       electron-rebuild -w better-sqlite3，而它此时必然失败（见下一步）。
RUN npm ci --ignore-scripts --no-audit --no-fund

# better-sqlite3 必须在 Electron ABI 下重编译（Electron 的 Node ABI 与 Node 本体不同）。
#
# Electron 44 的 V8 头文件问题（2026-12-04 实测定位）：
#   v8config.h 里  #define V8_DEPRECATED(message) [[deprecated(message)]]
#   同时类名位置还有 __attribute__((visibility("default")))（USING_V8_SHARED 时）
#   → class [[deprecated("x")]] __attribute__((visibility("default"))) Value {
#   → Debian 12 自带 GCC 12 解析不了：
#     error: expected identifier before '__attribute__'
#   （已用 Electron 44 真实头文件在宿主上复现并验证修复有效）
#
# 解法：把头文件里 V8_DEPRECATED 的展开改成空 —— 等价于关掉 V8 弃用告警，
#       对编译结果无影响；比升级 GCC 轻量得多。
# 头文件位置不写死版本号，自动定位（electron 版本升级也不会失效）。
RUN set -eux; \
    npx electron-rebuild -f -w better-sqlite3 || true; \
    V8CFG="$(find /root/.electron-gyp -name v8config.h 2>/dev/null | head -1)"; \
    test -n "$V8CFG"; \
    echo "patching $V8CFG"; \
    sed -i -E 's@^(\s*#\s*define\s+V8_DEPRECATED\(message\)\s+)\[\[deprecated\(message\)\]\]@\1@' "$V8CFG"; \
    grep -n 'define V8_DEPRECATED(message)' "$V8CFG"; \
    npx electron-rebuild -f -w better-sqlite3; \
    npx electron-rebuild -f -w sherpa-onnx-node || echo "[warn] sherpa-onnx-node 重编译失败，ASR 跟读评分将降级"

COPY . .

# 准备题库(已存在则跳过) + 下载 ASR 模型(约 45MB) + 构建渲染层/主进程
RUN node scripts/ensure-bank.cjs \
    && node scripts/ensure-asr.cjs --required \
    && npx electron-vite build \
    && echo "[build] out/ 产物:" && ls -la out/

# 题库/音频/ASR 模型从宿主机挂载，便于随时更新题库而不用重建镜像
VOLUME ["/app/build"]

ENV DISPLAY_NUM=99 \
    SCREEN=1440x900x24 \
    VNC_PORT=5900 \
    NOVNC_PORT=6080 \
    HOME=/root

EXPOSE 6080 5900

COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +x /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
