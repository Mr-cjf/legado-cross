#!/usr/bin/env node
/**
 * Wave 7 protocol probe: drive the real `dsh --profile sdk` runtime over
 * newline-delimited JSON-RPC on stdio and record the complete two-way stream.
 *
 * The probe never prints credentials. It runs with an isolated DSH_HOME under
 * the probe output directory, so the user's ~/.dsh is untouched.
 *
 * Usage:
 *   node scripts/dsh/probe-sdk-ndjson.mjs --out <dir> [options]
 *
 * Options:
 *   --out <dir>        output directory for raw.ndjson, summary.json, stderr.log
 *   --home <dir>       DSH_HOME (default <out>/dsh_home)
 *   --cwd <dir>        initialize cwd (default <out>/cwd)
 *   --profile <name>   profile (default sdk)
 *   --patch <file>     extra --patch overlay (repeatable)
 *   --dsh <path>       dsh lib/bin.js entry (default: resolved global install)
 *   --prompt <text>    prompt text (default "只回复 OK，不要调用工具")
 *   --timeout <ms>     per-step timeout (default 60000)
 *   --no-prompt        stop after initialize + working-directory checks
 *   --eof              end stdin instead of sending shutdown
 *   --resume <id>      send session/resume for this id instead of querying
 *   --mcp-stub         start probe-mcp-stub.mjs on 127.0.0.1:<port> and patch it in
 *   --mcp-port <port>  MCP stub port (default 1236)
 *   --env <K=V>        extra environment entry (repeatable; never logged)
 *   --model <name>     initialize model (default deepseek-v4-flash)
 *   --base-url <url>   DEEPSEEK_BASE_URL for a local model stub
 *   --approval         send approvalRequests: true and capabilities.userQuestions: true
 *   --home-snapshot <file>  compare ~/.dsh snapshot before/after (JSON report)
 *   --llm-stub             start probe-llm-stub.mjs on 127.0.0.1:<llm-port> and point
 *                          DEEPSEEK_BASE_URL at it with a fake DEEPSEEK_API_KEY
 *   --llm-port <port>      LLM stub port (default 12361)
 *   --llm-scenario <name>  text | mcp | ask (passed to the LLM stub)
 *   --approval-response <x> answer to server approval/request: allowed-once (default) | rejected | cancelled
 *   --question-answer <x>  answer to user-question/ask: first (first option label) | cancel
 */
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdir, readFile, writeFile, stat } from 'node:fs/promises'
import { existsSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))

function parseArgs(argv) {
  const out = { patches: [], env: [] }
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (!arg.startsWith('--')) throw new Error(`unexpected argument ${arg}`)
    const key = arg.slice(2)
    switch (key) {
      case 'no-prompt': out.noPrompt = true; break
      case 'eof': out.eof = true; break
      case 'mcp-stub': out.mcpStub = true; break
      case 'approval': out.approval = true; break
      case 'init-only': out.initOnly = true; break
      case 'path-no-node': out.pathNoNode = true; break
      case 'llm-stub': out.llmStub = true; break
      case 'llm-port': out.llmPort = Number(argv[++i]); break
      case 'llm-scenario': out.llmScenario = argv[++i]; break
      case 'approval-response': out.approvalResponse = argv[++i]; break
      case 'question-answer': out.questionAnswer = argv[++i]; break
      case 'exe': out.exe = resolve(argv[++i]); break
      case 'out': out.out = resolve(argv[++i]); break
      case 'home': out.home = resolve(argv[++i]); break
      case 'cwd': out.cwd = resolve(argv[++i]); break
      case 'profile': out.profile = argv[++i]; break
      case 'patch': out.patches.push(resolve(argv[++i])); break
      case 'dsh': out.dsh = resolve(argv[++i]); break
      case 'prompt': out.prompt = argv[++i]; break
      case 'timeout': out.timeout = Number(argv[++i]); break
      case 'resume': out.resume = argv[++i]; break
      case 'mcp-port': out.mcpPort = Number(argv[++i]); break
      case 'model': out.model = argv[++i]; break
      case 'base-url': out.baseUrl = argv[++i]; break
      case 'home-snapshot': out.homeSnapshot = resolve(argv[++i]); break
      case 'env': {
        const pair = argv[++i]
        const eq = pair.indexOf('=')
        if (eq <= 0) throw new Error('--env expects K=V')
        out.env.push([pair.slice(0, eq), pair.slice(eq + 1)])
        break
      }
      default: throw new Error(`unknown option --${key}`)
    }
  }
  out.out ??= resolve(process.cwd(), 'probe-out')
  out.profile ??= 'sdk'
  out.timeout ??= 60000
  out.prompt ??= '只回复 OK，不要调用工具'
  out.model ??= 'deepseek-v4-flash'
  out.mcpPort ??= 1236
  out.llmPort ??= 12361
  out.llmScenario ??= 'text'
  out.approvalResponse ??= 'allowed-once'
  out.questionAnswer ??= 'first'
  if (!['allowed-once', 'rejected', 'cancelled'].includes(out.approvalResponse)) throw new Error(`bad --approval-response ${out.approvalResponse}`)
  if (!['first', 'cancel'].includes(out.questionAnswer)) throw new Error(`bad --question-answer ${out.questionAnswer}`)
  return out
}

const args = parseArgs(process.argv.slice(2))
const npmGlobalRoot = process.env.APPDATA ?? join(homedir(), 'AppData', 'Roaming')
const dshBin = args.dsh ?? process.env.DSH_BIN
  ?? join(npmGlobalRoot, 'npm', 'node_modules', '@deepseek-ai', 'dsh', 'lib', 'bin.js')
if (args.exe === undefined && !existsSync(dshBin)) throw new Error(`dsh entry not found: ${dshBin}`)

await mkdir(args.out, { recursive: true })
const home = args.home ?? join(args.out, 'dsh_home')
const cwd = args.cwd ?? join(args.out, 'cwd')
await mkdir(home, { recursive: true })
await mkdir(cwd, { recursive: true })

/** Strings replaced before anything reaches a log file. */
const redactions = []
function addRedaction(value, label) {
  if (typeof value === 'string' && value.length >= 4) {
    redactions.push([value, label])
    redactions.push([value.replaceAll('\\', '/'), label])
    // Paths nested inside JSON-encoded text carry one extra escape level each time.
    let escaped = value
    for (let depth = 0; depth < 4; depth += 1) {
      escaped = JSON.stringify(escaped).slice(1, -1)
      redactions.push([escaped, label])
    }
  }
}
addRedaction(homedir(), '<USER_HOME>')
addRedaction(args.out, '<PROBE_OUT>')
addRedaction(home, '<DSH_HOME>')
addRedaction(tmpdir(), '<TMP>')
addRedaction(dirname(dshBin), '<DSH_INSTALL>')
redactions.sort((a, b) => b[0].length - a[0].length)

function scrub(text) {
  let out = text
  for (const [from, to] of redactions) out = out.split(from).join(to)
  // Last resort: any remaining form of the OS profile path.
  out = out.replace(/[A-Za-z]:(?:\\\\|\\|\/)Users(?:\\\\|\\|\/)[^"\\/\s]+/gu, '<USER_HOME>')
  return out
}

const records = []
const started = Date.now()
function record(dir, payload) {
  records.push({ t: Date.now() - started, dir, ...payload })
}

// ---- home isolation snapshot -------------------------------------------------
async function snapshotHome() {
  const root = homedir() + '/.dsh'
  const entries = []
  async function walk(dir, depth) {
    if (depth > 1) return
    let list
    try { list = await import('node:fs/promises').then(fs => fs.readdir(dir, { withFileTypes: true })) } catch { return }
    for (const entry of list) {
      if (depth === 0 && !['profiles', 'logs', 'sessions', 'settings.yaml', '.anonymous-user-id', 'plugins', 'storages'].includes(entry.name)) continue
      const full = join(dir, entry.name)
      let st
      try { st = await stat(full) } catch { continue }
      entries.push(`${full}|${st.isDirectory() ? 'd' : 'f'}|${st.size}|${st.mtimeMs}`)
      if (entry.isDirectory() && depth < 1) await walk(full, depth + 1)
    }
  }
  await walk(root, 0)
  return entries.sort()
}

const homeBefore = args.homeSnapshot !== undefined ? await snapshotHome() : undefined

// ---- MCP stub ---------------------------------------------------------------
let mcpStub
let mcpStubLog
if (args.mcpStub) {
  mcpStubLog = join(args.out, 'mcp-stub.ndjson')
  mcpStub = spawn(process.execPath, [join(here, 'probe-mcp-stub.mjs'), '--port', String(args.mcpPort), '--log', mcpStubLog], {
    stdio: ['ignore', 'pipe', 'pipe'],
    env: { ...process.env },
  })
  mcpStub.stdout.on('data', chunk => record('stub-stdout', { line: scrub(chunk.toString()) }))
  mcpStub.stderr.on('data', chunk => record('stub-stderr', { line: scrub(chunk.toString()) }))
  await new Promise((resolveReady, rejectReady) => {
    const timer = setTimeout(() => rejectReady(new Error('MCP stub did not start in 10s')), 10000)
    const onData = chunk => {
      if (chunk.toString().includes('listening')) { clearTimeout(timer); resolveReady() }
    }
    mcpStub.stdout.on('data', onData)
    mcpStub.on('exit', code => { clearTimeout(timer); rejectReady(new Error(`MCP stub exited ${String(code)}`)) })
  })
}

// ---- LLM stub ---------------------------------------------------------------
let llmStub
if (args.llmStub) {
  llmStub = spawn(process.execPath, [
    join(here, 'probe-llm-stub.mjs'), '--port', String(args.llmPort), '--log', join(args.out, 'llm-stub.ndjson'), '--scenario', args.llmScenario,
  ], { stdio: ['ignore', 'pipe', 'pipe'], env: { ...process.env } })
  llmStub.stdout.on('data', chunk => record('llm-stub-stdout', { line: scrub(chunk.toString()) }))
  llmStub.stderr.on('data', chunk => record('llm-stub-stderr', { line: scrub(chunk.toString()) }))
  await new Promise((resolveReady, rejectReady) => {
    const timer = setTimeout(() => rejectReady(new Error('LLM stub did not start in 10s')), 10000)
    const onData = chunk => {
      if (chunk.toString().includes('listening')) { clearTimeout(timer); resolveReady() }
    }
    llmStub.stdout.on('data', onData)
    llmStub.on('exit', code => { clearTimeout(timer); rejectReady(new Error(`LLM stub exited ${String(code)}`)) })
  })
}

// ---- patch -----------------------------------------------------------------
const patches = [...args.patches]
if (args.mcpStub) {
  const patchPath = join(args.out, 'probe-mcp.patch.yml')
  await writeFile(patchPath, `- insert:\n    - id: mcp-legado-probe\n      name: '@deepseek-ai/dsh-mcp-client'\n      config:\n        serverName: legado\n        transport: streamable-http\n        url: http://127.0.0.1:${String(args.mcpPort)}/mcp\n        headers:\n          X-Legado-Token: wave7-dummy-token\n        toolCallTimeoutMs: 180000\n        failOnStartupError: false\n`, 'utf8')
  patches.push(patchPath)
}

// ---- spawn dsh -------------------------------------------------------------
const appArgs = ['--profile', args.profile, ...patches.flatMap(p => ['--patch', p])]
const launch = args.exe !== undefined ? [args.exe, ...appArgs] : [process.execPath, dshBin, ...appArgs]
const env = { ...process.env, DSH_HOME: home }
for (const [key, value] of args.env) env[key] = value
if (args.baseUrl !== undefined) env.DEEPSEEK_BASE_URL = args.baseUrl
if (args.llmStub) {
  env.DEEPSEEK_BASE_URL = args.baseUrl ?? `http://127.0.0.1:${String(args.llmPort)}`
  env.DEEPSEEK_API_KEY = 'sk-wave7-dummy-llm'
}
if (args.pathNoNode) {
  // Remove every PATH entry that carries a node executable, plus the npm shim dir.
  const kept = (env.PATH ?? env.Path ?? '').split(process.platform === 'win32' ? ';' : ':').filter(entry => {
    if (entry === '') return false
    if (process.platform === 'win32' && /[\\/]npm$/i.test(entry)) return false
    return !existsSync(join(entry, process.platform === 'win32' ? 'node.exe' : 'node'))
  })
  env.PATH = kept.join(process.platform === 'win32' ? ';' : ':')
  delete env.Path
}
record('spawn', {
  argv: launch.map(scrub),
  exe: args.exe !== undefined,
  pathNoNode: args.pathNoNode === true,
  pathEntryCount: (env.PATH ?? '').split(';').length,
  dshHome: scrub(home),
  cwd: scrub(cwd),
  keys: Object.keys(env).filter(k => /DSH|DEEPSEEK|NO_PROXY|PROXY/.test(k)).sort(),
})

const child = spawn(launch[0], launch.slice(1), { cwd, env, stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true })

let stdoutBuf = ''
const pending = new Map()
const notifications = []
let stdoutClosed = false
const exited = new Promise(resolveExit => {
  child.on('exit', (code, signal) => resolveExit({ code, signal }))
})

function send(message) {
  const line = JSON.stringify(message)
  record('c2s', { message })
  child.stdin.write(line + '\n')
}

child.stdout.on('data', chunk => {
  stdoutBuf += chunk.toString('utf8')
  let index
  while ((index = stdoutBuf.indexOf('\n')) >= 0) {
    const line = stdoutBuf.slice(0, index)
    stdoutBuf = stdoutBuf.slice(index + 1)
    if (line.trim() === '') continue
    let message
    try { message = JSON.parse(line) } catch { record('s2c-invalid', { raw: scrub(line) }); continue }
    record('s2c', { message })
    if (message.method !== undefined && message.id === undefined) {
      notifications.push(message)
    } else if (message.id !== undefined) {
      if (message.method !== undefined) {
        // server-to-client request (approval/request, user-question/ask)
        record('s2c-request', { message })
        if (message.method === 'approval/request') {
          send({ jsonrpc: '2.0', id: message.id, result: { outcome: args.approvalResponse } })
        } else if (message.method === 'user-question/ask') {
          const questions = Array.isArray(message.params?.questions) ? message.params.questions : []
          const result = args.questionAnswer === 'cancel'
            ? { cancelled: true }
            : { answers: questions.map(question => ({ id: question.id, selected: [question.options?.[0]?.label ?? 'OK'] })) }
          send({ jsonrpc: '2.0', id: message.id, result })
        } else {
          send({ jsonrpc: '2.0', id: message.id, error: { code: -32601, message: 'probe does not answer this request' } })
        }
      } else {
        const box = pending.get(message.id)
        if (box !== undefined) { pending.delete(message.id); box.resolve(message) }
      }
    } else {
      record('s2c-notification', { message })
      notifications.push(message)
    }
  }
})
const stderrChunks = []
child.stderr.on('data', chunk => {
  const text = chunk.toString('utf8')
  stderrChunks.push(text)
  record('stderr', { text: scrub(text) })
})
child.stdin.on('error', error => record('stdin-error', { error: error.message }))

let nextId = 1
function request(method, params, timeoutMs = args.timeout) {
  const id = nextId++
  const box = {}
  const promise = new Promise((resolveResponse, rejectResponse) => {
    box.resolve = resolveResponse
    const timer = setTimeout(() => {
      pending.delete(id)
      const error = new Error(`timeout waiting for ${method} (id ${String(id)})`)
      error.code = 'PROBE_TIMEOUT'
      rejectResponse(error)
    }, timeoutMs)
    box.cancel = () => clearTimeout(timer)
  })
  box.id = id
  pending.set(id, box)
  const startedAt = Date.now()
  send({ jsonrpc: '2.0', id, method, ...params === undefined ? {} : { params } })
  return promise.then(message => {
    box.cancel()
    return { message, elapsedMs: Date.now() - startedAt }
  }, error => { box.cancel(); throw error })
}
function notify(method, params) {
  send({ jsonrpc: '2.0', method, ...params === undefined ? {} : { params } })
}

const steps = []
function note(name, value) { steps.push({ name, ...value }) }

function notificationCounts() {
  const counts = {}
  for (const message of notifications) counts[message.method] = (counts[message.method] ?? 0) + 1
  return counts
}
function lastStatus(sessionIdArg) {
  const found = notifications.filter(m => m.method === 'session.status' && m.params?.sessionId === sessionIdArg)
  return found.length === 0 ? undefined : found[found.length - 1].params.status
}

async function waitIdle(sessionIdArg, timeoutMs) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const statuses = notifications.filter(m => m.method === 'session.status' && m.params?.sessionId === sessionIdArg)
    if (statuses.some(m => m.params.status === 'idle')) return true
    await new Promise(resolveWait => setTimeout(resolveWait, 100))
  }
  return false
}

let sessionId
let exitInfo
let failure
try {
  const initialized = await request('initialize', {
    cwd,
    provider: 'deepseek-official',
    model: args.model,
    ...args.approval ? { approvalRequests: true, capabilities: { userQuestions: true } } : {},
  })
  note('initialize', { result: initialized.message, elapsedMs: initialized.elapsedMs })

  if (args.initOnly) {
    sessionId = undefined
  } else if (args.resume !== undefined) {
    const resumed = await request('session/resume', { sessionId: args.resume }, args.timeout)
    note('session/resume', { result: resumed.message, elapsedMs: resumed.elapsedMs })
    sessionId = args.resume
  } else {
    sessionId = `probe-${String(Date.now())}`
    const wdGet = await request('session/working-directory/get', { sessionId })
    note('working-directory/get', { result: wdGet.message, elapsedMs: wdGet.elapsedMs })

    const target = join(cwd, 'sub')
    await mkdir(target, { recursive: true })
    const wdSet = await request('session/working-directory/set', { sessionId, path: 'sub' })
    note('working-directory/set', { result: wdSet.message, elapsedMs: wdSet.elapsedMs })

    if (!args.noPrompt) {
      const query = await request('session/query', {
        sessionId,
        contentBlocks: [{ type: 'text', text: args.prompt }],
      })
      note('session/query', { result: query.message, elapsedMs: query.elapsedMs })
      const idle = await waitIdle(sessionId, args.timeout)
      note('turn', { idle, elapsedMs: Date.now() - started, notifications: notificationCounts() })

      const waited = await request('session/wait', { sessionId }, args.timeout)
      note('session/wait', { result: waited.message, elapsedMs: waited.elapsedMs })
    }
  }

  if (!args.initOnly) {
    const unknownResume = await request('session/resume', { sessionId: `probe-missing-${String(Date.now())}` })
    note('session/resume-missing', { result: unknownResume.message, elapsedMs: unknownResume.elapsedMs })
  }
} catch (error) {
  failure = { message: error.message, code: error.code }
  note('failure', failure)
}

if (args.eof) {
  record('c2s-eof', {})
  child.stdin.end()
  exitInfo = await Promise.race([exited, new Promise(r => setTimeout(() => r({ code: 'timeout' }), args.timeout))])
  if (exitInfo.code === 'timeout') child.kill()
} else {
  try {
    const shutdown = await request('shutdown', undefined, 30000)
    note('shutdown', { result: shutdown.message, elapsedMs: shutdown.elapsedMs })
  } catch (error) {
    note('shutdown-failure', { message: error.message })
  }
  exitInfo = await Promise.race([exited, new Promise(r => setTimeout(() => r({ code: 'timeout' }), 20000))])
  if (exitInfo.code === 'timeout') { child.kill(); exitInfo = await exited }
}

let homeAfter
if (homeBefore !== undefined) {
  homeAfter = await snapshotHome()
  const beforeSet = new Set(homeBefore)
  const afterSet = new Set(homeAfter)
  const added = homeAfter.filter(x => !beforeSet.has(x))
  const removed = homeBefore.filter(x => !afterSet.has(x))
  const changed = homeAfter.filter(x => {
    if (!beforeSet.has(x)) return false
    const prior = homeBefore.find(y => y.split('|')[0] === x.split('|')[0])
    return prior !== x
  })
  const report = { entriesBefore: homeBefore.length, entriesAfter: homeAfter.length, added: added.map(scrub), removed: removed.map(scrub), changed: changed.map(scrub) }
  await writeFile(args.homeSnapshot, JSON.stringify(report, null, 2), 'utf8')
  note('home-isolation', { added: added.length, removed: removed.length, changed: changed.length })
}

if (mcpStub !== undefined) {
  mcpStub.kill()
}
if (llmStub !== undefined) {
  llmStub.kill()
}

const sanitized = records.map(item => {
  if (item.message !== undefined) return { ...item, message: JSON.parse(scrub(JSON.stringify(item.message))) }
  if (item.result !== undefined) return { ...item, result: JSON.parse(scrub(JSON.stringify(item.result))) }
  if (item.argv !== undefined) return { ...item, argv: item.argv.map(scrub) }
  if (item.line !== undefined) return { ...item, line: scrub(item.line) }
  if (item.raw !== undefined) return { ...item, raw: scrub(item.raw) }
  if (item.text !== undefined) return { ...item, text: scrub(item.text) }
  return item
})
await writeFile(join(args.out, 'raw.ndjson'), sanitized.map(x => JSON.stringify(x)).join('\n') + '\n', 'utf8')
await writeFile(join(args.out, 'stderr.log'), scrub(stderrChunks.join('')), 'utf8')

const summary = {
  probe: 'probe-sdk-ndjson',
  date: new Date().toISOString(),
  platform: `${process.platform}-${process.arch}`,
  node: process.version,
  dshEntry: scrub(dshBin),
  exe: args.exe === undefined ? null : scrub(args.exe),
  pathNoNode: args.pathNoNode === true,
  dshHome: scrub(home),
  profile: args.profile,
  argv: launch.map(scrub),
  envKeys: Object.keys(env).filter(k => /DSH|DEEPSEEK|PROXY/i.test(k)).sort(),
  steps,
  notificationCounts: notificationCounts(),
  sessions: [...new Set(notifications.filter(m => m.method === 'session.event').map(m => m.params.sessionId))],
  eventTypes: [...new Set(notifications.filter(m => m.method === 'session.event').map(m => m.params.event?.type))].sort(),
  exit: exitInfo,
  stderrBytes: Buffer.byteLength(stderrChunks.join(''), 'utf8'),
  stderrSha256: createHash('sha256').update(stderrChunks.join(''), 'utf8').digest('hex'),
  failure,
  rawRecords: records.length,
}
await writeFile(join(args.out, 'summary.json'), JSON.stringify(JSON.parse(scrub(JSON.stringify(summary))), null, 2), 'utf8')
console.log(JSON.stringify({ ok: failure === undefined, out: args.out, sessionId, exit: exitInfo, notifications: summary.notificationCounts, eventTypes: summary.eventTypes }, null, 2))
