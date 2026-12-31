#!/usr/bin/env node
// Generates/verifies apps/reader/assets/dsh/android-dsh-lock.json.
// Reads official npm metadata and package tarballs read-only; never executes
// package code or npm lifecycle scripts. No package source is stored here.

import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import { builtinModules } from 'node:module';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as C from './closure.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, '..', '..', '..');
const DEFAULT_OUT = path.join(REPO_ROOT, 'apps', 'reader', 'assets', 'dsh', 'android-dsh-lock.json');
const TEMP_ROOT = path.join(os.tmpdir(), 'opencode');
const PROBE_DIR = path.join(TEMP_ROOT, 'dsh-probe-20261224-a7f3');
const DEFAULT_PROBE_LOCKFILE = path.join(PROBE_DIR, 'install', 'package-lock.json');
const DEFAULT_PROBE_CACHE = path.join(PROBE_DIR, 'isolated', 'npm-cache', '_cacache');
const DEFAULT_REFERENCE_DIR = path.join(PROBE_DIR, 'nonative', 'install', 'node_modules');
const REGISTRY = 'https://registry.npmjs.org';
const MAX_TARBALL_BYTES = 64 * 1024 * 1024;
const MAX_TAR_BYTES = 256 * 1024 * 1024;
const CONCURRENCY = 6;
const SEMVER_RE = /^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$/;
const NAME_RE = /^(?:[a-z0-9][a-z0-9._-]*|@[a-z0-9][a-z0-9._-]*\/[a-z0-9][a-z0-9._-]*)$/;
const BUILTINS = new Set(builtinModules);

class UsageError extends Error {}

function parseArgs(argv) {
  const opts = {
    lockfile: null,
    npmCache: null,
    installDir: null,
    referenceDir: null,
    out: DEFAULT_OUT,
    check: false,
    report: null,
    allowDownload: true,
    skipRc4Check: false,
    help: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const take = () => {
      if (i + 1 >= argv.length) throw new UsageError(`missing value for ${a}`);
      return argv[++i];
    };
    if (a === '--lockfile') opts.lockfile = path.resolve(take());
    else if (a === '--npm-cache') opts.npmCache = path.resolve(take());
    else if (a === '--install-dir') opts.installDir = path.resolve(take());
    else if (a === '--reference-dir') opts.referenceDir = path.resolve(take());
    else if (a === '--out') opts.out = path.resolve(take());
    else if (a === '--report') opts.report = path.resolve(take());
    else if (a === '--check') opts.check = true;
    else if (a === '--offline') opts.allowDownload = false;
    else if (a === '--skip-rc4-check') opts.skipRc4Check = true;
    else if (a === '--help' || a === '-h') opts.help = true;
    else throw new UsageError(`unknown argument: ${a}`);
  }
  return opts;
}

function usage() {
  return `Usage: node scripts/dsh/android_js/generate.mjs [options]

Generates (default) or verifies (--check) the Android pure-JS dependency lock.
Never executes npm install scripts or package code; tarballs are only hashed
and scanned in memory.

Options:
  --lockfile <path>   npm v3 package-lock.json (default: read-only probe lock if present,
                      otherwise a fresh lock is created in an isolated temp dir with
                      npm install --ignore-scripts --package-lock-only)
  --npm-cache <path>  npm cache root or _cacache directory for cached tarballs
  --install-dir <dir> probe install dir (optional; metadata fallback only)
  --reference-dir <dir> nonative probe node_modules to cross-check (default: read-only
                      probe dir if present; explicit path must exist)
  --out <path>        output lock path (default: ${DEFAULT_OUT})
  --check             verify existing lock matches regenerated content (no write)
  --report <path>     write detailed JSON audit report
  --offline           never download tarballs; require cache hits
  --skip-rc4-check    skip the 0.3.0-rc.4 entry/dependency compatibility check
`;
}

function stableStringify(value) {
  if (Array.isArray(value)) return `[${value.map(stableStringify).join(',')}]`;
  if (value && typeof value === 'object') {
    return `{${Object.keys(value).sort().map((k) => `${JSON.stringify(k)}:${stableStringify(value[k])}`).join(',')}}`;
  }
  return JSON.stringify(value);
}

function deepEqual(a, b) {
  return stableStringify(a) === stableStringify(b);
}

function sha512Base64(buf) {
  return `sha512-${crypto.createHash('sha512').update(buf).digest('base64')}`;
}

function assertCanonicalSha512(integrity, label) {
  if (typeof integrity !== 'string' || !/^sha512-[A-Za-z0-9+/]+={0,2}$/.test(integrity)) {
    throw new Error(`${label}: integrity is not a canonical sha512 SRI string: ${JSON.stringify(integrity)}`);
  }
  const raw = Buffer.from(integrity.slice('sha512-'.length), 'base64');
  if (raw.length !== 64 || `sha512-${raw.toString('base64')}` !== integrity) {
    throw new Error(`${label}: integrity is not canonical sha512: ${integrity}`);
  }
  return raw.toString('hex');
}

function canonicalUri(name, version) {
  const unscoped = name.startsWith('@') ? name.slice(name.indexOf('/') + 1) : name;
  return `${REGISTRY}/${name}/-/${unscoped}-${version}.tgz`;
}

function packageBase(specifier) {
  if (specifier.startsWith('@')) {
    const parts = specifier.split('/');
    return parts.length >= 2 ? `${parts[0]}/${parts[1]}` : specifier;
  }
  return specifier.split('/')[0];
}

function sortObject(obj) {
  const out = {};
  for (const key of Object.keys(obj).sort()) out[key] = obj[key];
  return out;
}

const DECLARED_DEPENDENCY_FIELDS = ['dependencies', 'optionalDependencies', 'peerDependencies'];

function readDeclaredTable(raw, field, label) {
  if (raw === undefined || raw === null) return {};
  if (typeof raw !== 'object' || Array.isArray(raw)) {
    throw new Error(`${label}: ${field} must be an object`);
  }
  const out = {};
  for (const [name, spec] of Object.entries(raw)) {
    if (!NAME_RE.test(name)) throw new Error(`${label}: ${field} has invalid package name ${JSON.stringify(name)}`);
    if (typeof spec !== 'string' || spec.length === 0) {
      throw new Error(`${label}: ${field}.${name} must be a non-empty string`);
    }
    out[name] = spec;
  }
  return sortObject(out);
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function fetchWithRetry(url, { as = 'json', retries = 2, timeoutMs = 30000, maxBytes = MAX_TARBALL_BYTES } = {}) {
  let lastErr;
  for (let attempt = 0; attempt <= retries; attempt++) {
    try {
      const res = await fetch(url, {
        signal: AbortSignal.timeout(timeoutMs),
        headers: {
          accept: as === 'json' ? 'application/json' : '*/*',
          'user-agent': 'legado-android-dsh-lock-generator/1',
        },
      });
      if (!res.ok) {
        const err = new Error(`HTTP ${res.status} ${res.statusText} for ${url}`);
        err.status = res.status;
        if (res.status >= 400 && res.status < 500 && res.status !== 429) throw err;
        lastErr = err;
      } else if (as === 'json') {
        return await res.json();
      } else {
        const declared = Number(res.headers.get('content-length') || '0');
        if (declared > maxBytes) throw new Error(`response too large (${declared} bytes) for ${url}`);
        const buf = Buffer.from(await res.arrayBuffer());
        if (buf.length > maxBytes) throw new Error(`response too large (${buf.length} bytes) for ${url}`);
        return buf;
      }
    } catch (err) {
      lastErr = err;
      if (err.status >= 400 && err.status < 500 && err.status !== 429) throw err;
    }
    if (attempt < retries) await sleep(500 * (attempt + 1));
  }
  throw lastErr;
}

async function fetchOfficialMetadata(version) {
  const url = `${REGISTRY}/${C.MAIN_PACKAGE}/${version}`;
  const m = await fetchWithRetry(url);
  if (!m || m.name !== C.MAIN_PACKAGE || m.version !== version) {
    throw new Error(`official metadata mismatch for ${C.MAIN_PACKAGE}@${version}: got ${m && m.name}@${m && m.version}`);
  }
  const entry = m.bin && typeof m.bin === 'object' ? m.bin.dsh : undefined;
  if (entry !== C.ENTRY) {
    throw new Error(`official entry mismatch for ${version}: bin=${JSON.stringify(m.bin)}, expected dsh -> ${C.ENTRY}`);
  }
  if (!m.bin || Object.keys(m.bin).length !== 1) {
    throw new Error(`official bin for ${version} must be exactly {"dsh":${JSON.stringify(C.ENTRY)}}: ${JSON.stringify(m.bin)}`);
  }
  if (m.license !== 'MIT') throw new Error(`official license for ${version} is ${JSON.stringify(m.license)}, expected MIT`);
  const integrity = m.dist && m.dist.integrity;
  assertCanonicalSha512(integrity, `${C.MAIN_PACKAGE}@${version}`);
  const unpackedBytes = m.dist && m.dist.unpackedSize;
  if (!Number.isSafeInteger(unpackedBytes) || unpackedBytes <= 0) {
    throw new Error(`official unpackedSize missing/invalid for ${version}: ${JSON.stringify(unpackedBytes)}`);
  }
  const tarball = m.dist && m.dist.tarball;
  if (tarball !== canonicalUri(C.MAIN_PACKAGE, version)) {
    throw new Error(`official tarball mismatch for ${version}: ${tarball}`);
  }
  const dependencies = m.dependencies || {};
  const optionalDependencies = m.optionalDependencies || {};
  for (const [k, v] of [...Object.entries(dependencies), ...Object.entries(optionalDependencies)]) {
    if (typeof v !== 'string' || !v) throw new Error(`invalid dependency range ${k}=${JSON.stringify(v)} in ${version}`);
  }
  return {
    name: m.name,
    version: m.version,
    entry,
    license: m.license,
    engines: m.engines || null,
    dependencies,
    optionalDependencies,
    integrity,
    unpackedBytes,
    tarball,
    scripts: m.scripts || null,
  };
}

function verifyRc4Compatibility(rc3, rc4) {
  if (rc4.entry !== rc3.entry) throw new Error(`rc.4 entry ${rc4.entry} != rc.3 entry ${rc3.entry}`);
  if (!deepEqual(rc4.optionalDependencies, rc3.optionalDependencies)) {
    throw new Error(`rc.4 optionalDependencies differ from rc.3`);
  }
  if (!deepEqual(rc4.engines, rc3.engines)) {
    throw new Error(`rc.4 engines ${JSON.stringify(rc4.engines)} != rc.3 engines ${JSON.stringify(rc3.engines)}`);
  }
  const k3 = Object.keys(rc3.dependencies).sort();
  const k4 = Object.keys(rc4.dependencies).sort();
  if (!deepEqual(k3, k4)) throw new Error('rc.4 dependency key set differs from rc.3');
  let bumped = 0;
  for (const name of k3) {
    const v3 = rc3.dependencies[name];
    const v4 = rc4.dependencies[name];
    const pinnedSelf = name.startsWith('@deepseek-ai/dsh-') && v3 === rc3.version;
    const expected = pinnedSelf ? rc4.version : v3;
    if (v4 !== expected) {
      throw new Error(`rc.4 dependency ${name}@${v4} incompatible with rc.3 ${v3} (expected ${expected})`);
    }
    if (pinnedSelf) bumped++;
  }
  return {
    version: rc4.version,
    entry: rc4.entry,
    dependencies: k4.length,
    optionalDependencies: Object.keys(rc4.optionalDependencies).length,
    bumpedInternalPins: bumped,
    engines: rc4.engines,
    integrity: rc4.integrity,
    unpackedBytes: rc4.unpackedBytes,
  };
}

function readLockfile(file) {
  const raw = fs.readFileSync(file, 'utf8');
  const lock = JSON.parse(raw);
  if (lock.lockfileVersion !== 3) {
    throw new Error(`${file}: package-lock.json must be lockfileVersion 3, got ${lock.lockfileVersion}`);
  }
  if (!lock.packages || typeof lock.packages !== 'object') {
    throw new Error(`${file}: package-lock.json has no packages map`);
  }
  return lock;
}

function createTempLockfile() {
  fs.mkdirSync(TEMP_ROOT, { recursive: true });
  const dir = fs.mkdtempSync(path.join(TEMP_ROOT, 'dsh-android-js-'));
  const isolated = path.join(dir, 'isolated');
  const home = path.join(isolated, 'home');
  const appdata = path.join(isolated, 'appdata');
  const localappdata = path.join(isolated, 'localappdata');
  const xdgConfig = path.join(isolated, 'xdg-config');
  const xdgCache = path.join(isolated, 'xdg-cache');
  const npmCache = path.join(isolated, 'npm-cache');
  const npmrc = path.join(isolated, 'npmrc');
  const globalrc = path.join(isolated, 'global-npmrc');
  const prefix = path.join(isolated, 'npm-prefix');
  for (const d of [home, appdata, localappdata, xdgConfig, xdgCache, npmCache, prefix]) fs.mkdirSync(d, { recursive: true });
  fs.writeFileSync(npmrc, '');
  fs.writeFileSync(globalrc, '');
  const pkgDir = path.join(dir, 'install');
  fs.mkdirSync(pkgDir, { recursive: true });
  fs.writeFileSync(path.join(pkgDir, 'package.json'), JSON.stringify({
    name: 'dsh-android-js-lock-temp',
    private: true,
    dependencies: { [C.MAIN_PACKAGE]: C.BASELINE_VERSION },
  }, null, 2));
  const env = {
    ...process.env,
    HOME: home,
    USERPROFILE: home,
    APPDATA: appdata,
    LOCALAPPDATA: localappdata,
    XDG_CONFIG_HOME: xdgConfig,
    XDG_CACHE_HOME: xdgCache,
    npm_config_userconfig: npmrc,
    npm_config_globalconfig: globalrc,
    npm_config_cache: npmCache,
    npm_config_prefix: prefix,
    npm_config_registry: `${REGISTRY}/`,
    npm_config_ignore_scripts: 'true',
    npm_config_audit: 'false',
    npm_config_fund: 'false',
    npm_config_update_notifier: 'false',
    npm_config_loglevel: 'error',
  };
  const npmBin = process.platform === 'win32' ? 'npm.cmd' : 'npm';
  const args = [
    'install',
    '--ignore-scripts',
    '--package-lock-only',
    '--no-audit',
    '--no-fund',
    '--registry',
    `${REGISTRY}/`,
  ];
  const res = spawnSync(npmBin, args, {
    cwd: pkgDir,
    env,
    encoding: 'utf8',
    timeout: 180000,
    maxBuffer: 16 * 1024 * 1024,
    shell: false,
  });
  if (res.error) throw new Error(`failed to spawn npm for temp lockfile: ${res.error.message}`);
  if (res.status !== 0) {
    throw new Error(`npm temp lockfile failed (status ${res.status}):\n${res.stderr || ''}\n${res.stdout || ''}`);
  }
  const lockfile = path.join(pkgDir, 'package-lock.json');
  const lock = readLockfile(lockfile);
  return {
    lock,
    lockfile,
    npmCache: path.join(npmCache, '_cacache'),
    tempDir: dir,
    created: true,
  };
}

function resolveInputs(opts) {
  let lockfile = opts.lockfile;
  let createdTemp = false;
  let tempDir = null;
  if (!lockfile) {
    if (fs.existsSync(DEFAULT_PROBE_LOCKFILE)) lockfile = DEFAULT_PROBE_LOCKFILE;
    else if (process.env.DSH_ANDROID_JS_LOCKFILE && fs.existsSync(process.env.DSH_ANDROID_JS_LOCKFILE)) {
      lockfile = path.resolve(process.env.DSH_ANDROID_JS_LOCKFILE);
    }
  }
  let lock;
  let npmCache = opts.npmCache;
  if (lockfile && fs.existsSync(lockfile)) {
    lock = readLockfile(lockfile);
  } else if (lockfile) {
    throw new Error(`lockfile not found: ${lockfile}`);
  } else {
    const temp = createTempLockfile();
    lock = temp.lock;
    lockfile = temp.lockfile;
    npmCache = npmCache || temp.npmCache;
    createdTemp = true;
    tempDir = temp.tempDir;
  }
  if (!npmCache) {
    const probeCache = DEFAULT_PROBE_CACHE;
    if (fs.existsSync(probeCache)) npmCache = probeCache;
  }
  if (!npmCache) {
    throw new UsageError('no npm cache found; pass --npm-cache <_cacache> (or use --allow-download via default, but cache path is still required for layout)');
  }
  if (!fs.existsSync(npmCache)) throw new Error(`npm cache directory not found: ${npmCache}`);
  if (fs.existsSync(path.join(npmCache, '_cacache', 'content-v2'))) {
    npmCache = path.join(npmCache, '_cacache');
  }
  return { lock, lockfile, npmCache, createdTemp, tempDir };
}

function parseLockPathPackageName(lockPath) {
  const marker = 'node_modules/';
  let idx = lockPath.lastIndexOf(`/${marker}`);
  if (idx === -1 && lockPath.startsWith(marker)) idx = 0;
  else if (idx !== -1) idx += 1;
  if (idx === -1) return null;
  const rest = lockPath.slice(idx + marker.length);
  if (!rest || rest.includes('/node_modules/')) return null;
  if (rest.startsWith('@')) {
    const parts = rest.split('/');
    if (parts.length !== 2) return null;
  } else if (rest.includes('/')) {
    return null;
  }
  return rest;
}

function findEntryForSelected(lock, name) {
  const mainPath = `node_modules/${C.MAIN_PACKAGE}`;
  const candidates = [];
  for (const [p, entry] of Object.entries(lock.packages)) {
    if (p === '' || p === mainPath) continue;
    if (!p.startsWith('node_modules/')) continue;
    if (parseLockPathPackageName(p) !== name) continue;
    candidates.push({ path: p, entry });
  }
  if (candidates.length === 0) throw new Error(`selected package ${name} not found in package-lock.json`);
  if (candidates.length === 1) return candidates[0];
  const top = candidates.find((c) => c.path === `node_modules/${name}`);
  if (top) return top;
  throw new Error(`selected package ${name} has multiple nested lock entries: ${candidates.map((c) => c.path).join(', ')}`);
}

function validateSelectedEntry(found, name) {
  const { path: lockPath, entry } = found;
  if (!NAME_RE.test(name)) throw new Error(`${lockPath}: invalid package name ${name}`);
  if (entry.link) throw new Error(`${lockPath}: link entries are forbidden`);
  if (entry.dev) throw new Error(`${lockPath}: dev dependency entry is forbidden`);
  if (entry.inBundle) throw new Error(`${lockPath}: inBundle entry is forbidden`);
  if (entry.hasInstallScript) throw new Error(`${lockPath}: hasInstallScript is forbidden (npm host install scripts are not allowed)`);
  if (entry.name && entry.name !== name) throw new Error(`${lockPath}: entry.name ${entry.name} != ${name} (aliases are not supported)`);
  if (typeof entry.version !== 'string' || !SEMVER_RE.test(entry.version)) {
    throw new Error(`${lockPath}: invalid version ${JSON.stringify(entry.version)}`);
  }
  const uri = canonicalUri(name, entry.version);
  if (entry.resolved !== uri) {
    throw new Error(`${lockPath}: resolved ${JSON.stringify(entry.resolved)} != canonical ${uri}`);
  }
  assertCanonicalSha512(entry.integrity, `${lockPath}`);
  if (typeof entry.license !== 'string' || !C.ALLOWED_LICENSES.has(entry.license)) {
    throw new Error(`${lockPath}: license ${JSON.stringify(entry.license)} is not in permissive allowlist`);
  }
  if (entry.bundled || entry.bundleDependencies || entry.bundledDependencies) {
    throw new Error(`${lockPath}: bundled dependencies are forbidden`);
  }
  return {
    path: lockPath,
    name,
    version: entry.version,
    uri,
    integrity: entry.integrity,
    license: entry.license,
    lockEntry: entry,
  };
}

function validateMainLockEntry(lock, official) {
  const mainPath = `node_modules/${C.MAIN_PACKAGE}`;
  const entry = lock.packages[mainPath];
  if (!entry) throw new Error(`package-lock.json missing main package entry ${mainPath}`);
  if (entry.version !== official.version) {
    throw new Error(`${mainPath}: lock version ${entry.version} != official ${official.version}`);
  }
  if (entry.integrity !== official.integrity) {
    throw new Error(`${mainPath}: lock integrity differs from official registry integrity`);
  }
  if (entry.resolved !== official.tarball) throw new Error(`${mainPath}: lock resolved differs from official tarball`);
  if (!deepEqual(entry.dependencies || {}, official.dependencies)) {
    throw new Error(`${mainPath}: lock dependencies differ from official metadata`);
  }
  if (!deepEqual(entry.optionalDependencies || {}, official.optionalDependencies)) {
    throw new Error(`${mainPath}: lock optionalDependencies differ from official metadata`);
  }
  if (entry.hasInstallScript || entry.link) throw new Error(`${mainPath}: forbidden link/hasInstallScript`);
  return entry;
}

async function mapLimit(items, limit, fn) {
  const results = new Array(items.length);
  let next = 0;
  let failure = null;
  async function worker() {
    while (true) {
      if (failure) return;
      const i = next++;
      if (i >= items.length) return;
      try {
        results[i] = await fn(items[i], i);
      } catch (err) {
        failure = failure || err;
        return;
      }
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, () => worker()));
  if (failure) throw failure;
  return results;
}

async function getTarball({ npmCache, pkg, allowDownload }) {
  const hex = assertCanonicalSha512(pkg.integrity, pkg.path);
  const cachePath = path.join(npmCache, 'content-v2', 'sha512', hex.slice(0, 2), hex.slice(2, 4), hex.slice(4));
  if (fs.existsSync(cachePath)) {
    const buf = fs.readFileSync(cachePath);
    const actual = sha512Base64(buf);
    if (actual !== pkg.integrity) {
      throw new Error(`${pkg.name}@${pkg.version}: cached tarball sha512 mismatch (${actual} != ${pkg.integrity})`);
    }
    return { buf, source: 'cache', cachePath, bytes: buf.length };
  }
  if (!allowDownload) {
    throw new Error(`${pkg.name}@${pkg.version}: tarball not in cache (${cachePath}) and downloads are disabled`);
  }
  const buf = await fetchWithRetry(pkg.uri, { as: 'buffer', retries: 2, timeoutMs: 60000, maxBytes: MAX_TARBALL_BYTES });
  const actual = sha512Base64(buf);
  if (actual !== pkg.integrity) {
    throw new Error(`${pkg.name}@${pkg.version}: downloaded tarball sha512 mismatch (${actual} != ${pkg.integrity})`);
  }
  return { buf, source: 'download', bytes: buf.length };
}

function parseTarGz(buf, label) {
  let tar;
  try {
    tar = zlib.gunzipSync(buf, { maxOutputLength: MAX_TAR_BYTES });
  } catch (err) {
    throw new Error(`${label}: failed to gunzip tarball: ${err.message}`);
  }
  const entries = [];
  let offset = 0;
  let longName = null;
  while (offset + 512 <= tar.length) {
    const header = tar.subarray(offset, offset + 512);
    let allZero = true;
    for (let i = 0; i < 512; i++) if (header[i] !== 0) { allZero = false; break; }
    if (allZero) break;
    const cstr = (start, end) => {
      const s = header.subarray(start, end);
      const z = s.indexOf(0);
      return s.subarray(0, z === -1 ? s.length : z).toString('utf8');
    };
    const nameRaw = cstr(0, 100);
    const prefix = cstr(345, 500);
    let name = prefix ? `${prefix}/${nameRaw}` : nameRaw;
    const sizeText = cstr(124, 136).trim();
    const size = parseInt(sizeText || '0', 8);
    if (!Number.isSafeInteger(size) || size < 0) throw new Error(`${label}: invalid tar entry size for ${name}`);
    const modeText = cstr(100, 108).trim();
    const mode = parseInt(modeText || '0', 8);
    const type = String.fromCharCode(header[156] || 48);
    const dataStart = offset + 512;
    if (dataStart + size > tar.length) throw new Error(`${label}: truncated tar entry ${name}`);
    const data = tar.subarray(dataStart, dataStart + size);
    offset = dataStart + Math.ceil(size / 512) * 512;
    if (type === 'L') {
      longName = data.toString('utf8').replace(/\0+$/, '');
      continue;
    }
    if (longName !== null) {
      name = longName;
      longName = null;
    }
    if (type === 'x' || type === 'g' || type === 'K') continue;
    entries.push({ name, size, mode, type, data });
  }
  if (entries.length === 0) throw new Error(`${label}: tarball has no entries`);
  return entries;
}

function isBinaryMagic(data) {
  const hex = data.subarray(0, 8).toString('hex');
  if (hex.startsWith('7f454c46')) return 'ELF';
  if (hex.startsWith('4d5a')) return 'PE/MZ';
  if (hex.startsWith('0061736d')) return 'WebAssembly';
  if (['feedface', 'cefaedfe', 'feedfacf', 'cffaedfe', 'cafebabe'].some((m) => hex.startsWith(m))) return 'Mach-O/Java';
  if (hex.startsWith('213c617263683e0a')) return 'ar archive';
  if (hex.startsWith('504b0304')) return 'ZIP';
  return null;
}

function extractSpecifiers(source) {
  const found = [];
  const specRe = /^[A-Za-z0-9@._/~:+?#-]+$/;
  const patterns = [
    /\brequire\s*\(\s*(['"])([^'"\n]+)\1\s*\)/g,
    /\bcreateRequire\s*\([^)]*\)\s*\(\s*(['"])([^'"\n]+)\1\s*\)/g,
    /\bfrom\s*(['"])([^'"\n]+)\1/g,
    /\bimport\s*\(\s*(['"])([^'"\n]+)\1\s*\)/g,
    /\bimport\s*(['"])([^'"\n]+)\1/g,
  ];
  for (const re of patterns) {
    let m;
    while ((m = re.exec(source)) !== null) {
      const spec = m[2];
      // Minified code can contain the word "from" followed by a quote; only
      // keep token-shaped module specifiers.
      if (spec.length > 0 && spec.length <= 256 && specRe.test(spec)) found.push(spec);
    }
  }
  return found;
}

function scanTarball(buf, pkg, selectedSet) {
  const label = `${pkg.name}@${pkg.version}`;
  const entries = parseTarGz(buf, label);
  let pkgJson = null;
  let files = 0;
  let bytes = 0;
  let packageJsonCount = 0;
  const licenseFiles = [];
  const refs = new Map();
  let binEntries = [];
  let scripts = {};
  let osField = null;
  let cpuField = null;
  let engines = null;

  for (const ent of entries) {
    if (!ent.name || ent.name.startsWith('/')) throw new Error(`${label}: absolute/empty tar path ${ent.name}`);
    const parts = ent.name.split('/');
    if (parts.some((s) => s === '..' || s === '.')) throw new Error(`${label}: unsafe tar path ${ent.name}`);
    if (ent.type === '5') {
      if (ent.name !== 'package' && !ent.name.startsWith('package/')) {
        throw new Error(`${label}: directory outside package/: ${ent.name}`);
      }
      continue;
    }
    if (!ent.name.startsWith('package/')) throw new Error(`${label}: tar entry outside package/: ${ent.name}`);
    const rel = ent.name.slice('package/'.length);
    if (ent.type !== '0' && ent.type !== '\0') {
      throw new Error(`${label}: forbidden tar entry type ${JSON.stringify(ent.type)} (links/devices are not allowed): ${ent.name}`);
    }
    if (!rel) throw new Error(`${label}: invalid regular file entry ${ent.name}`);
    if (C.FORBIDDEN_FILE_PATTERN.test(rel)) {
      throw new Error(`${label}: forbidden native/binary file name in tarball: ${rel}`);
    }
    const magic = isBinaryMagic(ent.data);
    if (magic) throw new Error(`${label}: binary ${magic} content in tarball: ${rel}`);
    if ((ent.mode & 0o111) !== 0) {
      const head = ent.data.subarray(0, 2).toString('latin1');
      if (head !== '#!') throw new Error(`${label}: executable file without shebang: ${rel} (mode ${ent.mode.toString(8)})`);
    }
    files++;
    bytes += ent.size;
    if (rel === 'package.json') {
      packageJsonCount++;
      try {
        pkgJson = JSON.parse(ent.data.toString('utf8'));
      } catch (err) {
        throw new Error(`${label}: invalid package.json: ${err.message}`);
      }
      continue;
    }
    const base = path.posix.basename(rel);
    if (/^(?:licen[cs]e|copying|notice)(?:\.|$)/i.test(base)) {
      const text = ent.data.toString('utf8');
      if (C.FORBIDDEN_LICENSE_PATTERN.test(text)) {
        throw new Error(`${label}: copyleft license text marker found in ${rel}`);
      }
      licenseFiles.push(rel);
    }
    if (/\.(?:js|mjs|cjs)$/i.test(rel)) {
      const source = ent.data.toString('utf8');
      for (const spec of extractSpecifiers(source)) {
        if (!refs.has(spec)) refs.set(spec, new Set());
        refs.get(spec).add(rel);
      }
    }
  }

  if (packageJsonCount !== 1 || !pkgJson) throw new Error(`${label}: expected exactly one package/package.json, got ${packageJsonCount}`);
  if (pkgJson.name !== pkg.name) throw new Error(`${label}: package.json name ${pkgJson.name} != ${pkg.name}`);
  if (pkgJson.version !== pkg.version) throw new Error(`${label}: package.json version ${pkgJson.version} != ${pkg.version}`);
  const license = typeof pkgJson.license === 'string'
    ? pkgJson.license
    : (pkgJson.license && typeof pkgJson.license.type === 'string' ? pkgJson.license.type : null);
  if (!license) throw new Error(`${label}: package.json has no license field`);
  if (license !== pkg.license) throw new Error(`${label}: package.json license ${license} != lock license ${pkg.license}`);
  if (!C.ALLOWED_LICENSES.has(license)) throw new Error(`${label}: license ${license} not allowed`);
  if (pkgJson.license && typeof pkgJson.license === 'object' && pkgJson.license.url) {
    // SPDX object form is accepted only if type matches allowlist above.
  }
  if (pkgJson.bundleDependencies || pkgJson.bundledDependencies) throw new Error(`${label}: bundledDependencies forbidden`);
  if (pkgJson.gypfile) throw new Error(`${label}: gypfile native build marker forbidden`);
  scripts = pkgJson.scripts && typeof pkgJson.scripts === 'object' ? pkgJson.scripts : {};
  for (const lifecycle of ['preinstall', 'install', 'postinstall']) {
    if (scripts[lifecycle]) throw new Error(`${label}: forbidden npm lifecycle script ${lifecycle}`);
  }
  if (pkgJson.bin) {
    if (typeof pkgJson.bin === 'string') binEntries = [pkgJson.bin];
    else if (typeof pkgJson.bin === 'object') binEntries = Object.values(pkgJson.bin).filter((v) => typeof v === 'string');
  }
  if (pkgJson.os) osField = pkgJson.os;
  if (pkgJson.cpu) cpuField = pkgJson.cpu;
  if (pkgJson.engines !== undefined && pkgJson.engines !== null) {
    if (typeof pkgJson.engines !== 'object' || Array.isArray(pkgJson.engines)) {
      throw new Error(`${label}: engines must be an object`);
    }
    for (const [k, v] of Object.entries(pkgJson.engines)) {
      if (typeof v !== 'string' || !v) throw new Error(`${label}: engines.${k} must be a non-empty string`);
    }
    engines = sortObject(pkgJson.engines);
  }

  const declaredTables = {};
  for (const field of DECLARED_DEPENDENCY_FIELDS) {
    const fromPackage = readDeclaredTable(pkgJson[field], field, label);
    const fromLock = readDeclaredTable(pkg.lockEntry ? pkg.lockEntry[field] : undefined, field, `${label} package-lock`);
    if (!deepEqual(fromPackage, fromLock)) {
      throw new Error(`${label}: package.json ${field} differs from package-lock.json`);
    }
    declaredTables[field] = fromPackage;
  }

  const declaredMissing = {};
  for (const field of ['dependencies', 'optionalDependencies']) {
    const deps = pkgJson[field] && typeof pkgJson[field] === 'object' ? pkgJson[field] : {};
    for (const dep of Object.keys(deps)) {
      if (!selectedSet.has(dep)) {
        declaredMissing[dep] = C.EXCLUDED_DECLARED[dep] || `declared in ${field} of ${pkg.name}; not in selected closure`;
      }
    }
  }
  const peerMissing = {};
  if (pkgJson.peerDependencies && typeof pkgJson.peerDependencies === 'object') {
    for (const dep of Object.keys(pkgJson.peerDependencies)) {
      if (!selectedSet.has(dep)) peerMissing[dep] = `peerDependency of ${pkg.name}; not in selected closure`;
    }
  }
  return {
    files,
    bytes,
    license,
    licenseFiles,
    refs,
    scripts,
    binEntries,
    osField,
    cpuField,
    declaredMissing,
    peerMissing,
    dependencies: declaredTables.dependencies,
    optionalDependencies: declaredTables.optionalDependencies,
    peerDependencies: declaredTables.peerDependencies,
    engines,
  };
}

function evaluateRefs(allRefs, selectedSet) {
  const external = {};
  const unknown = {};
  for (const [spec, sources] of allRefs.entries()) {
    if (spec.startsWith('.') || spec.startsWith('/') || spec.startsWith('#')) continue;
    if (/^[a-z][a-z0-9+.-]*:/i.test(spec) && !spec.startsWith('node:')) continue;
    const bare = spec.startsWith('node:') ? spec.slice(5) : spec;
    if (BUILTINS.has(bare)) continue;
    const base = packageBase(spec);
    if (BUILTINS.has(base)) continue;
    if (selectedSet.has(base)) continue;
    const list = [...sources].sort();
    if (C.KNOWN_EXTERNAL_REFS[spec] || C.KNOWN_EXTERNAL_REFS[base]) {
      external[spec] = { reason: C.KNOWN_EXTERNAL_REFS[spec] || C.KNOWN_EXTERNAL_REFS[base], sources: list };
    } else {
      unknown[spec] = list;
    }
  }
  return { external, unknown };
}

function listInstalledTopLevel(dir) {
  const names = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.name.startsWith('.')) continue;
    if (e.name.startsWith('@')) {
      for (const e2 of fs.readdirSync(path.join(dir, e.name), { withFileTypes: true })) {
        if (e2.isDirectory()) names.push(`${e.name}/${e2.name}`);
      }
    } else if (e.isDirectory()) {
      names.push(e.name);
    }
  }
  return names.sort();
}

function walkInstalledDir(dir) {
  let files = 0;
  let bytes = 0;
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) {
      const sub = walkInstalledDir(p);
      files += sub.files;
      bytes += sub.bytes;
    } else if (e.isFile()) {
      files += 1;
      bytes += fs.statSync(p).size;
    }
  }
  return { files, bytes };
}

// Cross-check the generated closure against the independent nonative probe
// install directory (read-only): exact package set (selected + main), versions,
// per-package file count and bytes, and the baseline unpacked size.
function verifyAgainstReference(referenceDir, rc3, scans, selectedSet) {
  if (!fs.existsSync(referenceDir) || !fs.statSync(referenceDir).isDirectory()) {
    throw new Error(`reference dir does not exist: ${referenceDir}`);
  }
  const actualNames = listInstalledTopLevel(referenceDir);
  const expectedNames = [...selectedSet, C.MAIN_PACKAGE].sort();
  const missing = expectedNames.filter((n) => !actualNames.includes(n));
  const nonExemptMissing = missing.filter((n) => !C.REFERENCE_EXEMPT_PACKAGES.includes(n));
  const extra = actualNames.filter((n) => !expectedNames.includes(n));
  if (nonExemptMissing.length || extra.length) {
    throw new Error(`reference set mismatch: missing=[${nonExemptMissing.join(', ')}] extra=[${extra.join(', ')}]`);
  }
  const missingExempt = missing.filter((n) => C.REFERENCE_EXEMPT_PACKAGES.includes(n));
  const referenceNameSet = new Set(actualNames);
  const mainDir = path.join(referenceDir, C.MAIN_PACKAGE);
  const mainPkg = JSON.parse(fs.readFileSync(path.join(mainDir, 'package.json'), 'utf8'));
  if (mainPkg.name !== C.MAIN_PACKAGE || mainPkg.version !== rc3.version) {
    throw new Error(`reference main package ${mainPkg.name}@${mainPkg.version} != ${C.MAIN_PACKAGE}@${rc3.version}`);
  }
  const mainWalk = walkInstalledDir(mainDir);
  if (mainWalk.bytes !== rc3.unpackedBytes) {
    throw new Error(`reference main unpacked bytes ${mainWalk.bytes} != baseline unpackedBytes ${rc3.unpackedBytes}`);
  }
  let selectedFiles = 0;
  let selectedBytes = 0;
  let referencedSelected = 0;
  for (const { pkg, scan } of scans) {
    if (!referenceNameSet.has(pkg.name)) {
      if (!missingExempt.includes(pkg.name)) {
        throw new Error(`reference ${pkg.name}: missing and not exempt`);
      }
      continue;
    }
    referencedSelected++;
    const dir = path.join(referenceDir, pkg.name);
    const pkgJson = JSON.parse(fs.readFileSync(path.join(dir, 'package.json'), 'utf8'));
    if (pkgJson.name !== pkg.name || pkgJson.version !== pkg.version) {
      throw new Error(`reference ${pkgJson.name}@${pkgJson.version} != lock ${pkg.name}@${pkg.version}`);
    }
    const walk = walkInstalledDir(dir);
    if (walk.files !== scan.files || walk.bytes !== scan.bytes) {
      throw new Error(`reference ${pkg.name}@${pkg.version}: files/bytes ${walk.files}/${walk.bytes} != tar scan ${scan.files}/${scan.bytes}`);
    }
    selectedFiles += walk.files;
    selectedBytes += walk.bytes;
  }
  const totalFiles = mainWalk.files + selectedFiles;
  const totalBytes = mainWalk.bytes + selectedBytes;
  return {
    dir: referenceDir,
    matched: true,
    packagesIncludingMain: actualNames.length,
    nonRootPackages: actualNames.length - 1,
    referencedSelected,
    selectedInLock: scans.length,
    exemptPackages: missingExempt.sort(),
    main: { name: C.MAIN_PACKAGE, version: mainPkg.version, files: mainWalk.files, bytes: mainWalk.bytes },
    files: totalFiles,
    bytes: totalBytes,
  };
}

function parseVersionTuple(version, label) {
  const m = /^(\d+)\.(\d+)\.(\d+)(?:[-+].*)?$/.exec(version);
  if (!m) throw new Error(`${label}: unsupported version string ${version}`);
  return [Number(m[1]), Number(m[2]), Number(m[3])];
}

function assertEnginesSatisfied(name, range, targetVersion) {
  const m = /^>=\s*(\d+\.\d+\.\d+)$/.exec(String(range).trim());
  if (!m) throw new Error(`${name}: unsupported engines.node range ${range} (only >=x.y.z supported)`);
  const min = parseVersionTuple(m[1], `${name} engines.node`);
  const target = parseVersionTuple(targetVersion, 'NODE_VERSION');
  for (let i = 0; i < 3; i++) {
    if (target[i] > min[i]) return;
    if (target[i] < min[i]) throw new Error(`${name}: engines.node ${range} not satisfied by Node ${targetVersion}`);
  }
}

async function generateLock(opts) {
  const { lock, lockfile, npmCache, createdTemp, tempDir } = resolveInputs(opts);
  const selectedSet = new Set(C.SELECTED_PACKAGES);
  if (selectedSet.size !== C.SELECTED_PACKAGES.length) throw new Error('SELECTED_PACKAGES contains duplicates');
  if (C.SELECTED_PACKAGES.length !== C.EXPECTED_SELECTED_PACKAGES) {
    throw new Error(`SELECTED_PACKAGES count ${C.SELECTED_PACKAGES.length} != expected ${C.EXPECTED_SELECTED_PACKAGES}`);
  }
  for (const name of selectedSet) {
    const unscoped = name.slice(name.lastIndexOf('/') + 1);
    if (unscoped.startsWith('node-addon-') || C.EXCLUDED_NATIVE_PACKAGES.includes(name)) {
      throw new Error(`native addon/loader package ${name} is forbidden in SELECTED_PACKAGES`);
    }
  }
  for (const name of Object.keys(C.REQUIRED_EXTRA_PACKAGES)) {
    if (!selectedSet.has(name)) throw new Error(`required extra package ${name} missing from SELECTED_PACKAGES`);
    if (C.EXCLUDED_DECLARED[name]) throw new Error(`required extra package ${name} still listed in EXCLUDED_DECLARED`);
    if (C.KNOWN_EXTERNAL_REFS[name]) throw new Error(`required extra package ${name} still listed in KNOWN_EXTERNAL_REFS`);
  }

  const rc3 = await fetchOfficialMetadata(C.BASELINE_VERSION);
  if (rc3.unpackedBytes !== C.EXPECTED_BASELINE_UNPACKED_BYTES) {
    throw new Error(`baseline unpackedSize ${rc3.unpackedBytes} != expected ${C.EXPECTED_BASELINE_UNPACKED_BYTES}`);
  }
  if (Object.keys(rc3.dependencies).length !== C.EXPECTED_ROOT_DEPENDENCIES) {
    throw new Error(`baseline root dependencies count ${Object.keys(rc3.dependencies).length} != expected ${C.EXPECTED_ROOT_DEPENDENCIES}`);
  }
  validateMainLockEntry(lock, rc3);

  let rc4Summary = null;
  if (!opts.skipRc4Check) {
    const rc4 = await fetchOfficialMetadata('0.3.0-rc.4');
    rc4Summary = verifyRc4Compatibility(rc3, rc4);
  }

  const selectedEntries = C.SELECTED_PACKAGES.map((name) => {
    const found = findEntryForSelected(lock, name);
    if (found.path === `node_modules/${C.MAIN_PACKAGE}`) throw new Error(`${name}: main package path must be excluded`);
    return validateSelectedEntry(found, name);
  });
  for (const [name, req] of Object.entries(C.REQUIRED_EXTRA_PACKAGES)) {
    const entry = selectedEntries.find((e) => e.name === name);
    if (!entry) throw new Error(`required extra package ${name} not selected`);
    if (entry.version !== req.version) {
      throw new Error(`${name}: selected version ${entry.version} != required ${req.version}`);
    }
    if (entry.integrity !== req.integrity) {
      throw new Error(`${name}: selected integrity ${entry.integrity} != required ${req.integrity}`);
    }
  }

  // Baseline tarball hash verification if it happens to be cached.
  let baselineTarball = { cached: false, verified: false };
  const baselineHex = assertCanonicalSha512(rc3.integrity, `${C.MAIN_PACKAGE}@${rc3.version}`);
  const baselineCachePath = path.join(npmCache, 'content-v2', 'sha512', baselineHex.slice(0, 2), baselineHex.slice(2, 4), baselineHex.slice(4));
  if (fs.existsSync(baselineCachePath)) {
    const b = fs.readFileSync(baselineCachePath);
    const actual = sha512Base64(b);
    if (actual !== rc3.integrity) throw new Error(`baseline cached tarball sha512 mismatch: ${actual}`);
    baselineTarball = { cached: true, verified: true, bytes: b.length };
  }

  const scans = await mapLimit(selectedEntries, CONCURRENCY, async (pkg) => {
    const tarball = await getTarball({ npmCache, pkg, allowDownload: opts.allowDownload });
    const scan = scanTarball(tarball.buf, pkg, selectedSet);
    return { pkg, tarball, scan };
  });

  const requiredExtras = {};
  for (const [name, req] of Object.entries(C.REQUIRED_EXTRA_PACKAGES)) {
    const found = scans.find((s) => s.pkg.name === name);
    if (!found) throw new Error(`required extra package ${name} missing from scans`);
    const { pkg, scan, tarball } = found;
    if (pkg.version !== req.version || pkg.integrity !== req.integrity) {
      throw new Error(`${name}: scan entry version/integrity mismatch`);
    }
    if (scan.license !== 'MIT') throw new Error(`${name}: unexpected license ${scan.license}`);
    for (const lifecycle of ['preinstall', 'install', 'postinstall']) {
      if (scan.scripts[lifecycle]) throw new Error(`${name}: forbidden npm lifecycle script ${lifecycle}`);
    }
    for (const field of DECLARED_DEPENDENCY_FIELDS) {
      if (Object.keys(scan[field]).length) {
        throw new Error(`${name}: unexpected ${field} ${JSON.stringify(scan[field])} (extend closure if official package adds deps)`);
      }
    }
    const enginesNode = scan.engines && scan.engines.node;
    if (enginesNode !== req.enginesNode) {
      throw new Error(`${name}: engines.node ${enginesNode} != expected ${req.enginesNode}`);
    }
    assertEnginesSatisfied(name, enginesNode, C.NODE_VERSION);
    requiredExtras[name] = {
      version: pkg.version,
      integrity: pkg.integrity,
      license: scan.license,
      enginesNode,
      files: scan.files,
      unpackedBytes: scan.bytes,
      tarballBytes: tarball.bytes,
      tarballSource: tarball.source,
      scriptsCount: Object.keys(scan.scripts).length,
      lifecycleScripts: ['preinstall', 'install', 'postinstall'].filter((s) => scan.scripts[s]),
      hasPrepare: Boolean(scan.scripts.prepare),
      reason: req.reason,
    };
  }

  const referenceDir = opts.referenceDir || (fs.existsSync(DEFAULT_REFERENCE_DIR) ? DEFAULT_REFERENCE_DIR : null);
  const reference = referenceDir ? verifyAgainstReference(referenceDir, rc3, scans, selectedSet) : null;

  const allRefs = new Map();
  const packagesReport = [];
  const declaredMissing = {};
  const peerMissing = {};
  const licenses = {};
  const bins = [];
  const platformFields = [];
  let totalFiles = 0;
  let totalUnpackedBytes = 0;
  let totalTarballBytes = 0;

  for (const { pkg, tarball, scan } of scans) {
    totalFiles += scan.files;
    totalUnpackedBytes += scan.bytes;
    totalTarballBytes += tarball.bytes;
    licenses[scan.license] = (licenses[scan.license] || 0) + 1;
    if (Object.keys(scan.declaredMissing).length) declaredMissing[pkg.name] = scan.declaredMissing;
    if (Object.keys(scan.peerMissing).length) peerMissing[pkg.name] = scan.peerMissing;
    if (scan.binEntries.length) bins.push({ package: pkg.name, bin: scan.binEntries });
    if (scan.osField || scan.cpuField) platformFields.push({ package: pkg.name, os: scan.osField, cpu: scan.cpuField });
    for (const [spec, sources] of scan.refs.entries()) {
      if (!allRefs.has(spec)) allRefs.set(spec, new Set());
      for (const s of sources) allRefs.get(spec).add(`${pkg.name}:${s}`);
    }
    packagesReport.push({
      path: pkg.path,
      name: pkg.name,
      version: pkg.version,
      uri: pkg.uri,
      integrity: pkg.integrity,
      license: scan.license,
      files: scan.files,
      unpackedBytes: scan.bytes,
      tarballBytes: tarball.bytes,
      tarballSource: tarball.source,
      scripts: Object.keys(scan.scripts).sort(),
      bin: scan.binEntries,
      dependencies: scan.dependencies,
      optionalDependencies: scan.optionalDependencies,
      peerDependencies: scan.peerDependencies,
      engines: scan.engines,
    });
  }

  if (totalUnpackedBytes !== C.EXPECTED_SELECTED_UNPACKED_BYTES) {
    throw new Error(`selected unpacked bytes ${totalUnpackedBytes} != expected ${C.EXPECTED_SELECTED_UNPACKED_BYTES}`);
  }
  const refsResult = evaluateRefs(allRefs, selectedSet);
  if (Object.keys(refsResult.unknown).length) {
    const lines = Object.entries(refsResult.unknown).map(([spec, sources]) => `  ${spec} <- ${sources.join(', ')}`);
    throw new Error(`unknown bare module references in selected closure (add audit to closure.mjs if intentionally excluded):\n${lines.join('\n')}`);
  }

  packagesReport.sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  const lockPackages = packagesReport.map((p) => ({
    path: p.path,
    name: p.name,
    version: p.version,
    uri: p.uri,
    integrity: p.integrity,
    dependencies: p.dependencies,
    optionalDependencies: p.optionalDependencies,
    peerDependencies: p.peerDependencies,
  }));

  const dependencyTables = {};
  for (const field of DECLARED_DEPENDENCY_FIELDS) {
    let entries = 0;
    let nonEmptyPackages = 0;
    const byPath = {};
    for (const p of lockPackages) {
      const table = p[field];
      byPath[p.path] = table;
      const keys = Object.keys(table);
      entries += keys.length;
      if (keys.length) nonEmptyPackages++;
    }
    const serialized = JSON.stringify(byPath);
    dependencyTables[field] = {
      packagesWithField: lockPackages.length,
      nonEmptyPackages,
      entries,
      bytes: Buffer.byteLength(serialized, 'utf8'),
      sha256: crypto.createHash('sha256').update(serialized, 'utf8').digest('hex'),
    };
  }

  const outLock = {
    schemaVersion: 1,
    nodeVersion: C.NODE_VERSION,
    baseline: {
      version: rc3.version,
      integrity: rc3.integrity,
      unpackedBytes: rc3.unpackedBytes,
    },
    entry: rc3.entry,
    dependencies: sortObject(rc3.dependencies),
    optionalDependencies: sortObject(rc3.optionalDependencies),
    packages: lockPackages,
  };

  // Internal schema assertions (mirror AndroidDshLock.parse constraints).
  if (outLock.schemaVersion !== 1 || outLock.nodeVersion !== C.NODE_VERSION) throw new Error('internal schema mismatch');
  if (outLock.baseline.version !== C.BASELINE_VERSION || outLock.entry !== C.ENTRY) throw new Error('internal baseline mismatch');
  const seenPaths = new Set();
  for (const p of outLock.packages) {
    if (seenPaths.has(p.path)) throw new Error(`duplicate package path ${p.path}`);
    seenPaths.add(p.path);
    if (!p.path.startsWith('node_modules/') || p.path === `node_modules/${C.MAIN_PACKAGE}`) throw new Error(`invalid package path ${p.path}`);
    if (p.uri !== canonicalUri(p.name, p.version)) throw new Error(`invalid uri for ${p.name}`);
    assertCanonicalSha512(p.integrity, p.path);
    for (const field of DECLARED_DEPENDENCY_FIELDS) {
      const table = p[field];
      if (!table || typeof table !== 'object' || Array.isArray(table)) {
        throw new Error(`missing ${field} table for ${p.path}`);
      }
      const keys = Object.keys(table);
      const sorted = [...keys].sort();
      if (keys.some((k, i) => k !== sorted[i])) throw new Error(`${field} not sorted for ${p.path}`);
      for (const k of keys) {
        if (!NAME_RE.test(k) || typeof table[k] !== 'string' || !table[k]) {
          throw new Error(`invalid ${field}.${k} for ${p.path}`);
        }
      }
    }
  }
  const text = `${JSON.stringify(outLock, null, 2)}\n`;
  const lockSha256 = crypto.createHash('sha256').update(text, 'utf8').digest('hex');
  const closureLines = lockPackages.map((p) => `${p.path}\t${p.name}\t${p.version}\t${p.uri}\t${p.integrity}`).join('\n');
  const closureSignature = crypto.createHash('sha256').update(`${closureLines}\n`, 'utf8').digest('hex');

  const rootDeps = Object.keys(rc3.dependencies);
  const excludedRootDeps = rootDeps.filter((n) => !selectedSet.has(n)).sort();
  const selectedNotRoot = C.SELECTED_PACKAGES.filter((n) => !rc3.dependencies[n]);

  const report = {
    generatedAt: new Date().toISOString(),
    baseline: { ...outLock.baseline, entry: outLock.entry, engines: rc3.engines, license: rc3.license },
    rc4: rc4Summary,
    inputs: {
      lockfile,
      npmCache,
      createdTempLockfile: createdTemp,
      tempDir,
      lockfileVersion: lock.lockfileVersion,
      lockEntriesTotal: Object.keys(lock.packages).length,
      allowDownload: opts.allowDownload,
    },
    counts: {
      rootDependencies: rootDeps.length,
      rootOptionalDependencies: Object.keys(rc3.optionalDependencies).length,
      selectedPackages: lockPackages.length,
      files: totalFiles,
      unpackedBytes: totalUnpackedBytes,
      unpackedMiB: Number((totalUnpackedBytes / (1024 * 1024)).toFixed(2)),
      tarballBytes: totalTarballBytes,
      tarballMiB: Number((totalTarballBytes / (1024 * 1024)).toFixed(2)),
      excludedRootDependencies: excludedRootDeps.length,
      selectedNotRootDependencies: selectedNotRoot.length,
    },
    licenses: sortObject(licenses),
    closureSignature,
    lockSha256,
    lockBytes: Buffer.byteLength(text, 'utf8'),
    dependencyTables,
    requiredExtraPackages: requiredExtras,
    referenceExemptPackages: [...C.REFERENCE_EXEMPT_PACKAGES],
    baselineTarball,
    reference,
    excludedNativePackages: [...C.EXCLUDED_NATIVE_PACKAGES],
    excludedDeclared: C.EXCLUDED_DECLARED,
    excludedRootDependencies: excludedRootDeps,
    selectedNotRootDependencies: selectedNotRoot,
    declaredMissing,
    peerMissing,
    externalRefs: refsResult.external,
    platformFields,
    bins,
    packages: packagesReport,
    knownExternalRefs: C.KNOWN_EXTERNAL_REFS,
  };

  if (opts.report) {
    fs.mkdirSync(path.dirname(opts.report), { recursive: true });
    fs.writeFileSync(opts.report, `${JSON.stringify(report, null, 2)}\n`);
  }

  if (opts.check) {
    if (!fs.existsSync(opts.out)) throw new Error(`check failed: lock asset missing at ${opts.out}`);
    const existing = fs.readFileSync(opts.out, 'utf8');
    if (existing !== text) {
      const existingSha = crypto.createHash('sha256').update(existing, 'utf8').digest('hex');
      throw new Error(`check failed: ${opts.out} differs from regenerated lock (existing sha256=${existingSha}, expected ${lockSha256})`);
    }
    return { status: 'check-ok', out: opts.out, text, lockSha256, closureSignature, report };
  }

  fs.mkdirSync(path.dirname(opts.out), { recursive: true });
  const tmp = `${opts.out}.tmp-${process.pid}`;
  fs.writeFileSync(tmp, text);
  fs.renameSync(tmp, opts.out);
  return { status: 'written', out: opts.out, text, lockSha256, closureSignature, report };
}

function printSummary(result) {
  const r = result.report;
  console.log(`${result.status === 'check-ok' ? 'OK (verified)' : 'Generated'}: ${result.out}`);
  console.log(`  baseline: ${r.baseline.version} entry=${r.baseline.entry} integrity=${r.baseline.integrity} unpackedBytes=${r.baseline.unpackedBytes}`);
  if (r.rc4) console.log(`  rc.4 compat: entry=${r.rc4.entry} deps=${r.rc4.dependencies} optional=${r.rc4.optionalDependencies} bumpedInternalPins=${r.rc4.bumpedInternalPins}`);
  console.log(`  packages: ${r.counts.selectedPackages} (root deps ${r.counts.rootDependencies}, excluded root deps ${r.counts.excludedRootDependencies}, selected-not-root ${r.counts.selectedNotRootDependencies})`);
  console.log(`  files: ${r.counts.files}, unpacked: ${r.counts.unpackedBytes} B (${r.counts.unpackedMiB} MiB), tarballs: ${r.counts.tarballBytes} B (${r.counts.tarballMiB} MiB)`);
  console.log(`  licenses: ${Object.entries(r.licenses).map(([k, v]) => `${k}=${v}`).join(', ')}`);
  console.log(`  closureSignature: ${r.closureSignature}`);
  console.log(`  lockSha256: ${r.lockSha256} (${r.lockBytes} B)`);
  if (r.dependencyTables) {
    for (const field of DECLARED_DEPENDENCY_FIELDS) {
      const t = r.dependencyTables[field];
      console.log(`  ${field}: packages=${t.packagesWithField}/${r.counts.selectedPackages} nonEmpty=${t.nonEmptyPackages} entries=${t.entries} bytes=${t.bytes} sha256=${t.sha256}`);
    }
  }
  console.log(`  lockfile: ${r.inputs.lockfile}${r.inputs.createdTempLockfile ? ' (created in isolated temp dir)' : ' (read-only)'}`);
  if (r.inputs.tempDir) console.log(`  tempDir: ${r.inputs.tempDir}`);
  if (r.requiredExtraPackages) {
    for (const [name, e] of Object.entries(r.requiredExtraPackages)) {
      console.log(`  required extra: ${name}@${e.version} engines.node=${e.enginesNode} license=${e.license} files=${e.files} unpacked=${e.unpackedBytes} B tarball=${e.tarballBytes} B (${e.tarballSource}) lifecycleScripts=${e.lifecycleScripts.length} scripts=${e.scriptsCount} prepare=${e.hasPrepare}`);
    }
  }
  if (r.reference) {
    const ex = r.reference.exemptPackages && r.reference.exemptPackages.length ? `, exempt=${r.reference.exemptPackages.join(',')}` : '';
    console.log(`  nonative reference: matched ${r.reference.packagesIncludingMain} packages incl main (${r.reference.files} files, ${r.reference.bytes} B); lock selected=${r.reference.selectedInLock} referenced=${r.reference.referencedSelected}${ex}`);
  } else console.log('  nonative reference: skipped (reference dir not found)');
  if (Object.keys(r.externalRefs).length) console.log(`  audited external refs: ${Object.keys(r.externalRefs).join(', ')}`);
  if (Object.keys(r.declaredMissing).length) console.log(`  packages with declared-but-unselected deps: ${Object.keys(r.declaredMissing).length}`);
}

export async function main(argv) {
  const opts = parseArgs(argv);
  if (opts.help) {
    console.log(usage());
    return;
  }
  const result = await generateLock(opts);
  printSummary(result);
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main(process.argv.slice(2)).catch((err) => {
    console.error(`ERROR: ${err.message}`);
    process.exitCode = 1;
  });
}
