#!/usr/bin/env node
// Verifies the checked-in Android pure-JS lock asset by regenerating it in
// memory and comparing bytes. Never writes the asset.

import { main } from './generate.mjs';

const args = process.argv.slice(2).filter((a) => a !== '--check');
main(['--check', ...args]).catch((err) => {
  console.error(`ERROR: ${err.message}`);
  process.exitCode = 1;
});
