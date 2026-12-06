import type { IpcResponse } from '@shared/types'

/**
 * 所有数据访问都经过主进程 IPC，渲染层不直接接触数据库。
 * 统一响应结构：{ code, message, data }，非 200 一律抛出中文错误。
 *
 * Web 版（2026-12-05）：没有 Electron 环境时（window.studyAPI 不存在），
 * 改走 HTTP 接口 /api/<channel> —— 服务端复用同一批 handler，行为完全一致。
 */
export async function invoke<T>(channel: string, payload?: unknown): Promise<T> {
  // contextBridge 只接受可结构化克隆的数据，Vue 的响应式代理需要先转为普通对象
  const plain = payload === undefined ? undefined : (JSON.parse(JSON.stringify(payload)) as unknown)

  // 桌面环境：走 Electron IPC
  if (window.studyAPI) {
    const response = (await window.studyAPI.invoke(channel, plain)) as IpcResponse<T>
    if (!response || response.code !== 200) {
      throw new Error(response?.message || '操作失败，请稍后重试')
    }
    return response.data as T
  }

  // Web 环境：走 HTTP API
  let response: IpcResponse<T>
  try {
    const result = await fetch(`/api/${encodeURIComponent(channel)}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(plain ?? {})
    })
    response = (await result.json()) as IpcResponse<T>
  } catch {
    throw new Error('无法连接到学习平台服务，请检查服务是否已启动')
  }
  if (!response || response.code !== 200) {
    throw new Error(response?.message || '操作失败，请稍后重试')
  }
  return response.data as T
}
