#!/usr/bin/env node
// The `semidx-mcp` command of the npm package `semidx` (ADR 033).
//
// npm accepts one file per command, so this launcher starts the native binary
// from the platform package npm installed beside it. It passes arguments, the
// environment, and stdio through unchanged, forwards termination signals, and
// exits the way the binary exited. It reads and writes nothing else.
'use strict';

const { spawn } = require('node:child_process');
const path = require('node:path');

const packages = {
  'darwin-arm64': 'semidx-darwin-arm64',
  'linux-x64': 'semidx-linux-x64',
  'linux-arm64': 'semidx-linux-arm64',
};
const project = 'https://github.com/EugeneAbramovsky/semidx';

function stop(message) {
  process.stderr.write(`semidx-mcp: ${message}\n`);
  process.exit(1);
}

const platform = `${process.platform}-${process.arch}`;
const name = packages[platform];
if (!name) {
  stop(`no prebuilt binary for ${platform}; there are binaries for ${Object.keys(packages).join(', ')}. ` +
    `Build from source: ${project}#build-from-source`);
}

let binary;
try {
  binary = path.join(path.dirname(require.resolve(`${name}/package.json`)), 'bin', 'semidx-mcp');
} catch (error) {
  stop(`the package ${name}, which holds the binary for ${platform}, is not installed (${error.code || error.message}). ` +
    `npm leaves it out when optional dependencies are omitted. Install semidx again without --omit=optional, ` +
    `or use the archive from ${project}/releases`);
}

const child = spawn(binary, process.argv.slice(2), { stdio: 'inherit' });

const forwarded = ['SIGINT', 'SIGTERM', 'SIGHUP'];
for (const signal of forwarded) {
  process.on(signal, () => {
    if (child.exitCode === null && child.signalCode === null) child.kill(signal);
  });
}

child.on('error', (error) => stop(`could not start ${binary}: ${error.message}`));
child.on('exit', (code, signal) => {
  if (signal) {
    // End the same way, so the caller sees the signal rather than a status.
    for (const name of forwarded) process.removeAllListeners(name);
    process.kill(process.pid, signal);
    return;
  }
  process.exit(code === null ? 1 : code);
});
