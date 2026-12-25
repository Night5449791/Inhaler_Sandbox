# AGENTS.md — Inhaler_Executor

## 1. What this project is

`Inhaler_Executor` 是一个独立的纯 Luau 执行器模拟器（standalone Luau Executor
Simulator），用于在无 Roblox 全局的环境下测试执行器感知脚本，并在 Roblox 内提供
同名全局面。权威 API 参考为
[`../../Luau_Executor_Func.md`](../../Luau_Executor_Func.md)，兼容其 265 个函数、
23 张表、3 个值的规格面。

## 2. Toolchain

- **Only Lune.** Tooling, tests, the BetterUNC harness and docs must stay pure
  Luau running on Lune (>= 0.11). Do not reintroduce Node scripts, npm
  dependencies, Rust hosts or a separate Luau CLI.
- User runs everything through Lune:
  - `lune run build.luau`
  - `lune run test/run.luau`
  - `lune run test/standalone.luau`
  - `lune run test/audit.luau`
  - `lune run test/unc_runner.luau`
  - `cd test/sandbox && lune run sandbox.luau config.smoke.json && lune run check_report.luau`

## 3. Hard invariants

- The module must load and pass `lune run test/standalone.luau` with **no
  Roblox globals present**. Anything Roblox-specific must degrade to a neutral
  value instead of raising.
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

Run `lune run test/run.luau` after any change; it checks these invariants.

## 4. Build

- Zero external dependencies. `build.luau` replaces the old Node build script.
- `build.luau` concatenates `src/*.luau` in filename order into
  `dist/Inhaler_Executor.luau`, strips the per-module `return
  InhalerExecutor`, wraps modules in `do ... end`, and appends one final
  return.
- `build.luau` validates the output with `@lune/luau`'s compiler and fails on
  syntax errors. Do not commit a dist that does not compile.
- Never edit `dist/Inhaler_Executor.luau` by hand.

```sh
lune run build.luau
lune run test/run.luau
```

## 5. Source layout

- `00_core.luau` owns the registry, native snapshot, manifests, aliases and
  `new/install/uninstall/run`. It must stay a single top-level chunk.
- Modules `10_` through `90_` register providers via
  `InhalerExecutor.define(name, provider, kind)`.
- `99_finalize.luau` registers aliases **before** auto-stubbing missing
  function names, then runs the default install and defines `selftest()`.
- Aliases must resolve to a name already present in
  `InhalerExecutor.Registry`. Do not alias to another alias without updating
  `resolveAlias`.

## 6. Implementation rules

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

## 7. Testing

- Standalone (primary): `lune run test/standalone.luau` runs with no Roblox
  globals. This catches accidental reliance on `game`, `task`, `warn`,
  `Instance`, `Color3`, `Vector2` or `Enum`.
- Stubbed: `test/prelude.luau` + `dist` + `test/check.luau` loaded together
  through `@lune/luau`.
- `lune run test/run.luau` rebuilds and runs both passes.
- `lune run test/audit.luau` reports stubs, missing names and broken aliases.
- `lune run test/unc_runner.luau` builds a pure-Luau Roblox-like environment
  and runs `test/BetterUNCCheckEnv.lua`. The pure runner uses Lune's
  `@lune/roblox` datatypes and table-backed fake instances; report its score
  but treat it as a diagnostic, not a hard gate.
- Sandbox smoke test:

```sh
cd test/sandbox
lune run sandbox.luau config.smoke.json
lune run check_report.luau
```

## 8. Live Roblox verification

- Use the `roblox-mcp` server:
  1. `list-clients`
  2. `execute-file` with the absolute `dist/Inhaler_Executor.luau` path
  3. `get-data-by-code` returning `shared.InhalerExecutor.selftest()`
- Record live-only limitations in `README.md` when behavior differs between
  the offline harness and the client.
