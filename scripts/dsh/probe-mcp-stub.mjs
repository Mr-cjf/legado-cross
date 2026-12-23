#!/usr/bin/env node
/**
 * Wave 7 MCP stub: a minimal streamable-HTTP MCP server on 127.0.0.1 standing
 * in for the legado-cross App's MCP endpoint (127.0.0.1:1236/mcp), used by
 * probe-sdk-ndjson.mjs to verify the dsh MCP patch path with fake data only.
 *
 * Implements the legado legacy fallback exactly as the App does:
 *   POST /mcp "server/discover" -> HTTP 200 with JSON-RPC error -32601 (no session)
 *   POST /mcp "initialize"      -> result + `Mcp-Session-Id` response header
 *   POST /mcp "notifications/initialized" -> 202 empty body
 *   POST /mcp "tools/list"      -> two legado-shaped tools
 *   POST /mcp "tools/call"      -> canned tool results
 *   GET  /mcp                   -> 405 (Allow: POST, DELETE)
 *   DELETE /mcp                 -> 200
 *
 * Every request is logged to --log as one JSON line: method, id, presence of
 * the X-Legado-Token header (boolean + sha256 prefix only, never the value),
 * and for tools/call the tool name and arguments.
 *
 * Usage: node probe-mcp-stub.mjs --port 1236 --log <file>
 */
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { writeFile, appendFile } from 'node:fs/promises'

function parseArgs(argv) {
  const out = {}
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--port') out.port = Number(argv[++i])
    else if (argv[i] === '--log') out.log = argv[++i]
    else throw new Error(`unknown argument ${argv[i]}`)
  }
  out.port ??= 1236
  return out
}
const { port, log } = parseArgs(process.argv.slice(2))
if (log === undefined) throw new Error('--log is required')

await writeFile(log, '', 'utf8')
async function logEntry(entry) {
  await appendFile(log, JSON.stringify({ t: Date.now(), ...entry }) + '\n', 'utf8')
}

const TOOLS = [
  {
    name: 'list_sources',
    description: '列出 legado 书源摘要（可按名称或地址过滤）。stub 数据，仅用于协议验证。',
    inputSchema: { type: 'object', properties: { search: { type: 'string', description: '可选关键字' } }, required: [] },
  },
  {
    name: 'debug_source',
    description: '按调试 key 顺序验证书源并返回阶段化结果。stub 数据，仅用于协议验证。',
    inputSchema: {
      type: 'object',
      properties: {
        draftId: { type: 'string' },
        source: { type: 'string' },
        url: { type: 'string' },
        key: { type: 'string' },
        timeoutSec: { type: 'number', minimum: 10, maximum: 600 },
      },
      required: [],
    },
  },
]

const server = createServer(async (req, res) => {
  const url = new URL(req.url, `http://127.0.0.1:${String(port)}`)
  if (url.pathname !== '/mcp') {
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ error: 'not found' }))
    return
  }
  if (req.method === 'GET') {
    res.writeHead(405, { Allow: 'POST, DELETE' })
    res.end()
    return
  }
  if (req.method === 'DELETE') {
    await logEntry({ dir: 'http', method: 'DELETE', path: url.pathname, status: 200 })
    res.writeHead(200)
    res.end()
    return
  }
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  const bodyText = Buffer.concat(chunks).toString('utf8')
  let message
  try { message = JSON.parse(bodyText) } catch { res.writeHead(400); res.end('bad json'); return }

  const token = req.headers['x-legado-token']
  const tokenDigest = typeof token === 'string'
    ? createHash('sha256').update(token, 'utf8').digest('hex').slice(0, 12)
    : undefined
  const base = {
    dir: 'http',
    method: req.method,
    path: url.pathname,
    rpcMethod: message?.method,
    id: message?.id,
    hasLegadoToken: typeof token === 'string' && token.length > 0,
    tokenSha256Prefix: tokenDigest,
  }

  if (message?.method === 'server/discover') {
    await logEntry({ ...base, status: 200, note: 'legacy fallback: -32601' })
    res.writeHead(200, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, error: { code: -32601, message: 'Method not found' } }))
    return
  }
  if (message?.method === 'initialize') {
    const sessionId = `stub-session-${String(Date.now())}`
    await logEntry({ ...base, status: 200, sessionId })
    res.writeHead(200, { 'content-type': 'application/json', 'mcp-session-id': sessionId })
    res.end(JSON.stringify({
      jsonrpc: '2.0',
      id: message.id,
      result: {
        protocolVersion: '2025-06-18',
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: 'legado-stub', version: '0.0.1' },
      },
    }))
    return
  }
  if (message?.method === 'notifications/initialized') {
    await logEntry({ ...base, status: 202 })
    res.writeHead(202)
    res.end()
    return
  }
  if (message?.method === 'tools/list') {
    await logEntry({ ...base, status: 200 })
    res.writeHead(200, { 'content-type': 'application/json', 'mcp-session-id': String(req.headers['mcp-session-id'] ?? 'missing') })
    res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, result: { tools: TOOLS } }))
    return
  }
  if (message?.method === 'tools/call') {
    const name = message?.params?.name
    await logEntry({ ...base, status: 200, tool: name, args: message?.params?.arguments ?? {} })
    let content
    if (name === 'list_sources') {
      content = [{ type: 'text', text: JSON.stringify([{ bookSourceUrl: 'https://stub.example/a', bookSourceName: 'Stub书源A' }, { bookSourceUrl: 'https://stub.example/b', bookSourceName: 'Stub书源B' }]) }]
    } else if (name === 'debug_source') {
      content = [{ type: 'text', text: JSON.stringify({ stages: [{ stage: '10', name: '入口', ok: true, message: 'stub entry ok' }, { stage: '1000', name: '完成', ok: true, message: 'stub debug finished' }] }) }]
    } else {
      res.writeHead(200, { 'content-type': 'application/json' })
      res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, result: { content: [{ type: 'text', text: `unknown tool ${String(name)}` }], isError: true } }))
      return
    }
    res.writeHead(200, { 'content-type': 'application/json', 'mcp-session-id': String(req.headers['mcp-session-id'] ?? 'missing') })
    res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, result: { content, isError: false } }))
    return
  }
  await logEntry({ ...base, status: 200, note: 'unknown method -32601' })
  res.writeHead(200, { 'content-type': 'application/json' })
  res.end(JSON.stringify({ jsonrpc: '2.0', id: message?.id, error: { code: -32601, message: 'Method not found' } }))
})

server.listen(port, '127.0.0.1', () => {
  process.stdout.write(`listening on 127.0.0.1:${String(port)}\n`)
})
