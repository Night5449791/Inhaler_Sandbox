# TODO

> 已知缺失功能清单。`+` 表示计划实现，`-` 表示已拒绝/不打算做。
> 这不是变更日志——变更记录见 `UPDATES.md`。

## Rust 宿主（rust-host/）

### GUI 布局（当前最高优先级）

`rust-host/src/gui.rs` 目前实现的是简化的布局求解子集，仍与 Roblox
完整的约束求解模型有差距。已支持的求解与已知限制如下。

+ **`AutomaticSize` 仍是有限实现**：文本控件按文字估算尺寸；尚未根据任意
  子控件内容计算容器大小。
+ **`TextBounds` / `TextFits` 是近似值**：基于宿主字体测量和换行结果，尚未覆盖
  Roblox 的全部字体、富文本及文本缩放语义。
+ **缺少 `AbsoluteSize`/`AbsolutePosition` 重复定义的专门回归测试**：当前绑定
  仅保留一份定义，但还没有脚本级断言防止重复添加。

### 渲染与视觉
+ `Drawing` 的 `Image` 类型仍只画占位块；`Instance` 的 `ImageLabel`/`ImageButton`
  已支持 workspace 本地 PNG/JPEG（`rbxasset://`）。
+ `rbxassetid://` 远程资源解析（当前只支持 `getcustomasset` 的本地路径）。
+ `UIStroke.ApplyStrokeMode` 已区分 Border/Contextual；`UIGradient` 已对父对象
  背景渲染本地颜色渐变，但仍未实现完整 Roblox `ColorSequence`/
  `NumberSequence` 语义及对子对象/图像的渐变着色。
+ `TextBox` 聚焦框、光标及同一行 `SelectionStart`/`CursorPosition` 可视化已实现；
  选择跨行、多行编辑及光标定位交互仍未实现。
+ `ImageLabel.ScaleType` 的 `Fit` 和按本地图片像素大小平铺的 `Tile` 已实现；
  `Slice`、`SliceCenter`/`TileSize`、裁剪模式仍未实现。
+ `ScrollingFrame` 在画布可滚动时已绘制本地纯色滑块；`TopImage`/`MidImage`/
  `BottomImage` 贴图、自定义滚动条切片及水平/垂直滚动条 inset 仍未实现。

### 交互
+ 鼠标右/中键事件链未完整：`MouseButton2Click` 已派发并有测试，但实例尚未注册
  `MouseButton2Down`/`MouseButton2Up`；中键也仍与右键合并。
+ IY 主窗口（`Title`）拖不动：`dragMain` 的 `update()` 只处理 X 轴并约束
  `startPos.X.Offset + delta.X <= -250`，按 IY 规则 holder 贴右边时不会移动。
  宿主链路已通（`InputBegan`/`InputChanged`/身份匹配均验证过），如需真正可拖
  需要给 IY 打补丁或修改 `Holder` 初始位置，属于 IY 侧决策。

### 调度与动画
+ `task.synchronize`/`task.desynchronize` 在单线程宿主中是空操作；并行执行上下文
  尚未实现。
+ 协程错误目前用 `warn('task error: …')` 打到 stderr，没有回传给脚本或
  `ScriptContext.Error`。

### Roblox API 缺口（IY 及类似脚本所需）
+ `Players:GetPlayers` 返回假玩家列表（含 `Character`/`Team`），IY 的
  `;fly`、`;goto player` 等命令依赖它。
+ `Humanoid:Move`/`MoveTo`、`RootPart.CFrame` 位置模拟（空操作）。
+ `SoundService`/`Sound:Play` 空实现→可加真实音频（rodio）。
+ `game:HttpGet` 的返回值是同步阻塞的，缺少超时/取消与异步版本语义。
+ `SurfaceGui`/`BillboardGui`/`Adornee`。
+ `UIScale` 对 Drawing 层的应用（目前只影响 GUI 树）。
+ `Instance.Name` 的修改未触发 `Changed`/`GetPropertyChangedSignal` 之外的子节点
  查找失效问题（按名字缓存的话会出问题，目前每次线性查找所以正确但慢）。

### 稳定性与性能
+ 每帧重建顶点缓冲 → 改为持久缓冲 + 部分更新（当前 IY 全量 GUI 每帧
  ~50% CPU，release 构建会好但仍高）。
+ 图片图集满至 GPU 纹理上限时无法卸载/回收旧条目。
+ release 构建作为默认发布目标 + `cargo build --release` 在 CI 里跑测试。
+ EGL 混载问题：确认在纯 Wayland（非 XWayland）会话下 winit/wgpu 选择原生
  Wayland 后端（当前 DISPLAY=:0 强制走 X11）。
+ `INHALER_DEBUG_CREATE` 等调试环境变量散落在 `bindings.rs`，应统一到一个
  `debug` 模块或直接删除。

### 测试
+ 交互自动化：注入完整的多键/光标移动时序并覆盖与真实窗口事件循环的差异
  （目前 `__test.type`、`__test.mouse` 和带 Delta 的 `__test.input` 可测基础路径）。
+ IY 命令级测试：`;cmds`、`;guiscale`（已有）、`;fly` 输入后断言 GUI 状态变化。

## 纯 Luau 执行器（src/ + dist/）
+ `filtergc` 的 `ConstantCount` 支持（文档已声明忽略，如需补齐再实现）。
+ `getscriptclosure` 在 Roblox 客户端中对 `bytecode` 源的兼容性验证
  （需要 roblox-mcp 连接真实客户端）。
+ 实机验证：`roblox-mcp` 客户端连接后跑 `shared.InhalerExecutor.selftest()`，
  并对照 README 限制清单更新实测行为。

- `saveinstance`/`getspecialinfo`/`setnonreplicatedproperty`/`isluau`/
  `gettenv`/`trampoline_call`：规格明确排除，永不实现。
- Roblox 物理引擎模拟（宿主只做 2D GUI/Drawing 渲染，不做 3D 世界）。
- 完整 Roblox 客户端复刻（DataModel/网络/复制）。
- SDL2 后端（已被 Rust+wgpu 宿主取代，已删除）。
