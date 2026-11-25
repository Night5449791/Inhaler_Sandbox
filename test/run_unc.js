#!/usr/bin/env node
'use strict';

// Runs the UNC environment check from Inhaler_Obfuscator against the fake
// executor in the Rust host, then saves the combined output to a log file.
//
//   node test/run_unc.js
//   UNC_LOG=/tmp/custom.log UNC_TIMEOUT=120000 node test/run_unc.js
//
// Overrides: UNC_CASE, UNC_LOG, UNC_TIMEOUT, RUST_HOST_DIR, INHALER_HTTP_PROXY.
// No npm dependencies, matching test/run.js.

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');

const root = path.join(__dirname, '..');
const log = process.env.UNC_LOG || '/tmp/opencode/unc_run.log';
const caseFile = process.env.UNC_CASE || path.join(root, '..', 'Inhaler_Obfuscator', 'test', 'cases', 'FF_UNCCheckEnv.lua');
const hostDir = process.env.RUST_HOST_DIR || (
	fs.existsSync('/mnt/sdb1/Codespace/Inhaler_Executor_rust-host')
		? '/mnt/sdb1/Codespace/Inhaler_Executor_rust-host'
		: path.join(root, 'rust-host')
);
const hostBin = path.join(hostDir, 'target', 'debug', 'inhaler_host');
const timeout = Number(process.env.UNC_TIMEOUT || 90000);

if (!fs.existsSync(caseFile)) {
	console.error('UNC case not found: ' + caseFile);
	process.exit(1);
}

execFileSync(process.execPath, [path.join(root, 'build.js')], { stdio: 'inherit' });

if (!fs.existsSync(hostBin)) {
	execFileSync('cargo', ['build', '--quiet'], { cwd: hostDir, stdio: 'inherit' });
}

const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'inhaler-unc-'));

try {
	// The case concatenates raw error objects in two status lines; Luau in the
	// host throws there and the rest of the check never runs.
	const source = fs.readFileSync(caseFile, 'utf8');
	fs.writeFileSync(path.join(tempDir, 'FF_UNCCheckEnv.lua'), source
		.replace('" .. message or ""', '" .. tostring(message) or ""')
		.replace('" failed: " .. message', '" failed: " .. tostring(message)'), 'utf8');
	fs.copyFileSync(path.join(root, 'dist', 'Inhaler_Executor.luau'), path.join(tempDir, 'Inhaler_Executor.luau'));
	fs.copyFileSync(path.join(__dirname, 'unc_runner.luau'), path.join(tempDir, 'run_unc.luau'));

	const result = spawnSync(hostBin, ['run', path.join(tempDir, 'run_unc.luau'), '--workspace', tempDir], {
		cwd: hostDir,
		env: Object.assign({}, process.env, {
			INHALER_HTTP_PROXY: process.env.INHALER_HTTP_PROXY || 'http://127.0.0.1:7890'
		}),
		encoding: 'utf8',
		timeout,
		maxBuffer: 8 * 1024 * 1024
	});
	const output = (result.stdout || '') + (result.stderr || '');

	fs.mkdirSync(path.dirname(log), { recursive: true });
	fs.writeFileSync(log, output, 'utf8');

	for (const line of output.split(/\r?\n/)) {
		if (/UNC Summary|success rate|tests failed|missing aliases/.test(line)) {
			console.log(line.replace(/^warn:\s*/, ''));
		}
	}

	if (!output.includes('UNC Summary')) {
		console.error('UNC check did not finish; see ' + log);
		if (result.error) console.error(result.error.message);
		process.exitCode = 1;
	} else {
		console.log('UNC output saved to ' + log);
	}
} finally {
	fs.rmSync(tempDir, { recursive: true, force: true });
}
