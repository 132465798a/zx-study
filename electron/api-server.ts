/**
 * Web 版 API 服务器
 *
 * 背景（2026-12-05）：
 *   这是 Electron 桌面应用，没有服务端，Docker 里只能靠 VNC 操作，
 *   导致音频（英语听力）、麦克风（跟读评分）、手写笔迹全部受限。
 *
 * 做法：
 *   不改动任何业务代码 —— 把 Electron 主进程里已注册的 IPC handler
 *   同时暴露成 HTTP 接口，浏览器就能调用同一套逻辑。
 *   渲染层通过 src/api/client.ts 的双模 invoke 自动切换：
 *   有 window.studyAPI（桌面）走 IPC，没有（Web）走 fetch('/api/<channel>')。
 *
 * 开启方式：环境变量 ZXJ_WEB=1（容器里由 entrypoint 设置）
 */
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http'
import { createReadStream, existsSync, statSync } from 'node:fs'
import { extname, join, normalize, sep } from 'node:path'
import { app } from 'electron'
import { getIpcHandlers } from './ipc'
import { IPC_CHANNELS } from '../shared/ipc'

const PORT = Number(process.env.ZXJ_WEB_PORT || 3900)
const HOST = process.env.ZXJ_WEB_HOST || '0.0.0.0'
const MAX_BODY = 32 * 1024 * 1024 // 32MB，够传音频/导入数据

const MIME: Record<string, string> = {
  '.html': 'text/html; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8',
  '.json': 'application/json; charset=utf-8',
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.map': 'application/json; charset=utf-8'
}

function cors(res: ServerResponse): void {
  res.setHeader('Access-Control-Allow-Origin', '*')
  res.setHeader('Access-Control-Allow-Methods', 'GET,POST,OPTIONS')
  res.setHeader('Access-Control-Allow-Headers', 'Content-Type')
}

function sendJson(res: ServerResponse, status: number, body: unknown): void {
  const text = JSON.stringify(body)
  cors(res)
  res.setHeader('Content-Type', 'application/json; charset=utf-8')
  res.setHeader('Content-Length', Buffer.byteLength(text))
  res.writeHead(status)
  res.end(text)
}

async function readBody(req: IncomingMessage): Promise<unknown> {
  const chunks: Buffer[] = []
  let size = 0
  for await (const chunk of req) {
    const buf = chunk as Buffer
    size += buf.length
    if (size > MAX_BODY) throw new Error('请求体过大')
    chunks.push(buf)
  }
  if (!chunks.length) return {}
  const text = Buffer.concat(chunks).toString('utf8')
  if (!text.trim()) return {}
  try {
    return JSON.parse(text)
  } catch {
    throw new Error('请求体不是合法 JSON')
  }
}

function staticRoot(): string {
  return join(app.getAppPath(), 'out', 'renderer')
}

/** 静态资源 + SPA 回退 */
function serveStatic(req: IncomingMessage, res: ServerResponse): void {
  const root = staticRoot()
  if (!existsSync(root)) {
    sendJson(res, 404, { code: 404, message: '前端产物不存在，请先构建' })
    return
  }
  const url = new URL(req.url || '/', 'http://localhost')
  let pathname = decodeURIComponent(url.pathname)
  if (pathname === '/') pathname = '/index.html'
  // 防目录穿越
  const safe = normalize(pathname).replace(/^(\.\.[/\\])+/, '')
  let file = join(root, safe)
  if (!file.startsWith(root + sep) && file !== root) {
    sendJson(res, 403, { code: 403, message: '非法路径' })
    return
  }
  if (!existsSync(file) || statSync(file).isDirectory()) {
    file = join(root, 'index.html') // SPA 回退
    if (!existsSync(file)) {
      sendJson(res, 404, { code: 404, message: '未找到' })
      return
    }
  }
  cors(res)
  res.setHeader('Content-Type', MIME[extname(file).toLowerCase()] || 'application/octet-stream')
  createReadStream(file).pipe(res)
}

export function startApiServer(): void {
  const handlers = getIpcHandlers()

  const server = createServer((req, res) => {
    void (async () => {
      try {
        if (req.method === 'OPTIONS') {
          cors(res)
          res.writeHead(204)
          res.end()
          return
        }

        const url = new URL(req.url || '/', 'http://localhost')

        if (url.pathname === '/api/health') {
          sendJson(res, 200, { code: 200, message: 'ok', data: { channels: handlers.size } })
          return
        }

        if (req.method === 'POST' && url.pathname.startsWith('/api/')) {
          const channel = decodeURIComponent(url.pathname.slice('/api/'.length))
          if (!IPC_CHANNELS.includes(channel)) {
            sendJson(res, 403, { code: 403, message: '非法的调用通道' })
            return
          }
          const handler = handlers.get(channel)
          if (!handler) {
            sendJson(res, 404, { code: 404, message: `通道未注册：${channel}` })
            return
          }
          const payload = await readBody(req)
          const result = await handler(payload as Record<string, unknown>)
          sendJson(res, 200, result)
          return
        }

        if (req.method === 'GET') {
          serveStatic(req, res)
          return
        }

        sendJson(res, 405, { code: 405, message: '不支持的方法' })
      } catch (error) {
        const message = error instanceof Error ? error.message : '服务器内部错误'
        console.error('[api] 请求处理失败：', error)
        sendJson(res, 500, { code: 500, message })
      }
    })()
  })

  server.listen(PORT, HOST, () => {
    console.log(`[api] Web 版接口已启动：http://${HOST}:${PORT}/  (${handlers.size} 个通道)`)
  })

  server.on('error', (error) => {
    console.error('[api] 监听失败：', error)
  })
}
