#!/usr/bin/env node
/**
 * Wave 7 LLM stub: a local Anthropic-Messages-compatible SSE endpoint used by
 * probe-sdk-ndjson.mjs (`--llm-stub`) to exercise real tool-call turns without a
 * provider credential. It never talks to the network and never sees a real key.
 *
 * Scenario selection (`--scenario`):
 *   text  reply "OK" and stop (end_turn)
 *   mcp   first request: tool_use `mcp__legado__debug_source`; then "OK"
 *   ask   first request: tool_use `ask_user_question`; then "OK"
 *   approval  first request: tool_use `pwsh` with sandbox_permissions=danger-full-access
 *             (asks the host for approval/request); then "OK"
 *
 * Request 1 produces the scenario tool call; every later request (after the
 * harness fed the tool result back) produces a short text answer and end_turn.
 * Every request is logged to `--log` as one JSON line with header NAMES only,
 * a boolean for credential headers, and a body shape summary (never values).
 *
 * Usage: node probe-llm-stub.mjs --port 12361 --log <file> [--scenario text|mcp|ask]
 */
import { appendFile, writeFile } from 'node:fs/promises'
import { createServer } from 'node:http'

function parseArgs(argv) {
  const out = { scenario: 'text' }
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === '--port') out.port = Number(argv[++i])
    else if (argv[i] === '--log') out.log = argv[++i]
    else if (argv[i] === '--scenario') out.scenario = argv[++i]
    else throw new Error(`unknown argument ${argv[i]}`)
  }
  out.port ??= 12361
  if (out.log === undefined) throw new Error('--log is required')
  if (!['text', 'mcp', 'ask', 'approval'].includes(out.scenario)) throw new Error(`unknown scenario ${out.scenario}`)
  return out
}
const { port, log, scenario } = parseArgs(process.argv.slice(2))
await writeFile(log, '', 'utf8')

function sse(res, event) {
  res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`)
}
function sendEvents(res, events) {
  res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache', connection: 'keep-alive' })
  for (const event of events) sse(res, event)
  res.end()
}

const SCENARIO_TOOL = {
  mcp: { name: 'mcp__legado__debug_source', args: { source: 'Stub源A', url: 'https://stub.example/a', timeoutSec: 60 } },
  ask: {
    name: 'ask_user_question',
    args: {
      questions: [
        {
          id: 'q1',
          question: '请选择一个选项',
          header: 'Confirm',
          options: [{ label: '选项A' }, { label: '选项B' }],
        },
      ],
    },
  },
  approval: {
    name: 'pwsh',
    args: {
      description: 'Probe approval round-trip without side effects',
      command: "Write-Output 'wave7-approval-ok'",
      sandbox_permissions: 'danger-full-access',
      justification: 'Wave 7 probe: verify the approval/request round-trip through the SDK stdio channel.',
    },
  },
}

let requestCount = 0
const server = createServer(async (req, res) => {
  if (req.method !== 'POST' || !req.url.endsWith('/messages')) {
    res.writeHead(404, { 'content-type': 'application/json' })
    res.end(JSON.stringify({ error: 'not found' }))
    return
  }
  const chunks = []
  for await (const chunk of req) chunks.push(chunk)
  const text = Buffer.concat(chunks).toString('utf8')
  let body
  try { body = JSON.parse(text) } catch { res.writeHead(400); res.end('bad json'); return }
  requestCount += 1
  const headerNames = Object.keys(req.headers).sort()
  const hasCredential = ['authorization', 'x-api-key'].some(name => typeof req.headers[name] === 'string' && req.headers[name].length > 0)
  const messages = Array.isArray(body?.messages) ? body.messages : []
  const hasToolResult = messages.some(message => Array.isArray(message?.content)
    && message.content.some(block => block?.type === 'tool_result'))
  await appendFile(log, JSON.stringify({
    t: Date.now(),
    request: requestCount,
    path: req.url,
    headerNames,
    hasCredential,
    model: body?.model,
    stream: body?.stream,
    messageCount: messages.length,
    toolCount: Array.isArray(body?.tools) ? body.tools.length : 0,
    toolNames: (body?.tools ?? []).map(tool => tool?.name).filter(name => typeof name === 'string' && name.includes('legado')),
    hasToolResult,
  }) + '\n', 'utf8')

  const model = typeof body?.model === 'string' ? body.model : 'deepseek-v4-flash'
  const useScenarioTool = requestCount === 1 && scenario !== 'text' && !hasToolResult && SCENARIO_TOOL[scenario] !== undefined
  const events = [{
    type: 'message_start',
    message: {
      id: `msg_wave7_stub_${String(requestCount)}`,
      type: 'message',
      role: 'assistant',
      model,
      content: [],
      stop_reason: null,
      stop_sequence: null,
      usage: { input_tokens: 10, output_tokens: 1 },
    },
  }]

  if (useScenarioTool) {
    const tool = SCENARIO_TOOL[scenario]
    const argumentsJson = JSON.stringify(tool.args)
    events.push(
      { type: 'content_block_start', index: 0, content_block: { type: 'tool_use', id: `toolu_wave7_stub_${String(requestCount)}`, name: tool.name, input: {} } },
      { type: 'content_block_delta', index: 0, delta: { type: 'input_json_delta', partial_json: argumentsJson } },
      { type: 'content_block_stop', index: 0 },
      { type: 'message_delta', delta: { stop_reason: 'tool_use', stop_sequence: null }, usage: { output_tokens: 5 } },
      { type: 'message_stop' },
    )
  } else {
    events.push(
      { type: 'content_block_start', index: 0, content_block: { type: 'text', text: '' } },
      { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'OK' } },
      { type: 'content_block_stop', index: 0 },
      { type: 'message_delta', delta: { stop_reason: 'end_turn', stop_sequence: null }, usage: { output_tokens: 2 } },
      { type: 'message_stop' },
    )
  }
  sendEvents(res, events)
})

server.listen(port, '127.0.0.1', () => {
  process.stdout.write(`llm stub listening on 127.0.0.1:${String(port)} scenario=${scenario}\n`)
})
