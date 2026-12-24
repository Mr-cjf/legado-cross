// Android pure-JS closure metadata for @deepseek-ai/dsh on nodejs-mobile.
// Only names and audit metadata live here; no package source or binaries.

export const BASELINE_VERSION = '0.3.0-rc.3';
export const NODE_VERSION = '24.24.0';
export const MAIN_PACKAGE = '@deepseek-ai/dsh';
export const ENTRY = 'lib/bin.js';
export const EXPECTED_ROOT_DEPENDENCIES = 98;
export const EXPECTED_BASELINE_UNPACKED_BYTES = 10885572;

// Non-native Android download closure: 83 non-root package directories from the
// read-only nonative probe (82 dynamically loaded pure-JS packages plus
// @deepseek-ai/dsh-sdk-minimal, whose package.json/cordis.patch.yml are read
// through fs by dsh-app-boot), plus undici explicitly included because
// dsh-http-proxy dynamically imports it when an HTTP proxy is configured before
// compose (real-device repro: exit=1 before initialize). The main package is
// installed separately by Dart. All node-addon-* packages are excluded;
// node-addon-require-builtin is replaced at runtime by the Android compat shim
// (Module.registerHooks).
export const SELECTED_PACKAGES = Object.freeze([
  '@deepseek-ai/cordis',
  '@deepseek-ai/cordis-plugin-group',
  '@deepseek-ai/cordis-plugin-loader',
  '@deepseek-ai/cordis-plugin-timer',
  '@deepseek-ai/cosmokit',
  '@deepseek-ai/dsh-agent',
  '@deepseek-ai/dsh-agent-loop',
  '@deepseek-ai/dsh-anonymous-user-id',
  '@deepseek-ai/dsh-app-boot',
  '@deepseek-ai/dsh-atomic-write',
  '@deepseek-ai/dsh-attachment',
  '@deepseek-ai/dsh-brand',
  '@deepseek-ai/dsh-cmdline',
  '@deepseek-ai/dsh-commands',
  '@deepseek-ai/dsh-compaction',
  '@deepseek-ai/dsh-compaction-basic',
  '@deepseek-ai/dsh-compaction-image-offload',
  '@deepseek-ai/dsh-credentials',
  '@deepseek-ai/dsh-deepseek-auth',
  '@deepseek-ai/dsh-deepseek-llm-api-extensions',
  '@deepseek-ai/dsh-error',
  '@deepseek-ai/dsh-fs',
  '@deepseek-ai/dsh-fs-local',
  '@deepseek-ai/dsh-fs-patch',
  '@deepseek-ai/dsh-home-paths',
  '@deepseek-ai/dsh-http-proxy',
  '@deepseek-ai/dsh-launch-environment',
  '@deepseek-ai/dsh-llm',
  '@deepseek-ai/dsh-llm-deepseek',
  '@deepseek-ai/dsh-llm-deepseek-api-key',
  '@deepseek-ai/dsh-llm-retry',
  '@deepseek-ai/dsh-mcp-client',
  '@deepseek-ai/dsh-mcp-resources',
  '@deepseek-ai/dsh-native-command',
  '@deepseek-ai/dsh-official-bundles',
  '@deepseek-ai/dsh-output-retention',
  '@deepseek-ai/dsh-scope',
  '@deepseek-ai/dsh-sdk-app',
  '@deepseek-ai/dsh-sdk-jsonrpc-server',
  '@deepseek-ai/dsh-sdk-minimal',
  '@deepseek-ai/dsh-sdk-protocol',
  '@deepseek-ai/dsh-session',
  '@deepseek-ai/dsh-session-data',
  '@deepseek-ai/dsh-session-data-persisted',
  '@deepseek-ai/dsh-session-persistence',
  '@deepseek-ai/dsh-session-projection',
  '@deepseek-ai/dsh-session-store',
  '@deepseek-ai/dsh-session-title',
  '@deepseek-ai/dsh-subprocess',
  '@deepseek-ai/dsh-system-prompt',
  '@deepseek-ai/dsh-timeout',
  '@deepseek-ai/dsh-token-meter',
  '@deepseek-ai/dsh-tool-registry-native',
  '@deepseek-ai/dsh-tools',
  '@deepseek-ai/dsh-typert-protocol',
  '@deepseek-ai/dsh-user-questions',
  '@deepseek-ai/dsh-util-crypto',
  '@deepseek-ai/dsh-util-file-operations',
  '@deepseek-ai/dsh-util-time',
  '@deepseek-ai/dsh-util-values',
  '@deepseek-ai/dsh-working-directory',
  '@deepseek-ai/schemastery',
  '@js-temporal/polyfill',
  '@modelcontextprotocol/client',
  '@modelcontextprotocol/core',
  'chokidar',
  'commander',
  'cross-spawn',
  'eventsource',
  'eventsource-parser',
  'isexe',
  'jsbi',
  'path-key',
  'pkce-challenge',
  'readdirp',
  'resolve.exports',
  'rrule',
  'semver',
  'shebang-command',
  'shebang-regex',
  'undici',
  'which',
  'yaml',
  'zod',
]);

// Permissive SPDX identifiers accepted for the Android closure. Any package
// with another identifier (including GPL/AGPL/LGPL/SSPL/EPL/MPL...) is rejected.
// Packages deliberately added on top of the nonative probe set. Each must be
// present in SELECTED_PACKAGES and match the exact official rc.3 version/SRI.
export const REQUIRED_EXTRA_PACKAGES = Object.freeze({
  'undici': Object.freeze({
    version: '8.12.4',
    integrity: 'sha512-8Mx+uNKKER2bA4AdtedkqRbwUCIJFr2nJckXRe5yrDqzePqwLP7VNcctN8/XdmDSbF7mS+jJKIszlL+vbam1VA==',
    enginesNode: '>=22.19.0',
    reason: 'dsh-http-proxy dynamic import("undici") when an HTTP proxy is configured before compose',
  }),
});
export const EXPECTED_SELECTED_PACKAGES = 84;
export const REFERENCE_EXEMPT_PACKAGES = Object.freeze(Object.keys(REQUIRED_EXTRA_PACKAGES));

export const ALLOWED_LICENSES = new Set([
  'MIT',
  'ISC',
  'Apache-2.0',
  'BSD-2-Clause',
  'BSD-3-Clause',
  '0BSD',
  'Unlicense',
  'CC0-1.0',
  'BlueOak-1.0.0',
  'Zlib',
]);

// Native packages excluded from the Android download closure. The first two
// were dropped by the nonative probe; the win32 package is the platform addon.
export const EXCLUDED_NATIVE_PACKAGES = Object.freeze([
  'node-addon-require-builtin',
  'node-addon-native-custom-loader',
  'node-addon-require-builtin-win32-x64-msvc',
]);
export const EXCLUDED_NATIVE_PACKAGE = EXCLUDED_NATIVE_PACKAGES[2];

// Declared dependencies of selected packages that are deliberately not part of
// the Android download closure. `optional` marks lazy/non-default paths.
export const EXCLUDED_DECLARED = Object.freeze({
  'node-addon-require-builtin': 'dsh-app-boot: replaced at runtime by the Android compat shim (builtin-shim.cjs); native packages excluded',
  'node-addon-native-custom-loader': 'native loader excluded; nonative probe runs without it',
  'ajv': 'dsh-app-boot: lazy import only in config-schema command path (not normal boot)',
  '@eslint-community/regexpp': 'dsh-app-boot: lazy import only when validating regexp config schema',
  'koffi': 'dsh-fs-local: Windows-only lazy import (advapi32/kernel32); native package, excluded',
  'jose': '@modelcontextprotocol/client: lazy import only in OAuth authorization flow',
  'tslib': 'rrule: only imported by unused ESM build (probe loads CJS es5 build)',
  '@standard-schema/spec': 'cordis/schemastery: type-only dependency, no runtime import',
  '@deepseek-ai/dsh-package-manifest': 'declared only; no runtime import in selected packages',
});

// Bare specifiers found by the static scan that are not selected packages.
// Each entry must have an audit reason; unknown new specifiers fail the build.
export const KNOWN_EXTERNAL_REFS = Object.freeze({
  'node-addon-require-builtin': 'resolved by the Android compat shim (require-builtin-compat.cjs -> builtin-shim.cjs) via Module.registerHooks',
  'node-addon-native-custom-loader': 'native loader excluded; nonative probe runs without it',
  'ajv': 'optional config-schema path in dsh-app-boot; excluded (see EXCLUDED_DECLARED)',
  'ajv/dist/2020.js': 'optional config-schema path in dsh-app-boot; excluded',
  'ajv-formats': 'string inside an unloaded @modelcontextprotocol/client ajvProvider chunk',
  '@eslint-community/regexpp': 'optional config-schema path in dsh-app-boot; excluded',
  'koffi': 'Windows-only lazy path in dsh-fs-local; native, excluded',
  'jose': 'optional OAuth path in @modelcontextprotocol/client; excluded',
  'tslib': 'unused ESM build of rrule; excluded',
  '@standard-schema/spec': 'type-only reference; excluded',
  '@deepseek-ai/dsh-package-manifest': 'declared only; no runtime reference',
  'AppKit': 'platform branch string in dsh-native-command, not a require/import',
  '@modelcontextprotocol/server': 'comment/string reference only in @modelcontextprotocol/client; not a runtime import',
  '@deepseek-ai/cordis-plugin-include': 'lazy config-schema import in dsh-app-boot (include plugin); not on the SDK path',
  'mkdirp': 'isexe test fixture only (test/basic.js)',
  'rimraf': 'isexe test fixture only (test/basic.js)',
  'tap': 'isexe test fixture only (test/basic.js)',
});

// Native/binary file names forbidden inside downloaded tarballs.
export const FORBIDDEN_FILE_PATTERN = /(?:\.so(?:\.\d+)*|\.node|\.dll|\.exe|\.dylib|\.wasm|\.a|\.o|\.lib)$/i;

export const FORBIDDEN_LICENSE_PATTERN = /\b(?:A?GPL|LGPL|GPL|SSPL|OSL|EPL|EUPL|CDDL|CPL|MPL-2\.0)\b/i;
