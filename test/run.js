#!/usr/bin/env node
'use strict';

// Offline tests. Two passes:
//   1. standalone: `luau test/standalone.luau` with no Roblox globals at all.
//      This is the primary configuration: the executor must run in the plain
//      Luau CLI.
//   2. stubbed: test/prelude.luau + dist + test/check.luau, which fakes the
//      Roblox globals so `game`/`task` code paths are covered too.
//
// Both rebuild first so a stale dist is never tested.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');

const root = path.join(__dirname, '..');

execFileSync(process.execPath, [path.join(root, 'build.js')], { stdio: 'inherit' });

function runLuau(label, sources) {
	const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'inhaler-executor-' + label + '-'));

	try {
		let main = null;

		for (const [name, contents] of Object.entries(sources)) {
			const file = path.join(tempDir, name);
			fs.writeFileSync(file, contents, 'utf8');
			main = main || file;
		}

		execFileSync('luau', [main], { stdio: 'inherit' });
	} catch (error) {
		if (error.code === 'ENOENT') {
			console.error('luau CLI not found; install Luau to run the offline tests');
			process.exitCode = 1;
			return;
		}

		process.exitCode = error.status || 1;
	} finally {
		fs.rmSync(tempDir, { recursive: true, force: true });
	}
}

// Pass 1: standalone. Copy dist and the standalone test into a temp dir so the
// relative `require('../dist/Inhaler_Executor')` keeps the same layout.
const standaloneDir = fs.mkdtempSync(path.join(os.tmpdir(), 'inhaler-standalone-src-'));
fs.mkdirSync(path.join(standaloneDir, 'dist'));
fs.mkdirSync(path.join(standaloneDir, 'test'));
fs.copyFileSync(
	path.join(root, 'dist', 'Inhaler_Executor.luau'),
	path.join(standaloneDir, 'dist', 'Inhaler_Executor.luau')
);
fs.copyFileSync(
	path.join(__dirname, 'standalone.luau'),
	path.join(standaloneDir, 'test', 'standalone.luau')
);

try {
	execFileSync('luau', [path.join(standaloneDir, 'test', 'standalone.luau')], { stdio: 'inherit' });
} catch (error) {
	if (error.code === 'ENOENT') {
		console.error('luau CLI not found; install Luau to run the offline tests');
		process.exitCode = 1;
	} else {
		process.exitCode = error.status || 1;
	}
} finally {
	fs.rmSync(standaloneDir, { recursive: true, force: true });
}

// Pass 2: stubbed Roblox globals.
if (process.exitCode) {
	process.exitCode = process.exitCode || 1;
} else {
	const prelude = fs.readFileSync(path.join(__dirname, 'prelude.luau'), 'utf8');
	const dist = fs.readFileSync(path.join(root, 'dist', 'Inhaler_Executor.luau'), 'utf8');
	const check = fs.readFileSync(path.join(__dirname, 'check.luau'), 'utf8');

	runLuau('selftest', {
		'selftest.luau': [
			prelude,
			'',
			'local InhalerExecutor = (function()',
			dist,
			'end)()',
			'',
			check
		].join('\n')
	});
}
