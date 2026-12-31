import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:legado_cross/services/agent_host/android_node_compat.dart';

void main() {
  test('flock 兼容层保留五项内置模块白名单及固定子进程契约', () {
    expect(androidNodeCompatInternalModules, hasLength(5));
    expect(androidNodeCompatModuleSource, contains("['--legado-lock-fd']"));
    expect(androidNodeCompatModuleSource, contains('shell: false'));
    expect(androidNodeCompatModuleSource, isNot(contains('process.env')));
  });

  test(
    'Node24 验证静态 ESM 导入、锁状态、超时及拒绝边界',
    () async {
      final root = await Directory.systemTemp.createTemp('legado flock test ');
      try {
        final preload = File('${root.path}/compat.cjs');
        await preload.writeAsString(androidNodeCompatModuleSource);
        final script = File('${root.path}/verify.cjs');
        await script.writeAsString(_nodeVerification);
        final result = await Process.run('node', [script.path, preload.path]);
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
        expect(result.stdout, contains('flock compatibility: passed'));
      } finally {
        await root.delete(recursive: true);
      }
    },
    skip: !_hasNode24() ? '需要 Node 24+ 执行生成的 CJS/ESM' : false,
  );
}

bool _hasNode24() {
  try {
    final result = Process.runSync('node', ['--version']);
    final major = int.tryParse(
      '${result.stdout}'.trim().split('.').first.substring(1),
    );
    return result.exitCode == 0 && major != null && major >= 24;
  } catch (_) {
    return false;
  }
}

const _nodeVerification = r'''
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { EventEmitter } = require('node:events');
const { spawnSync } = require('node:child_process');
const preload = process.argv[2];
const source = fs.readFileSync(preload, 'utf8');
const root = path.dirname(preload);
const fd = fs.openSync(path.join(root, 'lock'), 'w+');
const executable = '/data/app/~~install-token/package-token/lib/arm64/liblegado_node.so';

function fixture(mode = 'success', runtime = {}) {
  let hooks;
  let calls = 0;
  let killed = false;
  const module = { exports: {} };
  const sandbox = {
    module, __filename: preload, URL,
    process: { platform: 'android', execPath: executable, ...runtime },
    setTimeout: (fn) => setTimeout(fn, 15), clearTimeout,
    require(id) {
      if (id === 'node:module') return { registerHooks(value) { hooks = value; } };
      if (id === 'node:fs') return {
        fstatSync: fs.fstatSync,
        realpathSync: (value) => mode === 'symlink' ? '/other' : value,
        lstatSync: () => ({ isFile: () => true }),
      };
      if (id === 'node:child_process') return { spawn(file, args, options) {
        calls++;
        assert.equal(file, executable);
        assert.deepEqual(Array.from(args), ['--legado-lock-fd']);
        assert.deepEqual(Array.from(options.stdio), ['ignore', 'ignore', 'ignore', fd]);
        assert.equal(options.shell, false);
        assert.equal(JSON.stringify(options.env), JSON.stringify({ LD_LIBRARY_PATH: path.dirname(executable) }));
        if (mode === 'throw') throw new Error('spawn failed');
        const child = new EventEmitter();
        child.kill = (signal) => { assert.equal(signal, 'SIGKILL'); killed = true; };
        if (mode !== 'timeout') queueMicrotask(() => {
          if (mode === 'error') child.emit('error', new Error('spawn error'));
          else if (mode === 'signal') child.emit('exit', null, 'SIGTERM');
          else child.emit('exit', mode === 'busy' ? 1 : mode === 'failed' ? 2 : mode === 'unknown' ? 9 : 0, null);
        });
        return child;
      } };
      return require(id);
    },
  };
  vm.runInNewContext(source, sandbox, { filename: preload });
  return { api: module.exports, hooks, calls: () => calls, killed: () => killed };
}

(async () => {
  const good = fixture();
  const parent = pathToFileURL(path.join(root, 'node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/index.js')).href;
  const specifier = '@deepseek-ai/node-addon-system/flock';
  const fallback = Symbol('next resolve');
  const next = () => fallback;
  const resolved = good.hooks.resolve(specifier, { parentURL: parent }, next);
  assert.equal(resolved.url, 'legado:android-session-flock');
  const loaded = good.hooks.load(resolved.url, {}, () => { throw Error('unexpected fallback'); });
  assert.equal(loaded.format, 'module');
  assert.match(loaded.source, /export async function tryLockExclusive/);
  for (const badParent of [undefined, 'https://example.test' + new URL(parent).pathname,
    parent + '?x=1', parent + '#x', parent.replace('/lib/index.js', '/lib/other.js'),
    parent.replace('/node_modules/', '/not_node_modules/'), parent.replace('/lib/', '/%6cib/'),
    parent.replace('file:///', 'file://remote/')]) {
    assert.equal(good.hooks.resolve(specifier, { parentURL: badParent }, next), fallback);
  }
  for (const badSpecifier of [specifier + '/x', specifier + '?x', '@deepseek-ai/node-addon-system']) {
    assert.equal(good.hooks.resolve(badSpecifier, { parentURL: parent }, next), fallback);
  }
  assert.throws(() => good.hooks.resolve(resolved.url, { parentURL: parent }, next), { code: 'ERR_LEGADO_FLOCK_IMPORTER' });
  assert.equal(good.hooks.load('file:///other.js', {}, next), fallback);
  for (const value of [-1, 1.5, NaN, Infinity, 2 ** 31, '3', null, {}, undefined]) {
    await assert.rejects(good.api.tryLockExclusive(value), { code: 'ERR_INVALID_ARG_VALUE' });
  }
  const closed = fs.openSync(path.join(root, 'closed'), 'w+');
  fs.closeSync(closed);
  await assert.rejects(good.api.tryLockExclusive(closed), { code: 'EBADF' });
  assert.equal(good.calls(), 0);
  await good.api.tryLockExclusive(fd);
  assert.equal(good.calls(), 1);
  for (const [mode, code] of [['busy', 'EAGAIN'], ['failed', 'ERR_LEGADO_FLOCK_FAILED'],
    ['unknown', 'ERR_LEGADO_FLOCK_FAILED'], ['signal', 'ERR_LEGADO_FLOCK_FAILED'],
    ['error', 'ERR_LEGADO_FLOCK_FAILED'], ['throw', 'ERR_LEGADO_FLOCK_FAILED'],
    ['timeout', 'ERR_LEGADO_FLOCK_TIMEOUT'], ['symlink', 'ERR_LEGADO_FLOCK_RUNTIME']]) {
    const item = fixture(mode);
    await assert.rejects(item.api.tryLockExclusive(fd), { code });
    if (mode === 'timeout') assert.equal(item.killed(), true);
  }
  for (const runtime of [{ platform: 'linux' }, { execPath: '/usr/bin/node' },
    { execPath: '/tmp/liblegado_node.so' }, { execPath: executable.replace('/arm64/', '/arm64/../arm64/') }]) {
    const item = fixture('busy', runtime);
    await assert.rejects(item.api.tryLockExclusive(fd), { code: 'ERR_LEGADO_FLOCK_RUNTIME' });
    assert.equal(item.calls(), 0);
  }
  assert.throws(() => good.api.requireBuiltin('node:fs'), { code: 'ERR_LEGADO_UNSUPPORTED_INTERNAL_MODULE' });

  // Execute the actual Node24 hooks and the official-style static ESM import.
  const importer = path.join(root, 'node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/index.js');
  fs.mkdirSync(path.dirname(importer), { recursive: true });
  fs.writeFileSync(path.join(path.dirname(path.dirname(importer)), 'package.json'), '{"type":"module"}');
  fs.writeFileSync(importer, `import { tryLockExclusive } from '${specifier}';
    import assert from 'node:assert/strict';
    import { openSync, closeSync } from 'node:fs';
    assert.equal(typeof tryLockExclusive, 'function');
    await assert.rejects(tryLockExclusive(-1), { code: 'ERR_INVALID_ARG_VALUE' });
    const fd = openSync(new URL('./debug-lock', import.meta.url), 'w+');
    try {
      if (process.platform !== 'android') {
        await assert.rejects(tryLockExclusive(fd), { code: 'ERR_LEGADO_FLOCK_RUNTIME' });
      }
    } finally { closeSync(fd); }`);
  const actual = spawnSync(process.execPath, ['--require', preload, importer], { encoding: 'utf8', timeout: 10000 });
  assert.equal(actual.status, 0, actual.stderr);
  console.log('flock compatibility: passed');
})().finally(() => fs.closeSync(fd)).catch(error => { console.error(error); process.exitCode = 1; });
''';
