#!/usr/bin/env node
'use strict';

// Local audit helper: reports stubs, missing names and broken aliases for the
// pure-Luau (native = false) environment. Not part of the test suite.

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const root = path.join(__dirname, '..');
const prelude = fs.readFileSync(path.join(__dirname, 'prelude.luau'), 'utf8');
const dist = fs.readFileSync(path.join(root, 'dist', 'Inhaler_Executor.luau'), 'utf8');

const probe = String.raw`
local E = (function()
${dist}
end)()
local env, caps = E.new({native = false})
local stubs = {}
for name, kind in caps do
	if kind == 'stub' then
		stubs[#stubs + 1] = name
	end
end
table.sort(stubs)
print('stub count', #stubs)
print(table.concat(stubs, ' '))

local missing = {}
for name in E.FunctionSet do
	if type(rawget(env, name)) ~= 'function' then
		missing[#missing + 1] = name
	end
end
table.sort(missing)
print('missing', #missing, table.concat(missing, ' '))

local broken = {}
for alias, target in E.Aliases do
	if rawget(env, alias) == nil then
		broken[#broken + 1] = alias
	end
end
table.sort(broken)
print('broken aliases', #broken, table.concat(broken, ' '))

local nonStubAliases = 0
for alias in E.Aliases do
	if caps[alias] ~= 'stub' then
		nonStubAliases = nonStubAliases + 1
	end
end
print('resolved aliases', nonStubAliases)
`;

const temp = path.join(require('os').tmpdir(), 'inhaler-audit.luau');
fs.writeFileSync(temp, prelude + '\n' + probe, 'utf8');

try {
	console.log(execFileSync('luau', [temp], { encoding: 'utf8' }));
} catch (error) {
	console.error((error.stdout || '') + (error.stderr || ''));
	process.exitCode = 1;
}
