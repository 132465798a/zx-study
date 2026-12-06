// 在容器内用 Electron 加载 Web 版页面，捕获渲染结果与控制台报错
const { app, BrowserWindow } = require('electron')
const fs = require('node:fs')

const URL = process.env.TARGET_URL || 'http://127.0.0.1:3901/'
const OUT = process.env.OUT_PNG || '/tmp/web_shot.png'

app.commandLine.appendSwitch('no-sandbox')
app.disableHardwareAcceleration()

app.whenReady().then(async () => {
  const win = new BrowserWindow({
    width: 1400,
    height: 880,
    show: false,
    webPreferences: { contextIsolation: true, nodeIntegration: false }
  })

  const logs = []
  win.webContents.on('console-message', (_e, level, message) => {
    logs.push(`[console.${level}] ${message}`)
  })
  win.webContents.on('did-fail-load', (_e, code, desc, url) => {
    logs.push(`[did-fail-load] ${code} ${desc} ${url}`)
  })

  try {
    await win.loadURL(URL)
  } catch (e) {
    logs.push(`[loadURL-throw] ${e.message}`)
  }

  // 等待 Vue 应用渲染
  await new Promise((r) => setTimeout(r, 6000))

  const title = await win.webContents.executeJavaScript('document.title').catch(() => '?')
  const bodyLen = await win.webContents
    .executeJavaScript('document.body ? document.body.innerText.length : -1')
    .catch(() => -1)
  const snippet = await win.webContents
    .executeJavaScript('document.body ? document.body.innerText.slice(0,300) : ""')
    .catch(() => '')
  const hasApi = await win.webContents
    .executeJavaScript('typeof window.studyAPI')
    .catch(() => 'err')

  const image = await win.webContents.capturePage()
  fs.writeFileSync(OUT, image.toPNG())

  console.log('URL        :', URL)
  console.log('title      :', title)
  console.log('bodyTextLen:', bodyLen)
  console.log('studyAPI   :', hasApi)
  console.log('bodyText   :', JSON.stringify(snippet))
  console.log('--- console/errors ---')
  console.log(logs.length ? logs.join('\n') : '(无报错)')
  console.log('截图       :', OUT, fs.statSync(OUT).size, '字节')
  app.exit(0)
})
