#!/usr/bin/env bash
# 容器入口：Xvfb 虚拟显示 → 窗口管理器 → Electron 应用 → x11vnc → noVNC
set -uo pipefail

DISPLAY_NUM="${DISPLAY_NUM:-99}"
SCREEN="${SCREEN:-1440x900x24}"
VNC_PORT="${VNC_PORT:-5900}"
NOVNC_PORT="${NOVNC_PORT:-6080}"
VNC_ENABLED="${ZXJ_VNC_ENABLED:-1}"
export DISPLAY=":${DISPLAY_NUM}"
export HOME="${HOME:-/root}"

log() { echo "[entrypoint] $(date '+%F %T') $*"; }

cleanup() {
    log "停止中..."
    for p in "$XVFB_PID" "$FLUX_PID" "$VNC_PID" "$WS_PID" "$APP_PID"; do
        [ -n "${p:-}" ] && kill "$p" 2>/dev/null
    done
    exit 0
}
trap cleanup TERM INT

# 1. 虚拟显示
log "启动 Xvfb ${DISPLAY} ${SCREEN}"
Xvfb "${DISPLAY}" -screen 0 "${SCREEN}" -nolisten tcp -ac >/tmp/xvfb.log 2>&1 &
XVFB_PID=$!

for _ in $(seq 1 40); do
    if xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1; then break; fi
    sleep 0.25
done
if ! xdpyinfo -display "${DISPLAY}" >/dev/null 2>&1; then
    log "Xvfb 启动失败"; cat /tmp/xvfb.log; exit 1
fi
log "Xvfb 就绪"

# 2. 窗口管理器（没有它 Electron 窗口没有 decorations，VNC 里体验差）
log "启动 fluxbox"
fluxbox >/tmp/fluxbox.log 2>&1 &
FLUX_PID=$!
sleep 1

# 3. Electron 应用
log "启动 Electron 应用"
cd /app || { log "找不到 /app"; exit 1; }
export ELECTRON_DISABLE_SANDBOX=1
export ELECTRON_OZONE_PLATFORM_HINT=x11
export NODE_ENV=production
# Chromium 的 userData 决定 bank.db / study-platform.db 落盘位置。
# 必须指向持久化卷，否则重建容器会丢账号、练习记录和错题本。
ELECTRON_USER_DATA="${ELECTRON_USER_DATA:-/root/.config/zx-study}"
mkdir -p "$ELECTRON_USER_DATA"
./node_modules/.bin/electron . --no-sandbox --disable-gpu --disable-dev-shm-usage \
    --user-data-dir="$ELECTRON_USER_DATA" \
    >/tmp/electron.log 2>&1 &
APP_PID=$!
log "Electron PID=$APP_PID (userData=$ELECTRON_USER_DATA)"

# 4/5. VNC + noVNC（仅桌面版需要；Web 模式关闭后不启动、不对外暴露）
VNC_PID=""
WS_PID=""
if [ "$VNC_ENABLED" = "1" ]; then
    log "启动 x11vnc :${VNC_PORT}"
    x11vnc -display "${DISPLAY}" -forever -shared -rfbport "${VNC_PORT}" \
        -nopw -noxdamage -quiet >/tmp/x11vnc.log 2>&1 &
    VNC_PID=$!

    log "启动 noVNC :${NOVNC_PORT}"
    websockify --web=/usr/share/novnc "${NOVNC_PORT}" "localhost:${VNC_PORT}" \
        >/tmp/websockify.log 2>&1 &
    WS_PID=$!
else
    log "已关闭 x11vnc / noVNC（仅 Web 模式）"
fi

sleep 2
if [ "$VNC_ENABLED" = "1" ]; then
    log "就绪 → 浏览器访问 http://<本机IP>:${NOVNC_PORT}/vnc.html?autoconnect=true&resize=scale"
else
    log "就绪 → 浏览器访问 http://<本机IP>:${ZXJ_WEB_PORT:-3901}/"
fi

# 任何一个关键进程退出就整体退出，让容器重启策略接管
while true; do
    for name in Xvfb fluxbox electron; do
        case "$name" in
            Xvfb) pid=$XVFB_PID ;;
            fluxbox) pid=$FLUX_PID ;;
            electron) pid=$APP_PID ;;
        esac
        if ! kill -0 "$pid" 2>/dev/null; then
            log "$name 已退出 (pid=$pid)，容器退出"
            exit 1
        fi
    done
    if [ "$VNC_ENABLED" = "1" ]; then
        for name in x11vnc websockify; do
            case "$name" in
                x11vnc) pid=$VNC_PID ;;
                websockify) pid=$WS_PID ;;
            esac
            if ! kill -0 "$pid" 2>/dev/null; then
                log "$name 已退出 (pid=$pid)，容器退出"
                exit 1
            fi
        done
    fi
    sleep 5
done
