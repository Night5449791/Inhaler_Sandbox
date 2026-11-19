# Inhaler Host (Rust)

A Rust host that embeds **Luau** (via `mlua`) and renders both halves of the
executor surface with **wgpu**:

- `Drawing` objects (`Drawing.new('Square')`, etc.)
- GUIs created by scripts (`Instance.new('Frame')`, `TextLabel`, `TextButton`,
  `UICorner`, `UIListLayout`, …)

This is the "layer 2" runtime: the language is Luau, but `Instance`, `Drawing`,
input and rendering are owned by Rust, so scripts get real objects instead of
Luau tables pretending to be one.

## Build and run

```sh
cargo build --release

# Interactive window
cargo run --release -- run examples/host_demo.luau

# Headless screenshot (works with a virtual display too)
cargo run --release -- shot examples/host_demo.luau --out demo.png --frames 3
```

Options:

```
-w, --workspace DIR   filesystem root for readfile/writefile (default: ../workspace)
-o, --out PATH        write a PNG screenshot and exit
-f, --frames N        frames to render before the screenshot (default 3)
    --width N         window width (default 1280)
    --height N        window height (default 720)
```

In `run` mode, each script-created `ScreenGui` is rendered in its own native window;
the first uses the main host window. `shot` mode keeps all GUIs composited into
one screenshot. Closing a secondary GUI window only closes that window; Escape
or closing the main host window exits.

## Filesystem

`readfile`, `writefile`, `appendfile`, `isfile`, `isfolder`, `makefolder`,
`delfile`, `delfolder`, `listfiles`, `loadfile`, `dofile`, `getcustomasset` and
`getworkspace` are sandboxed to one root directory — **`../workspace`** by
default, relative to `rust-host/`. Absolute paths and `..` escapes are rejected.

```lua
writefile('config/settings.json', '{}')   -- → ../workspace/config/settings.json
print(getworkspace())                     -- the absolute root
```

`getcustomasset(path)` returns `rbxasset://<absolute path>`; the renderer turns
that URI back into a file under the workspace (see *Images* below). A
coroutine that dies inside `task` prints `warn: task error: …` on stderr, which
is the Rust equivalent of Roblox's error output (the host also defines the
`warn` global, which Luau does not ship).

## Networking

`game:HttpGet`, `game:HttpGetAsync` and `HttpService:GetAsync` perform **real
blocking requests** through `ureq` (connect timeout 15 s, read timeout 120 s,
body capped at 64 MiB). Proxy resolution order:

1. `INHALER_HTTP_PROXY`
2. `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY` (any case)
3. `http://127.0.0.1:7890` when that port accepts a connection
4. direct

When only the auto-detected local proxy is used and the request fails, it is
retried without a proxy. Explicitly configured proxies are never bypassed.

## What scripts can use

### Drawing

`Drawing.new(type)` with `Line`, `Square`, `Rectangle`, `Circle`, `Triangle`,
`Quad`, `Polygon`, `Arc`, `Text`, `Image`. Properties: `Visible`, `ZIndex`,
`Transparency`, `Color`, `Thickness`, `Filled`, `Position`, `Size`,
`From`/`To`, `PointA`…`PointD`, `Radius`, `Angle`, `NumSides`, `Text`,
`Center`, `Outline`, `OutlineColor`, `Rotation`. Methods: `:Remove()`,
`:Destroy()`. `Drawing.clear()` and `Drawing.Fonts` exist too.

Drawing coordinates are absolute screen pixels; objects paint behind GUIs,
ordered by `ZIndex`.

### Instances

| Supported | Notes |
|---|---|
| `Folder`, `ScreenGui`, `Frame`, `ScrollingFrame` | `ScrollingFrame` always clips its canvas (`ClipsDescendants` is forced on at creation) and scrolls children by `CanvasPosition` |
| `TextLabel`, `TextButton`, `TextBox` | `Text`, `TextSize`, `TextColor3`, `TextXAlignment`, `TextYAlignment`, `TextWrapped`, `TextStroke*` |
| `ImageLabel`, `ImageButton` | `Image` decodes PNG/JPEG from the workspace (see *Images*) |
| `UICorner`, `UIPadding`, `UIListLayout`, `UIGridLayout`, `UIStroke`, `UIGradient`, `UIAspectRatioConstraint`, `UIScale` | layout/styling effects |

Common API: `Name`, `ClassName`, `Parent`, `Size`, `Position`, `AnchorPoint`,
`Visible`, `ZIndex`, `BackgroundColor3`, `BackgroundTransparency`,
`ClipsDescendants`, `Destroy()`, `GetChildren()`, `GetDescendants()`,
`FindFirstChild()`, `FindFirstChildOfClass()`, `IsA()`, `GetFullName()`,
`WaitForChild()`, `ClearAllChildren()`.

Instances compare by identity (`a == b`), so `label.Parent == window` holds.
`IsA()` understands the abstract classes scripts branch on — `Instance`,
`GuiObject`, `GuiBase2d`, `GuiButton`, `GuiLabel`, `UIComponent` — not just the
concrete class name.

Property writes fire `<instance>.Changed`, which is also what
`GetPropertyChangedSignal(name)` listens on. Setters only queue the instance id;
the host fires the listeners after the script yields, so a listener cannot
re-enter a borrowed `HostState`.

### Images

`rbxasset://` URIs are resolved with `Workspace::resolve_asset` (absolute names
must stay inside the sandbox) and decoded with the `image` crate. Decoded
pictures are packed into one 2048² `Rgba8UnormSrgb` atlas
(`src/image_atlas.rs`), so a frame with many icons still binds a single
texture. Each entry gets a 1 px transparent border and half-texel UV inset to
keep linear filtering from bleeding neighbours.

Undecodable, empty or unknown images are skipped (no grey placeholder box);
entries that would not fit in a full atlas are logged and dropped.
`rbxassetid://` (remote Roblox assets) is **not** supported.

### Text

The bundled font is Source Sans 3 (`assets/SourceSans3-Regular.ttf`), whose
advances match Roblox's SourceSansPro closely. `fontdue` rasterizes glyphs into
a persistent glyph atlas; every family name (`SourceSans`, `SourceSansBold`, …)
maps onto that one face with a small bold offset.

### Events

`instance:Connect(event, callback)` supports `MouseButton1Click`,
`MouseButton2Click`, `Activated`, `InputBegan`, `InputChanged`, `InputEnded`,
`Changed`, `MouseEnter` and `MouseLeave`. Clicks are hit-tested against the
button rects (respecting `ZIndex`, visibility and scrolling clips).

Every listener runs in **its own Luau coroutine**, like Roblox threads, so
`wait`/`task.wait` inside a handler yields instead of killing the script.

### Scrolling and dragging

- The **mouse wheel** scrolls the innermost scrollable `ScrollingFrame` under the
  cursor. `CanvasPosition`/`CanvasSize` are real properties (reading them returns
  a `UDim2`), the offset is clamped to the canvas, and children are drawn at
  `rect - CanvasPosition`.
- **`Frame.Draggable = true`** makes the frame follow the cursor while the left
  button is held; a `ScrollingFrame` under the press pans its canvas instead.
- A press **captures** the input: `InputBegan`/`InputChanged`/`InputEnded` keep
  going to that element until release, even when the cursor moves off it.
- The same `InputObject` table is reused for the whole gesture, so
  `if input == dragInput` (IY's `dragMain`) compares true. It carries
  `UserInputType`, `UserInputState`, `Position` and `Delta`, and is mirrored on
  `UserInputService`.

### 调度器

脚本块运行在协程中。`task.wait` 注册计时器并让出执行；`task.defer`/`task.delay`
将回调放入队列，`task.cancel` 可取消排队中的任务。`main.rs` 每个渲染帧都会驱动
任务队列及 `RenderStepped`/`Heartbeat` 信号；即使场景空闲，只要连接了帧监听器，
仍会持续渲染。宿主只有一个串行 Luau 上下文，因此
`task.synchronize`/`task.desynchronize` 是空操作。`shot` 模式会持续恢复待处理的
协程，直到达到指定帧数。

`TweenService` 支持数值、`Color3` 和 `UDim2` 属性插值，以及常用缓动样式/方向、
`TweenInfo` 重复/反向/延迟设置。完成或取消时会更新 `PlaybackState` 并触发
`Completed`。

### Globals

`Instance`, `Drawing`, `Color3` (`new`/`fromRGB`/`fromHex`), `Vector2`,
`UDim2` (`new`/`fromScale`/`fromOffset`), `UDim`, `Rect` (`new` with 2 or 4
numbers), `Enum`, `task` (`wait`/`spawn`/`defer`/`delay`/`cancel`/
`synchronize`/`desynchronize`), `wait`, `warn`,
`tick`, `time`, `identifyexecutor`, `getexecutorname`, `getgenv`, `requestexit`,
and the filesystem functions above.

`game:GetService(name)` returns a real `Folder` instance under the tree root, so
`foo.Parent = game:GetService("CoreGui")` works.

## Real-world scripts

**Infinite Yield v6.4** (13.4k lines) loads, renders and executes commands in
the host:

```sh
cp scripts/infiniteyield.luau ../workspace/iy.luau
cargo run -- shot tests/infiniteyield.luau --out iy.png          # loads + asserts
cargo run -- run tests/infiniteyield_drag.luau                   # drags IY title bar
cargo run -- shot examples/iy_open.luau --out iy_open.png        # main window
cargo run -- shot examples/iy_command.luau --out iy_cmd.png      # types
                                                                 # ;guiscale 1.5
                                                                 # and presses Enter
```

`examples/iy_command.luau` asserts the whole path: the command actually runs
(`guiScale == 1.5`), `UIScale.Scale` is applied and `IY_FE.iy` is rewritten with
`"guiScale":1.5` — i.e. command dispatch **and** `writefile` persistence.

IY assets are downloaded with `game:HttpGet` into
`../workspace/infiniteyield/assets/`; IY skips files that already exist, so
delete the 0-byte leftovers before re-running if an icon stays missing.

To get there the host provides: on-demand `Enum` categories with
`:GetEnumItems()`, `Vector2`/`Vector3` arithmetic, `TweenInfo`, `workspace` with
`CurrentCamera`, `game:IsLoaded`/`HttpGet`, `PlayerGui`, `Mouse` with all
signals, `UserInputService:IsKeyDown`、`RunService` 信号、本地数值/Color3/UDim2
`TweenService`、`HttpService:JSONEncode`/`JSONDecode`、
`Instance:Clone`, `:SetAttribute`/`:GetAttribute`, recursive
`FindFirstChild`, `TweenPosition`, child-by-name indexing (`frame.TopBar`), a
catch-all property store (`Node::misc`) so unknown property writes round-trip,
and per-service signals (`TextChatService.MessageReceived`,
`CaptureService.CaptureBegan`, …).

## Tests

```sh
./tests/run.sh                          # script assertions + pixel checks
xvfb-run -a ./tests/run.sh              # headless machines
```

`tests/pixels.luau` asserts Luau-visible behaviour (property round-trips,
identity, clicks, sandbox escapes, image URI) and `tests/run.sh` verifies
pixels in the rendered PNG: `square`, `circle`, `background`,
`shape-after-text` (shape geometry still uses the shape pipeline after text
batches), `image-atlas` (a script-written 1x1 red PNG survives
`writefile` → `getcustomasset` → decode → render), `scroll-moved-row` (a row
inside a `ScrollingFrame` paints at its post-scroll position),
`invisible-gui-hidden` and `disabled-screengui-hidden`.

The script assertions cover `CanvasPosition`/`CanvasSize` round-trips, scroll
clamping, `Draggable` dragging and the `InputBegan`/`InputChanged`/`InputEnded`
chain (including the `UserInputType`/`UserInputState` fields) via
`__test.scroll`, `__test.drag` and `__test.input`.

## Layout

| File | Purpose |
|---|---|
| `src/main.rs` | CLI, winit event loop, script/coroutine driving, click dispatch |
| `src/bindings.rs` | Luau userdata for `Drawing`/`Instance`/`Color3`/`UDim2`, globals, `task` scheduler |
| `src/instance.rs` | `Instance` tree, classes, GUI properties |
| `src/drawing.rs` | `Drawing` object store and command emission |
| `src/gui.rs` | layout walk, `UIListLayout` resolution, image emission, hit testing |
| `src/gpu.rs` | wgpu pipelines, batch replay, glyph/image atlas upload, PNG capture |
| `src/text.rs` | `fontdue` glyph atlas (Source Sans 3) |
| `src/image_atlas.rs` | PNG/JPEG decode + 2048² GUI image atlas |
| `src/roblox_api.rs` | services, signals, tweens, `spawn_listener` coroutine dispatch |
| `src/net.rs` | blocking `HttpGet` with proxy resolution |
| `src/scene.rs` | renderer-agnostic draw list (`Rect`/`Line`/`Circle`/`Polygon`/`Image`/clip) |
| `src/fs.rs` | sandboxed filesystem + `rbxasset://` resolution |
| `src/math.rs` | colors, rects, corners |

## Known limitations

- A `ScrollingFrame` without `CanvasSize` larger than its rect does not scroll
  (matches Roblox); `UIListLayout` feeds `AbsoluteContentSize` from its siblings.
- `rbxassetid://` images (e.g. IY's scrollbar) are not fetched.
- `Drawing`'s `Image` type still draws a placeholder rect; only `Instance`
  images go through the image atlas.
- Only the classes listed above render. Other `Instance.new` classes exist as
  inert nodes so scripts do not error.
- 数值、`Color3`、`UDim2` 以外的 Tween 目标属性不会插值；并行 Luau 执行和物理
  模拟尚未实现。
- `HttpGet` is synchronous, so a slow request blocks a frame.
- Rendering requires a GPU surface; there is no pure-CPU fallback. The renderer
  prefers Vulkan/Metal/DX12 (`INHALER_BACKEND=gl` forces GL).
- wgpu's EGL teardown can segfault on some NVIDIA/Wayland setups, so the process
  exits without running GPU destructors (see `main.rs`).
