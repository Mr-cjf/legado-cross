#!/usr/bin/env node
/**
 * Wave 7K 验收：脚本化本地模型 stub（Anthropic Messages 兼容 SSE 端点）。
 *
 * 用于让真实 dsh runtime（`--profile sdk`）在**不联网、不用真实 API Key**的前提下，
 * 按剧本发起真实的 `mcp__legado__*` 工具调用并输出最终文本。协议形状与
 * `probe-llm-stub.mjs` 一致（message_start / content_block_* / message_delta / message_stop）。
 *
 * 用法：
 *   node stub-model-server.mjs --port 0 --scenario <scenario.json> --log <requests.jsonl>
 *
 * 剧本（scenario.json）：
 *   { "steps": [
 *       { "kind": "tool", "name": "mcp__legado__save_source", "input": { ... } },
 *       { "kind": "tool", "name": "mcp__legado__debug_source", "input": { "draftId": "{{DRAFT_ID}}" } },
 *       { "kind": "text", "text": "书源已完成验证，请在本机 App 确认保存" }
 *   ] }
 *
 * 推进规则：发出 tool_use 后，等待下一次请求里出现与它匹配的 tool_result（按 tool_use_id），
 * 才推进到下一条剧本；剧本耗尽后一律回文本 `OK`（end_turn）。
 * `{{DRAFT_ID}}` 占位符从请求中最近一次 tool_result 文本里的 JSON `draftId` 字段解析。
 *
 * 日志：每请求一行 JSON（头名称、是否带凭据、消息/工具计数、命中剧本步骤、是否触发占位符替换），
 * 不含任何凭据值；假 Key 形如 `sk-...` 的片段会被脱敏为 `sk-***`。
 * 启动成功后 stdout 输出一行：`STUB_READY {"port":<port>,"pid":<pid>}`。
 */
import { appendFile, readFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'

function parseArgs(argv) {
  const out = { port: 0 }
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--port') out.port = Number(argv[++i])
    else if (argv[i] === '--scenario') out.scenario = argv[++i]
    else if (argv[i] === '--log') out.log = argv[++i]
    else throw new Error(`unknown argument ${argv[i]}`)
  }
  if (!Number.isInteger(out.port) || out.port < 0) throw new Error('--port must be a non-negative integer')
  if (out.scenario === undefined) throw new Error('--scenario is required')
  if (out.log === undefined) throw new Error('--log is required')
  return out
}

const { port, scenario, log } = parseArgs(process.argv.slice(2))
const steps = JSON.parse(await readFile(scenario, 'utf8')).steps
if (!Array.isArray(steps) || steps.length === 0) throw new Error('scenario.steps must be a non-empty array')
await writeFile(log, '', 'utf8')

const redact = (value) => String(value).replace(/sk-[A-Za-z0-9._-]+/g, 'sk-***')

function sse(res, event) {
  res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`)
}

function sendEvents(res, events) {
  res.writeHead(200, {
    'content-type': 'text/event-stream',
    'cache-control': 'no-cache',
    connection: 'keep-alive',
  })
  for (const event of events) sse(res, event)
  res.end()
}

/** 收集请求里所有 tool_result 的文本。 */
function toolResultTexts(messages) {
  const texts = []
  for (const message of messages) {
    if (!Array.isArray(message?.content)) continue
    for (const block of message.content) {
      if (block?.type !== 'tool_result') continue
      if (typeof block.content === 'string') texts.push(block.content)
      else if (Array.isArray(block.content)) {
        for (const item of block.content) {
          if (typeof item?.text === 'string') texts.push(item.text)
        }
      }
    }
  }
  return texts
}

function findDraftId(texts) {
  for (let i = texts.length - 1; i >= 0; i -= 1) {
    const text = texts[i]
    try {
      const parsed = JSON.parse(text)
      if (parsed && typeof parsed === 'object' && typeof parsed.draftId === 'string') return parsed.draftId
    } catch {
      // 非 JSON，继续用正则兜底
    }
    const plain = text.match(/"draftId"\s*:\s*"([^"]+)"/)
    if (plain) return plain[1]
    const escaped = text.match(/\\"draftId\\"\s*:\s*\\"([^"\\]+)\\"/)
    if (escaped) return escaped[1]
  }
  return null
}

/** 汇总一条 tool_result 给日志（长度、是否 error、解析出的关键字段；不含全文）。 */
function summarizeToolResult(block) {
  const parts = []
  if (typeof block?.content === 'string') parts.push(block.content)
  else if (Array.isArray(block?.content)) {
    for (const item of block.content) {
      if (typeof item?.text === 'string') parts.push(item.text)
    }
  }
  const text = parts.join('\n')
  const out = {
    toolUseId: block?.tool_use_id ?? null,
    isError: block?.is_error === true,
    length: text.length,
    preview: redact(text.slice(0, 240).replace(/\s+/g, ' ')),
  }
  const tries = [text]
  const first = text.indexOf('{')
  const last = text.lastIndexOf('}')
  if (first >= 0 && last > first) tries.push(text.slice(first, last + 1))
  for (const candidate of tries) {
    try {
      const parsed = JSON.parse(candidate)
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        out.jsonKeys = Object.keys(parsed)
        if (typeof parsed.draftId === 'string') out.draftId = parsed.draftId
        if (typeof parsed.revision === 'number') out.revision = parsed.revision
        if (typeof parsed.status === 'string') out.status = parsed.status
        if (typeof parsed.verified === 'boolean') out.verified = parsed.verified
        if (Array.isArray(parsed.stages)) {
          out.stages = parsed.stages.map((stage) => ({ stage: stage?.stage ?? null, ok: stage?.ok ?? null }))
        }
        break
      }
    } catch {
      // 继续尝试下一种解析方式
    }
  }
  return out
}

function substitute(value, vars) {
  if (typeof value === 'string') {
    let out = value
    for (const [key, replacement] of Object.entries(vars)) {
      out = out.replaceAll(`{{${key}}}`, replacement)
    }
    return out
  }
  if (Array.isArray(value)) return value.map((item) => substitute(item, vars))
  if (value && typeof value === 'object') {
    const out = {}
    for (const [key, item] of Object.entries(value)) out[key] = substitute(item, vars)
    return out
  }
  return value
}

let requestCount = 0
let stepIndex = 0
let pendingToolUseId = null
let toolCounter = 0

const server = createServer(async (req, res) => {
  if (req.method !== 'POST' || !req.url.endsWith('/messages')) {
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ error: 'not found' }))
    return
  }
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  let body
  try {
    body = JSON.parse(Buffer.concat(chunks).toString('utf8'))
  } catch {
    res.writeHead(400)
    res.end('bad json')
    return
  }

  requestCount += 1
  const messages = Array.isArray(body?.messages) ? body.messages : []
  const resultBlocks = []
  for (const message of messages) {
    if (!Array.isArray(message?.content)) continue
    for (const block of message.content) {
      if (block?.type === 'tool_result') resultBlocks.push(block)
    }
  }
  const hasToolResult = resultBlocks.length > 0

  // 推进剧本：只有看到与上一发 tool_use 匹配的 tool_result 才进入下一步。
  let advanced = false
  if (pendingToolUseId !== null) {
    const matched = resultBlocks.some((block) => block?.tool_use_id === pendingToolUseId)
    if (matched) {
      pendingToolUseId = null
      stepIndex += 1
      advanced = true
    }
  }

  const step = stepIndex < steps.length ? steps[stepIndex] : { kind: 'text', text: 'OK' }
  const texts = toolResultTexts(messages)
  const draftId = findDraftId(texts)
  const model = typeof body?.model === 'string' ? body.model : 'deepseek-v4-flash'
  const hasCredential = ['authorization', 'x-api-key'].some(
    (name) => typeof req.headers[name] === 'string' && req.headers[name].length > 0,
  )

  const events = [
    {
      type: 'message_start',
      message: {
        id: `msg_wave7k_stub_${String(requestCount)}`,
        type: 'message',
        role: 'assistant',
        model,
        content: [],
        stop_reason: null,
        stop_sequence: null,
        usage: { input_tokens: 10, output_tokens: 1 },
      },
    },
  ]

  let usedTool = null
  if (step.kind === 'tool') {
    const vars = {}
    if (draftId !== null) vars.DRAFT_ID = draftId
    const args = substitute(step.input ?? {}, vars)
    toolCounter += 1
    const toolUseId = `toolu_wave7k_stub_${String(toolCounter)}`
    pendingToolUseId = toolUseId
    usedTool = { name: step.name, toolUseId }
    events.push(
      {
        type: 'content_block_start',
        index: 0,
        content_block: { type: 'tool_use', id: toolUseId, name: step.name, input: {} },
      },
      {
        type: 'content_block_delta',
        index: 0,
        delta: { type: 'input_json_delta', partial_json: JSON.stringify(args) },
      },
      { type: 'content_block_stop', index: 0 },
      {
        type: 'message_delta',
        delta: { stop_reason: 'tool_use', stop_sequence: null },
        usage: { output_tokens: 5 },
      },
      { type: 'message_stop' },
    )
  } else {
    const reply = step.kind === 'text' ? step.text : 'OK'
    events.push(
      { type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } },
      { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: reply } },
      { type: 'content_block_stop', index: 0 },
      {
        type: 'message_delta',
        delta: { stop_reason: 'end_turn', stop_sequence: null },
        usage: { output_tokens: 2 },
      },
      { type: 'message_stop' },
    )
  }

  await appendFile(
    log,
    `${JSON.stringify({
      t: Date.now(),
      request: requestCount,
      path: req.url,
      headerNames: Object.keys(req.headers).sort(),
      hasCredential,
      model,
      stream: body?.stream,
      messageCount: messages.length,
      toolCount: Array.isArray(body?.tools) ? body.tools.length : 0,
      toolNames: (body?.tools ?? [])
        .map((tool) => tool?.name)
        .filter((name) => typeof name === 'string' && name.includes('legado')),
      hasToolResult,
      toolResults: resultBlocks.map(summarizeToolResult),
      advanced,
      stepIndex,
      stepKind: step.kind,
      draftIdResolved: draftId !== null,
      toolName: usedTool?.name ?? null,
      toolUseId: usedTool?.toolUseId ?? null,
      reply: usedTool ? null : redact(step.kind === 'text' ? step.text : 'OK'),
    })}\n`,
    'utf8',
  )

  sendEvents(res, events)
})

server.listen(port, '127.0.0.1', () => {
  const actual = server.address().port
  process.stdout.write(`STUB_READY ${JSON.stringify({ port: actual, pid: process.pid })}\n`)
})

for (const signal of ['SIGINT', 'SIGTERM']) {
  process.on(signal, () => {
    server.close(() => process.exit(0))
  })
}
