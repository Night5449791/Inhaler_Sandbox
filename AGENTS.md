# AGENTS.md — Inhaler_Executor

## 1. What this project is

`Inhaler_Executor` 是一个独立的纯 Luau 执行器模拟器（standalone Luau Executor
Simulator），用于在无 Roblox 全局的环境下测试执行器感知脚本，并在 Roblox 内提供
同名全局面。权威 API 参考为
[`../../Luau_Executor_Func.md`](../../Luau_Executor_Func.md)，兼容其 265 个函数、
23 张表、3 个值的规格面。

## 2. Hard invariants

- The module must load and pass `luau test/standalone.luau` with **no Roblox
  globals present**. Anything Roblox-specific must degrade to a neutral value
  instead of raising.
- `InhalerExecutor.count()` must return `265, 23, 3`.
- The six documented-missing names must never be installed:
  `saveinstance`, `getspecialinfo`, `setnonreplicatedproperty`, `isluau`,
  `gettenv`, `trampoline_call`.
- Alias identity rules from the spec must hold:
  `Signal == DeltaSignal`; `RakNet == Raknet == raknet == rnet`;
  `WebSocket == websocket`; `_renv == getrenv()`.
- `base64encode` must not be the same function object as `base64.encode`.
- `install()` is non-destructive by default: never overwrite an existing
  global unless `options.overwrite == true`.

Run `node test/run.js` after any change; it checks these invariants.

## 3. Build

- Zero npm dependencies. Node built-ins only (Node >= 18, CommonJS).
- `build.js` concatenates `src/*.luau` in filename order into
  `dist/Inhaler_Executor.luau`, strips the per-module `return
  InhalerExecutor`, wraps modules in `do ... end`, and appends one final
  return.
- `build.js` runs `luau-compile --binary -g0` on the output and fails on
  syntax errors. Do not commit a dist that does not compile.
- Never edit `dist/Inhaler_Executor.luau` by hand.

```sh
node build.js
node test/run.js
```

## 4. Source layout

- `00_core.luau` owns the registry, native snapshot, manifests, aliases and
  `new/install/uninstall/run`. It must stay a single top-level chunk.
- Modules `10_` through `90_` register providers via
  `InhalerExecutor.define(name, provider, kind)`.
- `99_finalize.luau` registers aliases **before** auto-stubbing missing
  function names, then runs the default install and defines `selftest()`.
- Aliases must resolve to a name already present in
  `InhalerExecutor.Registry`. Do not alias to another alias without updating
  `resolveAlias`.

## 5. Implementation rules

- Prefer a native function when available. Pure fallbacks belong in the
  matching module.
- Keep behavior deterministic and side-effect free where possible. Do not
  require network access in `selftest()`.
- A function that cannot be implemented must return a documented neutral value
  or raise a clear `Inhaler_Executor: ... is not implemented` error. Do not
  silently return wrong data.
- New aliases or names must be added to the manifests only if the spec lists
  them. Do not add extra globals to the 265/23/3 surface.
- Use tabs for indentation, single quotes for strings, and `local` everywhere.
- Mark generated functions/tables with `InhalerExecutor.mark` through the
  registry；不要把模拟实现误判为原生函数。

## 6. Testing

- Standalone (primary): `luau test/standalone.luau` runs with no Roblox
  globals. This catches accidental reliance on `game`, `task`, `warn`,
  `Instance`, `Color3`, `Vector2` or `Enum`.
- Stubbed: `test/prelude.luau` + `dist` + `test/check.luau` under `luau`.
- `node test/run.js` rebuilds and runs both passes.

## 7. Live Roblox verification

- Use the `roblox-mcp` server:
  1. `list-clients`
  2. `execute-file` with the absolute `dist/Inhaler_Executor.luau` path
  3. `get-data-by-code` returning `shared.InhalerExecutor.selftest()`
- Record live-only limitations in `README.md` when behavior differs between
  the offline harness and the client.

## 8. Rust host invariants (rust-host/)

- `rust-host` embeds Luau via `mlua` and renders with wgpu. `Instance` and
  `Drawing` are real host objects (`Tree`/`DrawingStore`), never Luau tables.
- Render order must follow `DrawList` command order: geometry is batched per
  command (`Batch` in `gpu.rs`) and replayed in order, so a background rect
  drawn before a text run can never cover it. Do not collapse batches back
  into "all shapes, then all images".
- Colors are authored in sRGB (`Color3.fromRGB`); both shaders linearize on
  output so a rendered pixel reads back as the authored 0-255 value. The clear
  color is linearized too (`linearize` in `gpu.rs`).
- Luau integers arrive as `LuaValue::Integer`, floats as `LuaValue::Number`;
  always coerce through `as_number` (bindings.rs), never `as_f64` alone —
  `c.Radius = 44` silently no-ops otherwise.
- Unknown instance properties must round-trip through `Node::misc` via the
  `__index`/`__newindex` fallbacks. Child lookup by name (`frame.TopBar`) also
  goes through `__index`; property names that collide with child names
  (`Select`, `Scale`) must not be registered as fields.
- `Signal:Fire` drops a leading table argument (method-call self); listeners
  receive only the payload.
- Filesystem functions are sandboxed to the workspace root (default
  `../workspace`): absolute paths and `..` escapes are rejected.
- Services: `UserInputService`/`RunService`/`TweenService`/`HttpService`/
  `Players` have bespoke tables (`_IY*` globals); signal-only services are
  cached tables with the common Instance API; everything else is a real
  tree instance that keeps its Roblox service class name.
- The renderer prefers Vulkan/Metal/DX12 (`Backends::GL` is reachable only via
  `INHALER_BACKEND=gl` because EGL + NVIDIA + XWayland corrupts the swapchain).
  Exit goes through `std::process::exit(0)` to skip wgpu's EGL teardown, which
  segfaults inside the NVIDIA Wayland driver.
- Tests: `bash rust-host/tests/run.sh` (script assertions + pixel checks),
  `tests/infiniteyield.luau` (IY loads), `__test.click(x, y)` drives clicks in
  tests. Kill any running window before rebuilding.

## 9. Versioning and changelog and TODO List

- Everything should be wrote in chinese simplified.
- `InhalerExecutor.Version` in `src/00_core.luau` is the single version source.
- Every functional change bumps the version and adds an entry to `UPDATES.md`.
- `UPDATES.md` entries are newest-first, grouped by scope (`[Executor]`), and
  mention the files touched.
- `TODO.md` 是已知缺失功能清单，`+` 表示计划实现，`-` 表示已拒绝。它不是
  变更日志。所有文档类文件（TODO.md、UPDATES.md 条目）用简体中文书写。
- Rust 宿主测试入口：`bash rust-host/tests/run.sh`；改 `rust-host/src/**` 后
  必须重跑，且 `rust-host/tests/infiniteyield.luau` 不能退化。 