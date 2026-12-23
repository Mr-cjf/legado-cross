#!/usr/bin/env node
/**
 * mcp-smoke.mjs — legado MCP 服务取证脚本（无第三方依赖，Node 22+ 内置 fetch）
 *
 * 用法:
 *   node scripts/agent-smoke/mcp-smoke.mjs [--url http://127.0.0.1:1236/mcp]
 *        [--token <X-Legado-Token>] [--expect-tools <N>] [--timeout 8000]
 *
 * 序列（对应 client 2.2.0 行为）:
 *   1. POST server/discover  -> 200, JSON, 无 mcp-session-id, error.code=-32601
 *   2. POST initialize       -> 200, 记录 protocolVersion, 读取 mcp-session-id
 *   3. POST notifications/initialized -> 202 空体
 *   4. POST tools/list       -> 200, result.tools 为数组, 可选断言数量
 *   5. GET 同 URL (SSE)      -> 405
 * 每步打印 PASS/FAIL；任一 FAIL 立即以退出码 1 结束，全部 PASS 退出码 0。
 * 不自动 DELETE 会话（保留给服务端清理）。
 */

const DEFAULTS = {
  url: 'http://127.0.0.1:1236/mcp',
  token: undefined,
  expectTools: undefined,
  timeout: 8000,
};

const CLIENT_PROTOCOLS = ['2026-07-28', '2025-06-18'];

function parseArgs(argv) {
  const out = { ...DEFAULTS };
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) throw new Error(`参数 ${arg} 缺少值`);
      return argv[++i];
    };
    switch (arg) {
      case '--url':
        out.url = next();
        break;
      case '--token':
        out.token = next();
        break;
      case '--expect-tools': {
        const raw = next();
        if (!/^\d+$/.test(raw)) throw new Error(`--expect-tools 需要非负整数，得到: ${raw}`);
        out.expectTools = Number(raw);
        break;
      }
      case '--timeout': {
        const raw = next();
        if (!/^\d+$/.test(raw) || Number(raw) <= 0) throw new Error(`--timeout 需要正整数，得到: ${raw}`);
        out.timeout = Number(raw);
        break;
      }
      case '-h':
      case '--help':
        console.log(
          '用法: node mcp-smoke.mjs [--url URL] [--token TOKEN] [--expect-tools N] [--timeout MS]'
        );
        process.exit(0);
        break;
      default:
        throw new Error(`未知参数: ${arg}`);
    }
  }
  return out;
}

function baseHeaders(opts, extra = {}) {
  const headers = { Accept: 'application/json, text/event-stream', ...extra };
  if (opts.token) headers['X-Legado-Token'] = opts.token;
  return headers;
}

async function readBody(res) {
  const text = await res.text();
  let json = null;
  if (text.trim()) {
    try {
      json = JSON.parse(text);
    } catch {
      /* 非 JSON 体保留原文 */
    }
  }
  return { text, json };
}

function pass(step, detail) {
  console.log(`PASS  ${step}  ${detail}`);
}

function fail(step, detail) {
  console.log(`FAIL  ${step}  ${detail}`);
  process.exit(1);
}

async function main() {
  let opts;
  try {
    opts = parseArgs(process.argv.slice(2));
  } catch (e) {
    console.error(`参数错误: ${e.message}`);
    process.exit(1);
  }

  let sessionId = null;

  async function request(step, { method, headers, body }) {
    const started = Date.now();
    let res;
    try {
      res = await fetch(opts.url, {
        method,
        headers,
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: AbortSignal.timeout(opts.timeout),
      });
    } catch (e) {
      fail(step, `${method} 网络错误: ${e.name}: ${e.message}`);
    }
    const elapsed = Date.now() - started;
    let parsed;
    try {
      parsed = await readBody(res);
    } catch (e) {
      fail(step, `读取响应体失败 ${e.name}: ${e.message}`);
    }
    return { res, elapsed, ...parsed };
  }

  // 1. server/discover
  {
    const step = 'server/discover';
    const { res, elapsed, json, text } = await request(step, {
      method: 'POST',
      headers: baseHeaders(opts, { 'Content-Type': 'application/json' }),
      body: {
        jsonrpc: '2.0',
        id: 1,
        method: 'server/discover',
        params: { _meta: { progressToken: 'smoke-discover' } },
      },
    });
    const ct = res.headers.get('content-type') || '';
    if (res.status !== 200) fail(step, `HTTP ${res.status} 期望 200 (${elapsed}ms)`);
    if (!ct.includes('application/json')) fail(step, `content-type "${ct}" 未含 application/json`);

    const discoverSession = res.headers.get('mcp-session-id');
    if (discoverSession) fail(step, `不应有 mcp-session-id 头，得到 "${discoverSession}"`);
    if (!json) fail(step, `响应体非 JSON: ${text.slice(0, 200)}`);
    if (!json.error || json.error.code !== -32601)
      fail(step, `期望 error.code -32601，得到 ${JSON.stringify(json.error)}`);
    pass(step, `HTTP 200 json error.code=-32601 无 session 头 (${elapsed}ms)`);
  }

  // 2. initialize
  {
    const step = 'initialize';
    const { res, elapsed, json } = await request(step, {
      method: 'POST',
      headers: baseHeaders(opts, { 'Content-Type': 'application/json' }),
      body: {
        jsonrpc: '2.0',
        id: 2,
        method: 'initialize',
        params: {
          protocolVersion: CLIENT_PROTOCOLS[0],
          capabilities: {},
          clientInfo: { name: 'legado-mcp-smoke', version: '1.0.0' },
        },
      },
    });
    if (res.status !== 200) fail(step, `HTTP ${res.status} 期望 200 (${elapsed}ms)`);
    const pv = json?.result?.protocolVersion;
    if (json && json.result) {
      if (!pv) fail(step, `result 存在但缺少 protocolVersion (${elapsed}ms)`);
      if (!CLIENT_PROTOCOLS.includes(pv))
        fail(step, `protocolVersion "${pv}" 不在可接受集合 ${CLIENT_PROTOCOLS.join('/')} (${elapsed}ms)`);
    }
    sessionId = res.headers.get('mcp-session-id');
    pass(
      step,
      `HTTP 200 protocolVersion=${json?.result ? pv : '(无 result)'} session=${sessionId ?? '(无)'} (${elapsed}ms)`
    );
  }

  const sessionHeaders = () => (sessionId ? { 'Mcp-Session-Id': sessionId } : {});

  // 3. notifications/initialized
  {
    const step = 'notifications/initialized';
    const { res, elapsed, json, text } = await request(step, {
      method: 'POST',
      headers: baseHeaders(opts, { 'Content-Type': 'application/json', ...sessionHeaders() }),
      body: { jsonrpc: '2.0', method: 'notifications/initialized' },
    });
    if (res.status !== 202) fail(step, `HTTP ${res.status} 期望 202 (${elapsed}ms)`);
    if (text.length !== 0) fail(step, `响应体应为空，得到 ${text.length} 字节: ${text.slice(0, 200)} (${elapsed}ms)`);
    pass(step, `HTTP 202 空体 (${elapsed}ms)`);
  }

  // 4. tools/list
  {
    const step = 'tools/list';
    const { res, elapsed, json, text } = await request(step, {
      method: 'POST',
      headers: baseHeaders(opts, { 'Content-Type': 'application/json', ...sessionHeaders() }),
      body: { jsonrpc: '2.0', id: 3, method: 'tools/list', params: {} },
    });
    if (res.status !== 200) fail(step, `HTTP ${res.status} 期望 200 (${elapsed}ms)`);
    if (!json || !Array.isArray(json.result?.tools))
      fail(step, `result.tools 不是数组: ${text.slice(0, 200)} (${elapsed}ms)`);
    const tools = json.result.tools;
    const names = tools.map((t) => t?.name ?? '?');
    if (opts.expectTools !== undefined && tools.length !== opts.expectTools)
      fail(step, `工具数量 ${tools.length} 期望 ${opts.expectTools} (${elapsed}ms)`);
    pass(step, `HTTP 200 tools=${tools.length} [${names.join(',')}] (${elapsed}ms)`);
  }

  // 5. GET SSE
  {
    const step = 'GET SSE';
    const started = Date.now();
    let res;
    try {
      res = await fetch(opts.url, {
        method: 'GET',
        headers: baseHeaders(opts, { Accept: 'text/event-stream', ...sessionHeaders() }),
        signal: AbortSignal.timeout(opts.timeout),
      });
    } catch (e) {
      fail(step, `GET 网络错误: ${e.name}: ${e.message}`);
    }
    const elapsed = Date.now() - started;
    if (res.status === 405) {
      pass(step, `HTTP 405 符合预期 (${elapsed}ms)`);
    } else if (res.status === 204) {
      fail(step, `HTTP 204 不符合预期（应以 405 拒绝 SSE GET） (${elapsed}ms)`);
    } else {
      fail(step, `HTTP ${res.status} 期望 405 (${elapsed}ms)`);
    }
  }

  console.log('SMOKE PASSED');
  process.exit(0);
}

main().catch((e) => {
  console.log(`FAIL  unexpected  ${e?.stack || e}`);
  process.exit(1);
});
