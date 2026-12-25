# Inhaler_Executor

独立的纯 Luau 执行器模拟器（standalone Luau Executor Simulator），复现
[`../../Luau_Executor_Func.md`](../../Luau_Executor_Func.md) 记录的执行器全局面。

It runs in two configurations:

1. **Standalone Luau** (primary): plain Luau with no Roblox globals at all,
   run through [Lune](https://lune-org.github.io/docs). Roblox-dependent
   functions degrade to neutral values instead of erroring.
2. **Inside Roblox** (through an executor): when a native executor function
   exists it is used (unless disabled), and every documented name has a
   pure-Luau fallback, a stub, or an alias.

All tooling in this repository is pure Luau running on Lune. There is no Node,
npm, Rust or separate Luau CLI requirement.

## Standalone usage

```sh
lune run test/standalone.luau
```

```luau
local InhalerExecutor = require('./dist/Inhaler_Executor')

local env = InhalerExecutor.new({native = false})
print(env.base64encode('hello'))          -- aGVsbG8=
print(env.Duration.FromSeconds(90).Minutes) -- 1.5
print(InhalerExecutor.selftest().ok)      -- true
```

What is different in standalone mode:

- `getgenv()` / `getrenv()` resolve to the (read-only) `_G` table;
  `InhalerExecutor.genv` and `InhalerExecutor.renv` expose them directly.
- `task.*` is missing, so a coroutine-backed shim is installed at
  `InhalerExecutor.task` and into each `new()` environment. `task.spawn` runs
  immediately; `task.wait` returns `0` without sleeping.
- `warn` is missing; `InhalerExecutor.warn` falls back to `print('[WARN] ...')`.
- `game`, `Instance`, `script`, `Color3`, `Vector2` and `Enum` are absent.
  `getinstances`/`getobjects`/`getscripts` return `{}`, `gethui()` returns a
  plain stand-in table, `get_current_actor()` returns `nil`, and Drawing
  properties fall back to plain `{X=…,Y=…}` / `{R=…,G=…,B=…}` tables.
- `InhalerExecutor.run(code)` still works: because `_G` is read-only, the chunk
  receives the environment as its first vararg instead of via `setfenv`, so
  refer to globals directly (they are injected into `_G` when it is writable,
  which is the case in Roblox).

## Pure Lune tooling

`build.luau`, `test/run.luau`, `test/audit.luau`, `test/standalone.luau` and
`test/unc_runner.luau` all require only Lune (`>= 0.11`). The BetterUNC harness
uses `@lune/roblox` datatypes and table-backed fake instances, so it needs no
native host process.

## Surface

- **265** global functions
- **23** tables (18 distinct objects)
- **3** values (`BridgeURL`, `bridgeurl`, `DELTA_VERSION_NUM`)
- **0** documented-missing names (`saveinstance`, `getspecialinfo`,
  `setnonreplicatedproperty`, `isluau`, `gettenv`, `trampoline_call`)

Aliases follow the doc's `rawequal` rules:

- `Signal == DeltaSignal`
- `RakNet == Raknet == raknet == rnet`
- `WebSocket == websocket`
- `_renv == getrenv()`
- `base64encode ~= base64.encode` (intentionally different function objects)

## Files

| Path | Purpose |
|---|---|
| `src/00_core.luau` | registry, native snapshot, manifests, `new/install/uninstall/run` |
| `src/10_env.luau` | environment, GC, actor, script and debug functions |
| `src/20_fs.luau` | in-memory virtual filesystem |
| `src/30_http.luau` | `request`/`httpget`/`httppost` plus `http`/`WebSocket` tables |
| `src/40_closures.luau` | closure/hook registry and predicates |
| `src/50_instances.luau` | properties, metatables, signals, instance helpers |
| `src/60_input_console.luau` | virtual input and console functions |
| `src/70_crypto.luau` | Base64, `bit`, SHA-256, `crypt` |
| `src/80_drawing.luau` | simulated `Drawing` objects |
| `src/90_libs.luau` | `Delta`, `Duration`, `Regex`, `Signal`, `Stopwatch`, misc |
| `src/99_finalize.luau` | aliases, auto-stubs, `selftest()`, default install |
| `build.luau` | concatenates sources into `dist/` and validates with `@lune/luau` |
| `test/run.luau` | runs both test passes (standalone + stubbed Roblox) |
| `test/standalone.luau` | standalone Luau test, no Roblox globals |
| `test/prelude.luau` | minimal Roblox stubs for the second pass |
| `test/audit.luau` | reports stub/missing/alias coverage for `native = false` |
| `test/BetterUNCCheckEnv.lua` | vendored BetterUNC environment check script |
| `test/unc_runner.luau` | pure-Lune Roblox-like environment that installs the simulator and runs BetterUNC |
| `test/sandbox/check_report.luau` | validates the sandbox smoke-test report |
| `dist/Inhaler_Executor.luau` | generated single-file deliverable |

## Build and test

```sh
lune run build.luau              # writes dist/Inhaler_Executor.luau, validates compile
lune run test/run.luau           # rebuilds, then runs both test passes
lune run test/standalone.luau    # standalone pass only
lune run test/audit.luau         # stub/missing/alias audit
```

Only `lune` is required. `dist/` is generated; edit `src/*.luau` only.

### BetterUNC environment check

Run the BetterUNC check (`test/BetterUNCCheckEnv.lua`) against the simulator in
the pure-Lune fake environment:

```sh
lune run test/unc_runner.luau
```

The runner rebuilds nothing itself; run `lune run build.luau` first after
source changes. It prints the full BetterUNC log, including the UNC/debUNC/
BetterUNC scores. Results come from the offline pure-Lune environment, not a
real Roblox client. Lune's standard `debug` limitations, frozen standard
libraries and lack of a real VM heap mean some tests that need real closure
or GC internals still fail; they are expected to be fixed in the simulator
fallbacks rather than in the harness.

## Install

Load `dist/Inhaler_Executor.luau` through an executor, or `require` it from
Lune / plain Luau. By default it installs itself into `getgenv()` (or into a
private table in standalone Luau) without overwriting existing globals:

```lua
local env, capabilities, errors = shared.InhalerExecutor.new({native = false})
```

- `native = true` (default) prefers native executor functions.
- `native = false` forces the pure-Luau implementations.
- `overwrite = true` lets `install()` replace existing globals.
- `target = someTable` installs somewhere other than `getgenv()`.

`shared.InhalerExecutor` exposes:

```lua
InhalerExecutor.install(options)   -- non-destructive by default
InhalerExecutor.uninstall()        -- restores/removes installed globals
InhalerExecutor.new(options)       -- env, capabilities, errors
InhalerExecutor.run(code, name)    -- execute with the installed env
InhalerExecutor.selftest()         -- spec + behavior checks
InhalerExecutor.count()            -- 265, 23, 3
```

Set `shared.InhalerExecutorAutoInstall = false` before loading to skip the
automatic install.

## Fake environment in the BetterUNC runner

`test/unc_runner.luau` builds a pure-Luau Roblox-like environment: Lune
datatypes for `Vector3`/`CFrame`/`Color3`/`UDim2`/`Enum`/etc., table-backed
`Instance`s with a locked metatable, signals with `Connect`/`Wait`/`Fire` and
connection lists, and services from `game:GetService(name)` (including
`Players.LocalPlayer`, `RunService` signals, `Workspace` and fixture
descendants used by script-discovery tests). `typeof` reports fake instances
as `Instance`, signals as `RBXScriptSignal` and Drawing objects as `Drawing`.

## MCP workflow

With the `roblox-mcp` server connected to a client:

1. `list-clients` and copy the client id.
2. `execute-file` with the absolute path to `dist/Inhaler_Executor.luau`.
3. `get-data-by-code`:

```lua
return shared.InhalerExecutor.selftest()
```

4. Probe a specific fallback:

```lua
local env = shared.InhalerExecutor.new({native = false})
return {
    name = env.identifyexecutor(),
    hash = env.crypt.hash('abc', 'SHA256'),
    base64 = env.base64encode('hello'),
    duration = env.Duration.FromSeconds(90).Minutes,
}
```

5. Check what was native vs. emulated:

```lua
local _, capabilities = shared.InhalerExecutor.new()
return capabilities
```

## Limitations

Pure Luau cannot replicate executor internals. These behaviours are intentionally simulated:

- `hookfunction`, `hookmetamethod`, `replaceclosure`, `hookproto` and `oth`
  record hook state but cannot redirect already-compiled call sites.
- `getconnections` returns `{}` for real Roblox signals. Simulated `Signal`
  connections work. Native functions are preferred when available.
- `cloneref` returns a forwarding proxy table rather than a distinct Roblox
  Instance; property reads and method calls are delegated to the original.
- `getnamecallmethod` only returns the value set by `setnamecallmethod`; real
  `__namecall` interception requires executor internals.
- `rconsoleinput` is non-blocking and returns `''`; real executors wait for
  input.
- `crypt.encrypt`/`crypt.decrypt` implement real AES-256-CBC with PKCS7; Zstd
  still raises a clear "not implemented" error. `lz4compress`/`lz4decompress`
  use a stored-block LZ4 representation that round-trips without emitting matches.
- `crypt.hash` supports real SHA-256, SHA-1 and MD5. SHA-384/512 and SHA3
  variants return deterministic simulated digests of the required length, not
  standard algorithm results. `crypt.hmac` supports SHA-256.
- `request` returns a deterministic simulated 200 response when no real HTTP
  stack is available; it never blocks on the network.
- Clipboard, `queue_on_teleport`, and `messagebox` are in-memory/log-only.
- `getconstants`, `getproto`, `getstack`, `readbinarystring`, `getpcd` are
  stubs returning empty/nil values.
- `decompile` returns `script.Source`; `getscriptclosure` compiles that source.
- `Drawing` objects store properties only; nothing is rendered.
- `Regex` translates a subset of PCRE (`\d \w \s`, captures, `.`, quantifiers)
  to Lua patterns. `{n,m}`, lookarounds and backreferences are unsupported.
- `firetouchinterest` returns `false`; `firesignal` only fires simulated `Signal`
  objects.
- `WebSocket.connect` returns a simulated socket when no native WebSocket is
  available; it records `OnMessage`/`OnClose` tables and accepts `Send`/`Close`.
- `getgc` approximates the GC by collecting functions, userdata (instances) and
  optionally tables from the environment; it is not a real heap walk.
- `getallthreads` returns only the current thread; `getscriptthread`,
  `getscriptfromthread`, `getnilinstances` and actor-history helpers are empty
  approximations.
- `filtergc` supports Name, Source, StartLine, UpvalueCount, Upvalues, Hash,
  Keys, Values, KeyValuePairs and Metatable. `Constants` is a substring scan of
  the dumped bytecode; `ConstantCount` is ignored.
- `gethiddenproperty` reads the property normally and always reports
  `(value, false)` for the "is hidden" flag; `sethiddenproperty` is a plain
  write. There is no hidden-property table in Roblox. `gethiddenprop`,
  `gethiddenprops` and `set_hidden_property` are aliases of these.
- `getcustomasset` returns `rbxasset://<path>` without uploading the file.
- The `debug` table in an installed environment receives the 14 spec debug
  extensions on a best-effort basis (only missing members are added).
