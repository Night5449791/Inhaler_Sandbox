# Inhaler_Executor

独立的纯 Luau 执行器模拟器（standalone Luau Executor Simulator），复现
[`../../Luau_Executor_Func.md`](../../Luau_Executor_Func.md) 记录的执行器全局面。

It runs in two configurations:

1. **Standalone Luau** (primary): the plain `luau` CLI, with no Roblox globals
   at all. Roblox-dependent functions degrade to neutral values instead of
   erroring.
2. **Inside Roblox** (through an executor): when a native executor function
   exists it is used (unless disabled), and every documented name has a
   pure-Luau fallback, a stub, or an alias.

## Standalone usage

```sh
luau -a dist/Inhaler_Executor.luau      # or require it from another chunk
```

```lua
local InhalerExecutor = require('./dist/Inhaler_Executor')

local env = InhalerExecutor.new({native = false})
print(env.base64encode('hello'))          -- aGVsbG8=
print(env.Duration.FromSeconds(90).Minutes) -- 1.5
print(InhalerExecutor.selftest().ok)      -- true
```

What is different in the CLI:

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

## Rust host (`rust-host/`)

A Rust binary that embeds Luau directly and renders **both** `Drawing` objects
and script-created GUIs with wgpu — real `Instance` objects, real click events,
no Luau-side simulation:

```sh
cd rust-host
cargo run --release -- run examples/host_demo.luau     # interactive window
cargo run --release -- shot examples/host_demo.luau --out demo.png
./tests/run.sh                                         # headless test suite
```

`Instance.new`, `Parent`/`Size`/`Position`, `UICorner`/`UIListLayout`/`UIStroke`,
`TextButton:Connect("MouseButton1Click", fn)` and a sandboxed filesystem
(`readfile`/`writefile`/… rooted at `../workspace`) all work. See
[`rust-host/README.md`](rust-host/README.md) for the full API and limitations.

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
| `build.js` | concatenates sources into `dist/` and runs `luau-compile` |
| `test/run.js` | runs both test passes (standalone + stubbed Roblox) |
| `test/standalone.luau` | standalone Luau test, no Roblox globals |
| `test/prelude.luau` | minimal Roblox stubs for the second pass |
| `test/audit.js` | reports stub/missing/alias coverage for `native = false` |
| `test/BetterUNCCheckEnv.lua` | vendored BetterUNC environment check script |
| `test/run_unc.js` | runs the BetterUNC environment check in the Rust host and writes `/tmp/opencode/unc_run.log` |
| `test/unc_runner.luau` | installs the simulator and drives BetterUNC inside the host |
| `dist/Inhaler_Executor.luau` | generated single-file deliverable |

## Build and test

```sh
node build.js        # writes dist/Inhaler_Executor.luau, validates bytecode
node test/run.js     # rebuilds, then runs both test passes
luau test/standalone.luau   # standalone pass only
```

Both require `luau-compile` and `luau` on `PATH`. `dist/` is generated; edit
`src/*.luau` only.

### BetterUNC environment check

Run the BetterUNC check (`test/BetterUNCCheckEnv.lua`) against the simulator in
the Rust host:

```sh
node test/run_unc.js
```

It rebuilds `dist/`, prepares a temporary sandbox workspace, runs
`inhaler_host run ... --workspace`, and saves stdout + stderr to
`/tmp/opencode/unc_run.log` (override with `UNC_LOG`). The summary lines are
also printed to the terminal. `UNC_CASE`, `UNC_TIMEOUT`, `RUST_HOST_DIR` and
`INHALER_HTTP_PROXY` override the defaults. Results are host results, not a
substitute for a real Roblox client.

## Install

Load `dist/Inhaler_Executor.luau` through an executor, or `require` it from the
plain Luau CLI. By default it installs itself into `getgenv()` (or into a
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

## GetService simulation

The Rust host models real Roblox services: `game:GetService(name)` caches its
result, keeps `Name`/`ClassName` as the service name, and exposes the common
Instance API (`IsA`, `GetChildren`, `FindFirstChild`, `WaitForChild`,
attributes, tags). `UserInputService`, `RunService`, `TweenService`,
`HttpService` and `Players` keep their bespoke behaviour; `Workspace` resolves
to the `workspace` global. Tree-backed services keep the service class name so
`IsA('ReplicatedStorage')` works. Coverage is exercised by
`rust-host/tests/services.luau`.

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
