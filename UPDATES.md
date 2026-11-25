# UPDATES

## 1.1.40

### [Rust host]

- **补全 GetService 模拟**：`rust-host/src/bindings.rs` 为表型服务补齐 `Name`/`ClassName`/
  `IsA`/`GetChildren`/`FindFirstChild`/`WaitForChild`/属性与标签等 Instance 通用 API，
  并缓存服务对象保证身份稳定；`Workspace` 现在映射到真实的 `workspace` 全局。
- **补齐服务专属 API**：`CollectionService`、`Debris`、`ContentProvider`、`HttpService`
  增加 `GetTagged`/`AddItem`/`PreloadAsync`/`RequestAsync`；`rust-host/src/instance.rs`
  让服务节点保留真实类名，`IsA` 能识别它们。
- **新增回归测试**：`rust-host/tests/services.luau` 与 `rust-host/tests/run.sh` 校验服务
  身份、类名、通用 API 与专属方法。

## 1.1.39

### [Executor]

- **提升 UNC 覆盖率到 73/83**：`test/unc_runner.luau` 补齐 CoreGui/Character 脚本夹具、
  原始元表与只读状态模拟、连接对象、字体编号和帧间隔等宿主缺口。
- **补齐加密能力**：`src/70_crypto.luau` 新增真实 AES-256-CBC 与 SHA-384/512/SHA3
  长度的确定性模拟摘要；`src/30_http.luau` 的 `request` 提供模拟 200 响应。
- **修正闭包与引用语义**：`src/40_closures.luau` 的 `clonefunction`/`newcclosure` 返回
  独立闭包，`iscclosure`/`islclosure`/`isexecutorclosure` 识别原生与模拟闭包；
  `src/50_instances.luau` 的 `cloneref` 返回转发代理，`compareinstances` 能识别它。
- **修正缓存与判等**：`src/90_libs.luau` 的 `cache.invalidate` 接受 nil；
  `src/99_finalize.luau` 更新对应 selftest 断言。

## 1.1.38

### [Executor]

- **重定位为独立 Luau 执行器模拟器**：`src/00_core.luau` 的 `identifyexecutor()` 现在返回
  `Standalone Luau Executor Simulator` 及自身版本；同步更新 `src/99_finalize.luau`、
  `test/standalone.luau`、`build.js`、`README.md`、`AGENTS.md` 与 CI 文案。
- **扩充加密与压缩能力**：`src/70_crypto.luau` 新增 SHA-1、MD5 哈希、LZ4 存储块压缩
  与 `crypt.base64_encode`/`base64_decode` 别名。
- **补齐反射与脚本行为**：`src/10_env.luau` 修正 `getupvalue` 返回值、`debug.getinfo` 字段
  与 `getgc` 类型守卫；`src/20_fs.luau` 的 `loadfile` 直接返回 chunk；
  `src/30_http.luau` 的 `WebSocket.connect` 提供模拟 socket。

## 1.1.37

### [Executor]

- **补全 CapsLock KeyCode**：Obsidian 的按键映射表把该枚举作为表键。

## 1.1.36

### [Executor]

- **补全 KeyCode 修饰键**：新增 `RightAlt`/`RightControl`，Obsidian 的按键选择器可完成初始化。

## 1.1.35

### [Executor]

- **补全 Color3:ToHex**：Obsidian 的节流色值校验调用它，宿主返回 `#RRGGBB` 字符串。

## 1.1.34

### [Executor]

- **补全 FindFirstAncestorOfClass**：Obsidian 用它定位窗口所属的 ScreenGui 祖先。

## 1.1.33

### [Executor]

- **补全 QueryDescendants**：Obsidian 用它按类型筛选控件，宿主先按全部后代返回。

## 1.1.32

### [Executor]

- **补全 UserInputService 窗口焦点信号**：`WindowFocused`/`WindowFocusReleased` 供 Obsidian 跟踪焦点状态。

## 1.1.31

### [Executor]

- **补全 RunService 的渲染步进绑定**：`BindToRenderStep`/`UnbindFromRenderStep` 提供空实现，Obsidian 的鼠标逻辑可完成初始化。

## 1.1.30

### [Executor]

- **补全 Teams 服务的 ChildAdded/ChildRemoved 信号**：Obsidian 库用它跟踪队伍变化。

## 1.1.29

### [Executor]

- **修复 UIPadding 属性类型**：`PaddingTop/Bottom/Left/Right` 现在接受 UDim/UDim2、数字或表，Obsidian 库的布局不再因 userdata 转 number 失败。

## 1.1.28

### [Executor]

- **补充 DescendantRemoving 信号**：Obsidian 库在挂载 ScreenGui 时会连接它，模拟宿主现在提供该信号。

## 1.1.27

### [Executor]

- **补全 GuiService.GetErrorType**：真实 GUI 的模糊检查调用它，宿主返回中性值避免加载中断。

## 1.1.26

### [Executor]

- **补充 Destroying 信号**：真实 GUI 用它清理属性同步连接，模拟宿主现在提供可连接的 `Destroying`。

## 1.1.25

### [Executor]

- **补全 TextService.GetTextBoundsAsync**：宿主返回近似的文本尺寸向量，真实 GUI 的文字排版不再因 nil 中断。

## 1.1.24

### [Executor]

- **支持 BindableEvent**：宿主实例新增 `Fire` 方法和 `Event` 信号，真实 Inhaler 的 Friends/Targets 更新事件可正常连接与触发。

## 1.1.23

### [Executor]

- **补全 make_signal 的 Once 方法**：tween 的 `Completed` 等由宿主通用信号工厂创建的信号也支持一次性回调。

## 1.1.22

### [Executor]

- **新增信号的 Once 方法**：真实 Inhaler GUI 用 `Completed:Once` 做 tween 清理，模拟宿主现在支持只触发一次的回调。

## 1.1.21

### [Executor]

- **修复 UDim2.fromOffset/fromScale 无参调用**：补 0 默认值，匹配 Roblox 行为，覆盖真实 GUI 的空构造写法。

## 1.1.20

### [Executor]

- **修复 UDim2.new 参数处理**：支持 0/2/4 个参数并补默认值，真实 GUI 里的 `UDim2.new()` 不再因 nil 转 number 失败。

## 1.1.19

### [Executor]

- **补充 ScreenGui 的 MouseMoved 信号**：真实 Inhaler GUI 在加载时会连接它，模拟宿主现在提供可连接的信号对象。

## 1.1.18

### [Executor]

- **补全宿主 Color3 色彩转换**：新增 `Color3:ToHSV()`，并把错误的 `Color3.fromHSV` 别名改成真正的 HSV 转 RGB，真实 Inhaler GUI 在模拟宿主里可继续加载。

## 1.1.17

### [Executor]

- **修复无头渲染截图红蓝通道互换**：`gpu.rs` 的截图回读在 `Bgra8*` 表面格式下交换 R/B，像素断言在软件 Vulkan 后端也能通过。

## 1.1.16

### [Rust host]

- **修复 Infinite Yield 窗口拖动**：`InputObject.Position`/`Delta` 使用可运算的
  `Vector3`，并为 `CurrentCamera.ViewportSize` 提供当前宿主视口尺寸。
- 新增真实 IY 标题栏拖动集成测试（存在 `workspace/iy.luau` 时由宿主测试脚本运行）。

## 1.1.15

### [Rust host]

- **修复脚本 GUI 拖动**：鼠标按键与移动使用正确、稳定的 `InputObject` 身份；
  实例和 `UserInputService` 收到同一移动对象，并支持 `UserInputState` Enum 与
  `InputObject.Changed` 释放通知。
- 集成测试模拟脚本拖动处理器并断言窗口内 GUI 位置确实更新。

## 1.1.14

### [Rust host]

- **为每个 `ScreenGui` 创建独立原生窗口**（`rust-host/src/main.rs`、
  `gui.rs`）：首个 GUI 使用主窗口，其余 GUI 各自开窗，并按所属 GUI 分离绘制和鼠标命中；
  运行时新增或销毁 `ScreenGui` 会同步窗口。截图模式保持单窗合成。
- 增加多 GUI 窗口集成测试并更新宿主说明。验证：`cargo fmt`、`cargo check`、
  `cargo test`、`bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.13

### [Rust host]

- 为 `UIListLayout` 添加宿主像素断言，验证 `LayoutOrder` 排序与水平居中对齐。
- 验证：`bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.12

### [Rust host]

- **修正 RunService 逐帧事件参数**：`RenderStepped`/`Heartbeat` 只传递帧间隔，
  `Stepped` 传递累计时间与帧间隔；宿主集成测试覆盖各事件的参数形状。
- 任务队列排空失败时记录明确错误，不再静默回退为无待处理任务。
- 验证：`cargo fmt --all -- --check`、`cargo check`、`cargo test`、
  `bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.11

### [Rust host]

- **补齐本地调度与动画子集**（`rust-host/src/roblox_api.rs`、`bindings.rs`、
  `main.rs`）：TweenService 按帧插值支持数值、Color3、UDim2，并实现常用
  EasingStyle/EasingDirection、延迟、重复与反向播放；PlaybackState 和
  Completed 在完成或取消时可靠更新/派发。RenderStepped 在每个渲染帧调用，
  已连接监听时空闲场景也持续运行。
- `task.defer` 改为排队执行，`task.delay`/`task.defer`/等待协程可由
  `task.cancel` 取消；单线程宿主中的 `task.synchronize` 与
  `task.desynchronize` 为空操作。
- 新增调度器与 TweenService 单元/宿主集成测试（`rust-host/src/bindings.rs`、
  `rust-host/src/roblox_api.rs`、`rust-host/src/main.rs`、
  `rust-host/tests/scheduler.luau`、
  `rust-host/tests/run.sh`、`rust-host/README.md`）。版本号更新于
  `src/00_core.luau`，并同步更新 `TODO.md` 与本变更记录。验证：`cargo fmt`、
  `cargo check`、`cargo test`、`bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.10

### [Rust host]

- **补齐本地键鼠输入与实例查询**（`rust-host/src/main.rs`、`bindings.rs`、
  `roblox_api.rs`、`instance.rs`）：鼠标 `Move`/`Button1Down` 和键盘 `KeyDown`
  按事件派发；映射支持的 winit 键到 `Enum.KeyCode`。`__test.type` 可驱动键盘
  信号和聚焦文本框，`__test.input` 的 `Delta` 按光标位移更新。
- `FindFirstChildWhichIsA` 支持直接子项、可选递归搜索及抽象类层级；增加本地
  键鼠与实例查询回归断言（`rust-host/tests/pixels.luau`）。验证：`cargo fmt`、
  `cargo check`、`cargo test`、`bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.9

### [Rust host]

- **补齐本地 GUI 视觉子集**（`rust-host/src/gui.rs`、`instance.rs`、
  `bindings.rs`、`main.rs`）：UIStroke 支持 Border/Contextual 模式，UIGradient
  渲染父对象背景的颜色渐变；聚焦 TextBox 绘制焦点框、光标与单行选择；
  ImageLabel 的 Fit 保持比例居中、Tile 按本地图片像素尺寸平铺；可滚动时绘制
  ScrollingFrame 滚动滑块。没有新增远程资源访问。
- 新增针对属性与像素的回归断言（`rust-host/tests/pixels.luau`、
  `rust-host/tests/run.sh`）。Slice、SliceCenter/TileSize、自定义滚动条贴图
  与完整的 Roblox 渐变序列语义仍未实现。验证：`cargo fmt`、`cargo test`、
  `bash rust-host/tests/run.sh`。

## 1.1.8

### [Rust host]

- **完善 GUI 布局求解**（`rust-host/src/gui.rs`、`instance.rs`、`bindings.rs`、
  `main.rs`）：布局位置独立存入 `Node::layout`，脚本读写的 `Position` 保持原值；
  增加视口感知的列表/网格布局、排序、填充、尺寸约束、文本自动尺寸与边界查询，
  并让绝对属性使用实际视口。
- **统一绘制与交互几何**（`gui.rs`）：普通 GUI 对象支持 `ClipsDescendants`；
  `UIScale` 对绘制、命中测试和绝对矩形保持一致；文字描边随字号缩放。
- **扩展图集容量**（`text.rs`、`image_atlas.rs`、`gpu.rs`）：图集有界扩容并更新
  纹理，避免字形图集满载时清空旧内容；图片图集满载时保留已有像素并明确记录错误。
- 增加布局、图集容量及 `Drawing` 几何回归测试。验证：`cargo test`、
  `bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.7

### [Rust host]

- **滚动可用**（`rust-host/src/gui.rs`、`instance.rs`、`main.rs`、`bindings.rs`）：
  `CanvasPosition`/`CanvasSize` 现在是真实属性（返回/接收 `UDim2`）；渲染时
  `ScrollingFrame` 子元素按 `CanvasPosition` 偏移，命中测试同样跟随偏移；
  鼠标滚轮滚动光标下最内层的可滚动帧，并按画布范围夹紧。
- **修复 `UIListLayout.AbsoluteContentSize` 恒为 0**（`bindings.rs`）：布局对象
  现在统计它实际排布的兄弟节点，IY 的 `CMDsF.CanvasSize` 从 0 变成 8860，
  443 条命令因此可以滚动。
- **拖拽可用**（`main.rs`、`bindings.rs`、`instance.rs`）：
  - 新增 `Frame.Draggable` 属性，按住左键拖动时帧跟随光标；
  - `ScrollingFrame` 支持按下拖动平移画布；
  - 新增 `InputObject` 链路：`InputBegan`/`InputChanged`/`InputEnded` 会同时派发到
    光标下的实例和 `UserInputService`，并带 `UserInputType`/`UserInputState`；
  - 鼠标捕获：按下后即使光标离开原元素，事件仍投递给该元素（Roblox 行为）；
  - 同一次拖拽复用同一个 `InputObject` 表，`input == dragInput` 身份比较可用
    （IY 的 `dragMain` 依赖它）。
- 实例 `Connect` 现在接受 `InputChanged`、`InputEnded`、`Changed`、`MouseEnter`、
  `MouseLeave`。
- 新增 `tests/pixels.luau` 断言：`CanvasPosition`/`CanvasSize` 往返、滚动夹紧、
  `Draggable` 拖动、输入链路与状态字段；`tests/run.sh` 增加
  `scroll-moved-row` 像素断言（滚动 50px 后该行出现在新位置）。
- 版本号更新（`src/00_core.luau`）；验证：`bash rust-host/tests/run.sh`、
  `node test/run.js`、`tests/infiniteyield.luau`、`examples/iy_open.luau`、
  `examples/iy_command.luau`。

## 1.1.6

### [Rust host]

- **属性写入触发 `Changed`**（`rust-host/src/bindings.rs`、`main.rs`）：所有
  `Instance` 属性 setter 在写入后把实例 id 放进 `__inhaler_prop_changed` 队列，
  宿主在脚本让出后统一派发 `Changed`（`GetPropertyChangedSignal` 也指向它）。
  之前 `Scale:GetPropertyChangedSignal("Scale")` 等监听永远不会触发。
- **`IsA()` 支持抽象类**（`rust-host/src/instance.rs`）：`Instance`、
  `GuiObject`、`GuiBase2d`、`GuiButton`、`GuiLabel`、`UIComponent` 现在按类层级
  返回 true。IY 的 `if v:IsA("GuiObject")` 刷新循环此前被整段跳过。
- **`TextBox:CaptureFocus()`/`:ReleaseFocus()` 生效**（`bindings.rs`、`main.rs`）：
  改为排队请求，由宿主触发 `Focused`/`FocusLost` 监听，与鼠标点击路径一致。
  修复 `FocusLost:Fire(true)` 时 IY 因 `IsFocused()` 为 false 而清空命令栏、随后
  `Scale.Scale` 变化、`ScaledHolder.Size` 变成 `1/1.5` 导致主窗口被挤出屏幕的问题。
- **新增全局 `warn`**（`bindings.rs`）：Luau 标准库不提供，脚本（含 IY）会直接调用。
  `task.__drain` 的协程错误改用 `warn('task error: …')` 输出到 stderr。
- `examples/iy_command.luau` 改为执行真实命令 `;guiscale 1.5`，并断言
  `guiScale`、`UIScale.Scale` 与 `IY_FE.iy` 里的 `"guiScale":1.5`。
- `rust-host/README.md` 重写：HTTP/代理、图片图集与 `rbxasset://` 解析、
  `ScrollingFrame` 强制裁剪、协程调度器、`Rect`、7 条像素断言、`IsA`/`Changed`。
- 版本号更新（`src/00_core.luau`）；验证：`bash rust-host/tests/run.sh`、
  `node test/run.js`、`tests/infiniteyield.luau`、`examples/iy_open.luau`、
  `examples/iy_command.luau`。

## 1.1.5

### [Rust host]

- **真实 HTTP**（`rust-host/src/net.rs`）：`game:HttpGet`、`game:HttpGetAsync`、
  `HttpService:GetAsync` 现在通过 `ureq` 发起真实请求，支持
  `INHALER_HTTP_PROXY` / `HTTPS_PROXY` / `HTTP_PROXY` / `ALL_PROXY`，未配置时
  自动探测 `127.0.0.1:7890` 并在失败后回退直连。修复 IY 资源下载写入 0 字节
  PNG、`IY_FE.iy` 只能保存空内容的问题。
- **GUI 图片渲染**（`rust-host/src/image_atlas.rs`、`gpu.rs`、`gui.rs`）：
  `getcustomasset` 返回的 `rbxasset://` 路径会从 workspace 读取并解码 PNG/JPEG，
  打包进独立图片图集后用第二条纹理管线绘制；移除了原来的半透明灰色占位块。
  滚动条等仅提供 `rbxassetid://` 的资源仍不显示。
- **字体替换**（`rust-host/src/text.rs`）：内置字体从 DejaVuSans 换成
  Source Sans 3，字符宽度接近 Roblox 的 SourceSansPro，IY 的
  `discord / support / help` 等长命令不再被截断。
- `ScrollingFrame` 创建时强制 `ClipDescendants`，避免 IY 的离屏滚动内容
  溢出到整个视口。
- 新增 `Rect` 数据类型（`Rect.new(min,max)` / `Rect.new(x,y,w,h)`）。
- 主脚本改为在 Luau 协程中执行，`task.wait` 可以真正让出到帧循环；
  screenshot 模式会持续驱动协程直到目标帧数。
- 图片管线加入像素回归断言（脚本写入 1x1 PNG → `getcustomasset` → 渲染）。
- 版本号更新（`src/00_core.luau`）；验证：`bash rust-host/tests/run.sh`、
  `node test/run.js`、`tests/infiniteyield.luau`。

## 1.1.4

### [Rust host]

- `ScreenGui.Enabled=false` 会隐藏整个界面树；不可见或已禁用的界面也不会参与命中测试。
- 宿主窗口设为固定尺寸且不可调整；补充不可见控件和禁用 `ScreenGui` 的像素回归测试。

## 1.1.3

### [Rust host]

- **优化 GPU 帧渲染**（`rust-host/src/gpu.rs`）：形状和纹理顶点/索引缓冲区改为持久复用，
  容量不足时按二次幂扩容，帧间只写入数据，不再反复创建缓冲区。
- 修复 shape/image 管线切换状态：文本与形状交替绘制时，在每次管线切换后重新绑定对应
  的顶点/索引缓冲，避免切回 shape 后误用 image 管线。
- 字形图集仅在新增/重建字形时上传；补充“文字后绘制形状”的像素回归断言。
- 文本换行按字形实际宽度计算，长单词按字符拆分，避免估算宽度造成的过早换行和文本框裁切。
- 版本号更新（`src/00_core.luau`）；验证：`bash rust-host/tests/run.sh`、`node test/run.js`。

## 1.1.2

### [Rust host]

- **修复渲染 z 顺序错乱**（`rust-host/src/gpu.rs`）：此前所有 shape 先画、所有
  文字/图片后画，两个管线各自整批提交，导致 GUI 文字被相邻行的背景覆盖
  （IY 命令列表文字重叠）。现在每条 `DrawCommand` 生成一个 `Batch` 记录其在
  shape/image 顶点缓冲中的范围，按指令顺序交替重放，背景永远盖不住后画的文字。
- **修复颜色双重 sRGB 编码**：clear 颜色与 shader 输出统一线性化，
  `Color3.fromRGB(240,40,40)` 渲染后像素精确读回 (240,40,40)。
- **补齐交互层**（`rust-host/src/main.rs`）：
  - TextBox 焦点：点击聚焦、Esc 释放（再按 Esc 退出）、键盘输入路由到聚焦框、
    回车触发 `FocusLost(true)`、退格/空格/字符写入。
  - `IsFocused`/`CaptureFocus`/`ReleaseFocus` 方法；`HostState.focused` 由宿主
    真实焦点状态驱动。
  - hover 追踪：`MouseEnter`/`MouseLeave` 随光标跨边界触发。
  - 修复 `Signal:Fire` 把 self 表传给监听者的问题（现在只传 payload）。
- **渲染后端选择**：默认 Vulkan/Metal/DX12，避开 NVIDIA + XWayland 下 EGL/GL
  的 swapchain 损坏；可用 `INHALER_BACKEND=gl|vulkan|all` 覆盖。
  GPU 适配器改用 `HighPerformance`。
- 清理：删除未使用的 `install_misc_extras_stub`，消除全部编译警告。
- 新增 `TODO.md`（简体中文，`+`/`-` 清单格式）。
- 测试：`bash rust-host/tests/run.sh`（脚本断言 + 三点像素断言）与
  `tests/infiniteyield.luau` 全绿；新增重叠 TextLabel 渲染顺序验证。

## 1.1.1

### [Rust host]

- **Infinite Yield v6.4 loads and renders** (13,449 lines, no script errors).
  Added the API surface it needs:
  - On-demand `Enum` categories/items with `:GetEnumItems()`.
  - `Vector2`/`Vector3` userdata with arithmetic (`+ - * /`), `TweenInfo`.
  - `workspace` global with `CurrentCamera`, gravity fields and signals.
  - `Mouse` object (all signals), `UserInputService:IsKeyDown`, `RunService`
    signals, instant-apply `TweenService:Create` with `Completed` firing.
  - `HttpService:JSONEncode`/`JSONDecode` (Luau-side implementation).
  - `Instance:Clone` (deep copy), `SetAttribute`/`GetAttribute`, recursive
    `FindFirstChild`, `TweenPosition`, child-by-name indexing via a `__index`
    fallback, and a catch-all property store so unknown property writes
    round-trip (`LayoutOrder`, `SortOrder`, …).
  - `LocalPlayer` with character tree, lifecycle signals (`CharacterAdded`,
    `Chatted`, `Idled`, …) and `PlayerGui`; per-service signal tables
    (`TextChatService`, `CaptureService`, …).
- Fixed a `RefCell` double-borrow panic in the tween `Completed` path.

## 1.1.0

### [Rust host]

- Added `rust-host/`: a Rust binary that embeds Luau via `mlua` and renders
  with wgpu, the "layer 2" runtime where `Instance` and `Drawing` are real host
  objects instead of Luau tables.
  - `Instance.new` with a real parent/child tree; `Frame`, `TextLabel`,
    `TextButton`, `TextBox`, `ImageLabel`, `ScreenGui`, `ScrollingFrame`,
    `UICorner`, `UIPadding`, `UIListLayout`, `UIStroke`, `UIScale` and more.
  - `Drawing.new` with `Line`, `Square`, `Circle`, `Triangle`, `Quad`,
    `Polygon`, `Arc`, `Text`, `Image` — all painted by the GPU each frame.
  - Click events (`MouseButton1Click`/`Activated`) with hit testing against
    button rects, `ZIndex` and scroll clips.
  - Sandboxed filesystem rooted at `../workspace` (`readfile`, `writefile`,
    `appendfile`, `listfiles`, `loadfile`, `dofile`, `getcustomasset`,
    `getworkspace`); absolute paths and `..` escapes are rejected.
  - `Color3`/`Vector2`/`UDim2`/`Enum` userdata, `game:GetService` returning real
    instances, `task` shims, `getgenv`.
  - Headless `shot` mode that writes a PNG, with correct sRGB handling so
    pixels match authored `Color3.fromRGB` values exactly.
- Added `tests/pixels.luau` (script-level assertions incl. the Luau
  `Integer`/`Number` property-write regression) and `tests/run.sh`
  (pixel verification). All green on both `dev` and `release` builds.

## 1.0.2

### [Executor]

- **Runs standalone in the plain Luau CLI.** The module now loads with no
  Roblox globals: `shared` falls back to a private table, `warn` to a
  `print('[WARN] …')` shim, `task.spawn/defer/wait` to coroutines, and
  `Color3`/`Vector2` to plain tables.
- Replaced every direct `game`, `script`, `Instance.new` and `task.*` reference
  with safe accessors (`InhalerExecutor.game/service/script/newInstance`).
  `getinstances`, `getobjects`, `getscripts`, `getgc`, `gethui`,
  `get_current_actor` and `gethwid` now return neutral values outside Roblox.
- Fixed `InhalerExecutor.run()`: it previously indexed a multiple-return call
  (`new(options)[1]`), which is `nil` in Luau. It now binds the result, injects
  globals when `_G` is writable, and otherwise passes the environment to the
  chunk as a vararg.
- Hardened argument validation so non-table inputs return `false`/`0` instead
  of raising (`getconnectionfunction`, `getconnectionthread`,
  `isconnectionenabled`, `setconnectionenabled`, `isluaconnection`,
  `getproximitypromptduration`, `setproximitypromptduration`,
  `fireclickdetector`, `firesignal`, `fireproximityprompt`, `request`,
  `setscriptable`, `getsenv`, `setreadonly`, `restoreclosure`,
  `restorefunction`, `restoreproto`, `setstackhidden`, `getcallstack`,
  `validlevel`, `create_comm_channel`).
- Added `test/standalone.luau` (no Roblox globals) and made `test/run.js` run
  both the standalone and the stubbed passes.

## 1.0.1

### [Executor]

- Fixed alias resolution: aliases are now applied before auto-stubs, so
  `hookfunc`, `clonefunc`, `getprops`, `console*` and the other 60+ alias names
  resolve to real implementations instead of returning-nil stubs.
- Kept spec-required distinct function objects for `clonefunc`, `clonereference`,
  `hookfunc`, `set_clipboard`, `get_thread_identity` and `toclipboard`.
- Added real `sethiddenprop`/`set_hidden_property` implementations and
  `isscriptable`/`setscriptable` flag tracking; selftest covers both.
- `isourclosure` now aliases `is_delta_closure`; `checkclosure` no longer treats
  hooks/replacements as executor closures.
- `restoreclosure` also clears hook state. Added `getconstants`/`environment`
  support and `IgnoreExecutor` handling to `filtergc`.
- Implemented `getgc(true)` collection (functions, userdata, optional tables),
  `getupvalues`, `getinfo`, `getscriptclosure`, `getscriptbytecode` (compiled
  closure bytes when available), `decompile` (`script.Source`),
  `getfunctionbytecode`/`getfunctionhash`, `getscriptsthatrun`, `getluastate`,
  `getactorstates` and `getcustomasset`.
- Fake `Signal` gains `Defer`, `Thread`, `LastArgs`, connection listing and
  enable/disable support; `LuaStateProxy` exposes `Execute` and `Event`.
- `Drawing` adds `Polygon`, `Rotation`, `Corner`, and false-valued property
  reads no longer collapse to `nil`.
- `bit.arshift` handles negative shifts; `Regex` validates patterns and returns
  `Status()` errors instead of silently matching.
- `hmacSha256` uses raw digest bytes; `crypt.hmac` output now matches standard
  HMAC-SHA256.
- `install()` tracks added globals and debug extensions and restores both on
  `uninstall()`; `new()` marks its environment for closure classification.
- Build/test hardening: `build.js` compiles to a temp file before replacing
  `dist`, `test/run.js` always rebuilds, and the selftest now covers connection
  control and `LuaStateProxy`.

## 1.0.0

### [Executor]

- Initial fake Delta `1.0.745.1142` surface: 265 functions, 23 tables, 3 values.
- Added `new/install/uninstall/run`, non-destructive default install, capability
  reporting, and `selftest()`.
- Added pure-Luau Base64, `bit` (bit32-backed), SHA-256/HMAC-SHA256 `crypt`,
  virtual filesystem, HTTP wrapper, fake `Drawing`, `Signal`, `Duration`,
  `Stopwatch`, `Regex`, `RakNet`, `pibble`, `server` and misc executor helpers.
- Added `build.js` (zero-dependency concatenation + `luau-compile` validation)
  and `test/run.js` offline selftest.
