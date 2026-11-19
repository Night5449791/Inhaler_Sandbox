//! Host entry point.
//!
//! Runs a Luau chunk, then renders `Drawing` objects and script-created GUI
//! instances each frame.
//!
//! ```text
//! inhaler_host run  script.luau [--workspace DIR]
//! inhaler_host shot script.luau --out frame.png [--frames 3]
//! ```

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use mlua::prelude::*;
use winit::application::ApplicationHandler;
use winit::event::{ElementState, MouseButton, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop};
use winit::window::{Window, WindowId};

use inhaler_host::bindings::{self, HostState, Shared};
use inhaler_host::fs::Workspace;
use inhaler_host::gpu::Renderer;
use inhaler_host::gui::{self, GuiRenderer};
use inhaler_host::instance::{Class, InstanceId};
use inhaler_host::math::{Color, Rect};
use inhaler_host::scene::DrawList;

struct Options {
    script: String,
    workspace: Option<String>,
    screenshot: Option<String>,
    frames: u32,
    width: u32,
    height: u32,
}

struct GuiWindow {
    screen: InstanceId,
    window: Arc<Window>,
    renderer: Renderer,
}

fn parse_args() -> Result<Options, String> {
    let mut args = std::env::args().skip(1).peekable();

    let Some(command) = args.next() else {
        return Err(usage());
    };

    let mut script = None;
    let mut workspace = None;
    let mut screenshot = None;
    let mut frames = 3u32;
    let mut width = 1280u32;
    let mut height = 720u32;

    match command.as_str() {
        "run" | "shot" => {
            if command == "shot" {
                frames = 3;
            }
        }
        "--help" | "-h" | "help" => return Err(usage()),
        other => {
            // Allow `inhaler_host script.luau` directly.
            script = Some(other.to_string());
        }
    }

    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--workspace" | "-w" => workspace = args.next(),
            "--out" | "-o" => screenshot = args.next(),
            "--frames" | "-f" => frames = args.next().and_then(|v| v.parse().ok()).unwrap_or(3),
            "--width" => width = args.next().and_then(|v| v.parse().ok()).unwrap_or(1280),
            "--height" => height = args.next().and_then(|v| v.parse().ok()).unwrap_or(720),
            "--help" | "-h" => return Err(usage()),
            other if script.is_none() => script = Some(other.to_string()),
            other => return Err(format!("unexpected argument: {other}\n\n{}", usage())),
        }
    }

    let Some(script) = script else {
        return Err(usage());
    };

    Ok(Options {
        script,
        workspace,
        screenshot,
        frames,
        width,
        height,
    })
}

fn usage() -> String {
    concat!(
        "inhaler_host — Luau host that renders Drawing objects and script GUIs\n\n",
        "USAGE:\n",
        "  inhaler_host run <script.luau> [options]\n",
        "  inhaler_host shot <script.luau> --out <frame.png> [--frames N]\n\n",
        "OPTIONS:\n",
        "  -w, --workspace DIR   filesystem root for readfile/writefile (default: ../workspace)\n",
        "  -o, --out PATH        write a PNG screenshot and exit (headless friendly)\n",
        "  -f, --frames N        frames to render before the screenshot (default 3)\n",
        "      --width N         window width (default 1280)\n",
        "      --height N        window height (default 720)\n",
        "  -h, --help            show this message\n"
    )
    .to_string()
}

fn keyboard_event_details(key: &winit::keyboard::Key) -> Option<(String, String)> {
    use winit::keyboard::{Key, NamedKey};

    match key {
        Key::Character(text) => {
            let event_text = text.to_string().to_ascii_lowercase();
            let key_code = match text.as_str() {
                " " => "Space".to_string(),
                "0" => "Zero".to_string(),
                "1" => "One".to_string(),
                "2" => "Two".to_string(),
                "3" => "Three".to_string(),
                "4" => "Four".to_string(),
                "5" => "Five".to_string(),
                "6" => "Six".to_string(),
                "7" => "Seven".to_string(),
                "8" => "Eight".to_string(),
                "9" => "Nine".to_string(),
                _ if text.len() == 1 && text.as_bytes()[0].is_ascii_alphabetic() => {
                    text.to_ascii_uppercase()
                }
                _ => text.to_string(),
            };
            Some((key_code, event_text))
        }
        Key::Named(named) => {
            let key_code = match named {
                NamedKey::Escape => "Escape",
                NamedKey::Enter => "Return",
                NamedKey::Backspace => "Backspace",
                NamedKey::Space => "Space",
                NamedKey::Tab => "Tab",
                NamedKey::Shift => "LeftShift",
                NamedKey::Control => "LeftControl",
                NamedKey::Alt => "LeftAlt",
                NamedKey::ArrowUp => "Up",
                NamedKey::ArrowDown => "Down",
                NamedKey::ArrowLeft => "Left",
                NamedKey::ArrowRight => "Right",
                NamedKey::Delete => "Delete",
                NamedKey::F1 => "F1",
                NamedKey::F2 => "F2",
                NamedKey::F3 => "F3",
                NamedKey::F4 => "F4",
                NamedKey::F5 => "F5",
                NamedKey::F6 => "F6",
                NamedKey::F7 => "F7",
                NamedKey::F8 => "F8",
                NamedKey::F9 => "F9",
                NamedKey::F10 => "F10",
                NamedKey::F11 => "F11",
                NamedKey::F12 => "F12",
                _ => return None,
            };
            Some((key_code.to_string(), key_code.to_ascii_lowercase()))
        }
        _ => None,
    }
}

/// Resolves the default workspace: `../workspace` relative to this crate.
fn default_workspace() -> std::path::PathBuf {
    let manifest = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    manifest.join("..").join("workspace")
}

struct App {
    options: Options,
    cursor: (f64, f64),
    /// Instance id of the focused TextBox, if any.
    focused: Option<u32>,
    /// Element currently under the cursor, for MouseEnter/MouseLeave.
    hovered: Option<u32>,
    /// Element that captured the current mouse press (keeps receiving input
    /// until the button is released, like Roblox's mouse capture).
    captured_input: Option<u32>,
    /// Reused mouse-button `InputObject` for the active press.
    drag_input: Option<LuaTable>,
    /// Reused mouse-movement `InputObject`; instance and service listeners share it.
    movement_input: Option<LuaTable>,
    window: Option<Arc<Window>>,
    renderer: Option<Renderer>,
    gui_windows: HashMap<WindowId, GuiWindow>,
    closed_gui_windows: HashSet<InstanceId>,
    primary_screen: Option<InstanceId>,
    active_screen: Option<InstanceId>,
    shared: Shared,
    lua: Option<Lua>,
    /// Entry coroutine for the script, so `task.wait` can yield to the frame loop.
    main_thread: Option<mlua::Thread>,
    /// True while the script's coroutine (or its `task` queue) has work left.
    script_pending: bool,
    frames_rendered: u32,
    last_redraw: Option<std::time::Instant>,
    elapsed_time: f64,
    last_error: Option<String>,
}

impl App {
    fn new(options: Options, shared: Shared) -> Self {
        Self {
            options,
            cursor: (0.0, 0.0),
            focused: None,
            hovered: None,
            captured_input: None,
            drag_input: None,
            movement_input: None,
            window: None,
            renderer: None,
            gui_windows: HashMap::new(),
            closed_gui_windows: HashSet::new(),
            primary_screen: None,
            active_screen: None,
            shared,
            lua: None,
            main_thread: None,
            script_pending: false,
            frames_rendered: 0,
            last_redraw: None,
            elapsed_time: 0.0,
            last_error: None,
        }
    }

    fn run_script(&mut self) -> Result<(), String> {
        let lua = Lua::new();

        bindings::install_globals(&lua, self.shared.clone())
            .map_err(|error| format!("failed to install globals: {error}"))?;

        let source = std::fs::read_to_string(&self.options.script)
            .map_err(|error| format!("cannot read {}: {error}", self.options.script))?;

        let chunk_name = format!("@{}", self.options.script);

        // Run the chunk inside a coroutine. Scripts that end in
        // `while true do task.wait() end` would otherwise spin forever: at the
        // top level `coroutine.running()` is nil, so `task.wait` cannot yield.
        let chunk = lua
            .load(source)
            .set_name(chunk_name)
            .into_function()
            .map_err(|error| format!("script error: {error}"))?;

        let thread = lua
            .create_thread(chunk)
            .map_err(|error| format!("cannot create script thread: {error}"))?;

        thread
            .resume::<LuaMultiValue>(())
            .map_err(|error| format!("script error: {error}"))?;

        self.script_pending = thread.status() == mlua::ThreadStatus::Resumable;
        self.main_thread = Some(thread);
        self.lua = Some(lua);

        // The start of the script may already have focused a TextBox or changed
        // properties before yielding.
        self.drain_property_changed();
        self.drain_focus_requests();
        Ok(())
    }

    fn build_frame(
        &self,
        viewport: Rect,
        screen: Option<InstanceId>,
        include_drawing: bool,
    ) -> DrawList {
        let mut list = DrawList::new();
        let shared = self.shared.borrow();

        if include_drawing {
            shared.drawing.emit_all(&mut list);
        }
        let gui_renderer = GuiRenderer::new(&shared.tree, &shared.workspace, 1.0)
            .with_focused(self.focused.map(inhaler_host::instance::InstanceId));
        if let Some(screen) = screen {
            gui_renderer.draw_screen(&mut list, viewport, screen);
        } else {
            gui_renderer.draw(&mut list, viewport);
        }

        list
    }

    fn hit_test_at(&self, point: (f32, f32)) -> Option<InstanceId> {
        let shared = self.shared.borrow();
        let viewport = self.viewport();
        if let Some(screen) = self.active_screen {
            gui::hit_test_screen(&shared.tree, viewport, point, screen)
        } else {
            gui::hit_test(&shared.tree, viewport, point)
        }
    }

    fn pick_at(&self, point: (f32, f32)) -> Option<InstanceId> {
        let shared = self.shared.borrow();
        let viewport = self.viewport();
        if let Some(screen) = self.active_screen {
            gui::pick_at_screen(&shared.tree, viewport, point, screen)
        } else {
            gui::pick_at(&shared.tree, viewport, point)
        }
    }

    fn pick_scrollable_at(&self, point: (f32, f32)) -> Option<InstanceId> {
        let shared = self.shared.borrow();
        let viewport = self.viewport();
        if let Some(screen) = self.active_screen {
            gui::pick_scrollable_screen(&shared.tree, viewport, point, screen)
        } else {
            gui::pick_scrollable(&shared.tree, viewport, point)
        }
    }

    fn pick_textbox_at(&self, point: (f32, f32)) -> Option<InstanceId> {
        let shared = self.shared.borrow();
        let viewport = self.viewport();
        if let Some(screen) = self.active_screen {
            gui::pick_textbox_screen(&shared.tree, viewport, point, screen)
        } else {
            gui::pick_textbox(&shared.tree, viewport, point)
        }
    }

    /// Finds the topmost interactive GUI under the cursor and fires the matching
    /// button signal listeners (`MouseButton1*` / `MouseButton2*`).
    /// Builds a Roblox-shaped `InputObject` for scripts.
    ///
    /// `UserInputState` is what drag handlers branch on
    /// (`input.Changed` → `Enum.UserInputState.End`), so it has to be present.
    fn make_input(
        &self,
        input_type: &str,
        state: &str,
        position: (f32, f32),
        delta: (f32, f32),
    ) -> Option<LuaTable> {
        let lua = self.lua.as_ref()?;
        inhaler_host::roblox_api::create_input_object(lua, input_type, state, position, delta).ok()
    }

    fn drag_input(
        &mut self,
        position: (f32, f32),
        delta: (f32, f32),
        state: &str,
    ) -> Option<LuaTable> {
        if let Some(table) = self.drag_input.clone() {
            if let Err(error) =
                inhaler_host::roblox_api::update_input_object_position(&table, position, delta)
            {
                log::warn!("failed to update mouse button input position: {error}");
            }
            if let Some(lua) = &self.lua {
                let _ = inhaler_host::roblox_api::set_input_object_state(lua, &table, state);
            }

            return Some(table);
        }

        let table = self.make_input("MouseButton1", state, position, delta)?;
        self.drag_input = Some(table.clone());
        Some(table)
    }

    fn mouse_movement_input(
        &mut self,
        position: (f32, f32),
        delta: (f32, f32),
    ) -> Option<LuaTable> {
        if let Some(table) = self.movement_input.clone() {
            if let Err(error) =
                inhaler_host::roblox_api::update_input_object_position(&table, position, delta)
            {
                log::warn!("failed to update mouse movement input position: {error}");
            }

            return Some(table);
        }

        let table = self.make_input("MouseMovement", "Change", position, delta)?;
        self.movement_input = Some(table.clone());
        Some(table)
    }

    /// Sends `InputBegan`/`InputChanged`/`InputEnded` to one instance.
    ///
    /// Roblox fires these on the element under the cursor; IY's `dragMain`
    /// relies on `Title.InputBegan` plus `UserInputService.InputChanged`.
    fn fire_instance_input(&mut self, id: u32, event: &str, input: Option<LuaTable>) {
        let args = match input {
            Some(table) => vec![mlua::Value::Table(table), mlua::Value::Boolean(false)],
            None => vec![mlua::Value::Boolean(false)],
        };

        self.fire_signal_args(id, event, args);
    }

    /// Fires the mouse input chain on the element under the cursor.
    ///
    /// The input table is shared between the three events so handlers can
    /// compare identity (`input == dragInput`), like Roblox does.
    fn dispatch_mouse_input(&mut self, state: &str) {
        let point = (self.cursor.0 as f32, self.cursor.1 as f32);

        // While the button is held Roblox keeps delivering events to the element
        // that captured the press, even after the cursor leaves it; a drag handle
        // would otherwise stop receiving movement as soon as it moves away.
        let target = if state == "Begin" {
            let captured = self.pick_at(point);
            self.captured_input = captured.map(|id| id.0);
            captured
        } else {
            self.captured_input
                .map(inhaler_host::instance::InstanceId)
                .or_else(|| self.pick_at(point))
        };

        let Some(id) = target else {
            return;
        };

        let input = self.drag_input(point, (0.0, 0.0), state);

        if state == "End" {
            if let (Some(lua), Some(input)) = (&self.lua, &input) {
                if let Err(error) = inhaler_host::roblox_api::fire_input_object_changed(
                    lua,
                    input,
                    "UserInputState",
                ) {
                    log::warn!("failed to fire mouse input state change: {error}");
                }
            }
        }

        let event = match state {
            "Begin" => "InputBegan",
            "End" => "InputEnded",
            _ => "InputChanged",
        };

        self.fire_instance_input(id.0, event, input.clone());

        // UserInputService sees the same event at the service level.
        if let Some(table) = input {
            self.fire_signal_args(
                u32::MAX - 3,
                event,
                vec![mlua::Value::Table(table), mlua::Value::Boolean(false)],
            );
        }

        if state == "End" {
            self.captured_input = None;
            self.drag_input = None;
            self.movement_input = None;
        }
    }

    fn dispatch_button_event(&mut self, button: MouseButton, pressed: bool) {
        let event_name = match button {
            MouseButton::Left => {
                if pressed {
                    "MouseButton1Down"
                } else {
                    "MouseButton1Up"
                }
            }
            MouseButton::Right | MouseButton::Middle => {
                if pressed {
                    "MouseButton2Down"
                } else {
                    "MouseButton2Up"
                }
            }
            _ => return,
        };

        let Some(lua) = &self.lua else {
            return;
        };

        let mut taken: Vec<LuaRegistryKey> = Vec::new();
        let mut hit_id: Option<u32> = None;
        let hit = self.hit_test_at((self.cursor.0 as f32, self.cursor.1 as f32));

        {
            let mut shared = self.shared.borrow_mut();
            if let Some(id) = hit {
                hit_id = Some(id.0);
                if let Some(mut list) = shared.signals.remove(&(id.0, event_name.to_string())) {
                    taken.append(&mut list);
                }
            }
        }

        if taken.is_empty() {
            return;
        }

        let mut errors = Vec::new();

        for key in &taken {
            match lua.registry_value::<LuaFunction>(key) {
                Ok(function) => {
                    inhaler_host::roblox_api::spawn_listener(lua, &function, LuaMultiValue::new());
                }
                Err(error) => errors.push(error.to_string()),
            }
        }

        for error in errors {
            eprintln!("button handler error: {error}");
        }

        if let Some(id) = hit_id {
            let mut shared = self.shared.borrow_mut();
            shared.signals.insert((id, event_name.to_string()), taken);
        }
    }

    /// Finds the topmost clickable GUI object under the cursor and fires the
    /// matching click signal listeners (`MouseButton1Click` / `MouseButton2Click`).
    fn dispatch_click(&mut self, button: MouseButton) {
        let event_name = match button {
            MouseButton::Left => "MouseButton1Click",
            MouseButton::Right | MouseButton::Middle => "MouseButton2Click",
            _ => return,
        };

        let Some(lua) = &self.lua else {
            return;
        };

        let mut taken: Vec<LuaRegistryKey> = Vec::new();
        let mut clicked: Option<u32> = None;
        let hit = self.hit_test_at((self.cursor.0 as f32, self.cursor.1 as f32));

        {
            let mut shared = self.shared.borrow_mut();
            if let Some(id) = hit {
                clicked = Some(id.0);

                if let Some(mut list) = shared.signals.remove(&(id.0, event_name.to_string())) {
                    taken.append(&mut list);
                }
            }
        }

        if taken.is_empty() {
            return;
        }

        let mut errors = Vec::new();

        for key in &taken {
            match lua.registry_value::<LuaFunction>(key) {
                Ok(function) => {
                    inhaler_host::roblox_api::spawn_listener(lua, &function, LuaMultiValue::new());
                }
                Err(error) => errors.push(error.to_string()),
            }
        }

        for error in errors {
            eprintln!("click handler error: {error}");
        }

        if let Some(id) = clicked {
            let mut shared = self.shared.borrow_mut();
            shared.signals.insert((id, event_name.to_string()), taken);
        }
    }

    fn set_key_state(&mut self, key: &str, key_text: &str, pressed: bool) {
        let Some(lua) = &self.lua else {
            return;
        };

        let held: LuaTable = lua
            .named_registry_value::<Option<LuaTable>>("__inhaler_keys")
            .ok()
            .flatten()
            .unwrap_or_else(|| lua.create_table().unwrap());

        held.set(key, pressed).ok();
        lua.set_named_registry_value("__inhaler_keys", held).ok();

        let input = lua.create_table().unwrap();
        let key_code = lua
            .globals()
            .get::<LuaTable>("Enum")
            .and_then(|enum_table| enum_table.get::<LuaTable>("KeyCode"))
            .and_then(|key_codes| key_codes.get::<LuaValue>(key))
            .unwrap_or(LuaValue::Nil);
        input.set("KeyCode", key_code).unwrap();
        input.set("UserInputType", "Keyboard").unwrap();
        input
            .set("UserInputState", if pressed { "Begin" } else { "End" })
            .unwrap();
        input
            .set("Position", LuaValue::Table(lua.create_table().unwrap()))
            .unwrap();
        input
            .set("Delta", LuaValue::Table(lua.create_table().unwrap()))
            .unwrap();

        if pressed {
            self.fire_signal_args(u32::MAX - 3, "InputBegan", vec![mlua::Value::Table(input)]);
            self.fire_signal_args(
                u32::MAX - 1,
                "KeyDown",
                vec![mlua::Value::String(lua.create_string(key_text).unwrap())],
            );
        } else {
            self.fire_signal_args(u32::MAX - 3, "InputEnded", vec![mlua::Value::Table(input)]);
            self.fire_signal_args(
                u32::MAX - 1,
                "KeyUp",
                vec![mlua::Value::String(lua.create_string(key_text).unwrap())],
            );
        }
    }

    /// Scrolls the innermost `ScrollingFrame` under the cursor by `delta` px.
    ///
    /// Wheel events carry no target, so the frame is picked from the GUI tree
    /// the same way clicks are; nothing happens when the cursor is not over a
    /// scrollable canvas.
    fn scroll_at_cursor(&mut self, delta: f32) {
        let point = (self.cursor.0 as f32, self.cursor.1 as f32);
        let viewport = self.viewport();

        let Some(id) = self.pick_scrollable_at(point) else {
            return;
        };

        let changed = {
            let mut shared = self.shared.borrow_mut();
            let Some(rect) = gui::absolute_rect(&shared.tree, viewport, id) else {
                return;
            };

            let changed = shared.tree.scroll_canvas(id, rect, 0.0, delta);
            if changed {
                shared.dirty = true;
            }
            changed
        };

        if changed {
            self.fire_signal(id.0, "Changed");
        }
    }

    /// Records what the left button landed on so `CursorMoved` can drag it.
    ///
    /// `Draggable` frames follow the cursor; a `ScrollingFrame` pans its canvas.
    fn begin_drag(&mut self) {
        let point = (self.cursor.0 as f32, self.cursor.1 as f32);
        let viewport = self.viewport();

        let target = self
            .pick_at(point)
            .or_else(|| self.pick_scrollable_at(point));
        let mut shared = self.shared.borrow_mut();

        let Some(id) = target else {
            shared.drag = None;
            return;
        };

        let Some(node) = shared.tree.get(id) else {
            shared.drag = None;
            return;
        };

        if !node.props.draggable && node.class != inhaler_host::instance::Class::ScrollingFrame {
            shared.drag = None;
            return;
        }

        let rect = gui::absolute_rect(&shared.tree, viewport, id)
            .unwrap_or(inhaler_host::math::Rect::new(0.0, 0.0, 0.0, 0.0));
        let canvas = shared.tree.canvas_size(id, rect);
        let canvas_position = shared.tree.canvas_position(id, canvas);

        shared.drag = Some(inhaler_host::bindings::DragState {
            instance: id.0,
            start: point,
            origin: (node.props.position.x_offset, node.props.position.y_offset),
            canvas_origin: canvas_position,
        });
    }

    /// Moves the dragged frame, or pans the dragged canvas, to follow the cursor.
    fn update_drag(&mut self, x: f32, y: f32) {
        let Some(drag) = self.shared.borrow().drag else {
            return;
        };

        let (dx, dy) = (x - drag.start.0, y - drag.start.1);
        let viewport = self.viewport();
        let id = inhaler_host::instance::InstanceId(drag.instance);

        let changed = {
            let mut shared = self.shared.borrow_mut();
            let Some(node) = shared.tree.get(id) else {
                return;
            };

            if node.props.draggable {
                if let Some(node) = shared.tree.get_mut(id) {
                    node.props.position.x_offset = drag.origin.0 + dx;
                    node.props.position.y_offset = drag.origin.1 + dy;
                }

                shared.dirty = true;
                true
            } else if node.class == inhaler_host::instance::Class::ScrollingFrame {
                let Some(rect) = gui::absolute_rect(&shared.tree, viewport, id) else {
                    return;
                };

                let canvas = shared.tree.canvas_size(id, rect);
                let current = shared.tree.canvas_position(id, canvas);
                let target_x = drag.canvas_origin.0 - dx;
                let target_y = drag.canvas_origin.1 - dy;

                let moved =
                    shared
                        .tree
                        .scroll_canvas(id, rect, target_x - current.0, target_y - current.1);

                if moved {
                    shared.dirty = true;
                }
                moved
            } else {
                false
            }
        };

        if changed {
            self.fire_signal(id.0, "Changed");
        }
    }

    fn end_drag(&mut self) {
        self.shared.borrow_mut().drag = None;
    }

    /// Fires `RunService.RenderStepped`/`Heartbeat` listeners once per frame and
    /// drains anything queued by `task.defer`/`task.delay`, so script-driven
    /// animation (tweens, loops) actually advances while the window is open.
    fn tick_frame_callbacks(&mut self, delta_time: f64) {
        let Some(lua) = self.lua.clone() else {
            return;
        };

        self.elapsed_time += delta_time.max(0.0);
        let elapsed_time = self.elapsed_time;
        inhaler_host::roblox_api::advance_tweens(&lua, &self.shared, delta_time);

        let mut delivered = 0usize;

        for event in ["RenderStepped", "Heartbeat", "Stepped"] {
            let listeners: Vec<LuaFunction> = {
                let state = self.shared.borrow();
                state
                    .signals
                    .get(&(u32::MAX - 4, event.to_string()))
                    .map(|keys| {
                        keys.iter()
                            .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                            .collect()
                    })
                    .unwrap_or_default()
            };

            for listener in listeners {
                let args = match event {
                    "RenderStepped" | "Heartbeat" => {
                        LuaMultiValue::from_vec(vec![LuaValue::Number(delta_time)])
                    }
                    "Stepped" => LuaMultiValue::from_vec(vec![
                        LuaValue::Number(elapsed_time),
                        LuaValue::Number(delta_time),
                    ]),
                    _ => unreachable!("only RunService frame events are listed above"),
                };

                inhaler_host::roblox_api::spawn_listener(&lua, &listener, args);
                delivered += 1;
            }
        }

        // Property writes and `CaptureFocus`/`ReleaseFocus` requested by the
        // frame callbacks above.
        self.drain_property_changed();
        self.drain_focus_requests();

        // Drain the deferred queue installed by `task.defer`/`task.delay`.
        // `__drain` returns the number of coroutines still queued, which keeps
        // the redraw loop alive while the script sleeps between `task.wait`s.
        let pending = match lua.globals().get::<LuaTable>("task") {
            Ok(task_table) => match task_table.get::<LuaFunction>("__drain") {
                Ok(drain) => match drain.call::<u32>(()) {
                    Ok(pending) => pending,
                    Err(error) => {
                        log::error!("failed to drain scheduled tasks: {error}");
                        0
                    }
                },
                Err(error) => {
                    log::error!("task queue drain function is unavailable: {error}");
                    0
                }
            },
            Err(error) => {
                log::error!("task scheduler is unavailable: {error}");
                0
            }
        };

        self.script_pending = pending > 0;

        if delivered > 0 && self.frames_rendered % 120 == 0 {
            println!("frame {} ({} listeners)", self.frames_rendered, delivered);
        }
    }

    fn viewport(&self) -> inhaler_host::math::Rect {
        let (width, height) = self
            .renderer
            .as_ref()
            .map(|renderer| renderer.size())
            .unwrap_or((self.options.width, self.options.height));

        inhaler_host::math::Rect::new(0.0, 0.0, width as f32, height as f32)
    }

    fn update_camera_viewport(&self, width: u32, height: u32) {
        let Some(lua) = &self.lua else {
            return;
        };

        let result = (|| -> LuaResult<()> {
            let workspace: LuaTable = lua.globals().get("workspace")?;
            let camera: LuaTable = workspace.get("CurrentCamera")?;
            camera.set(
                "ViewportSize",
                lua.create_userdata(inhaler_host::bindings::LuaVector2 {
                    x: width as f32,
                    y: height as f32,
                })?,
            )
        })();

        if let Err(error) = result {
            log::warn!("failed to update camera viewport size: {error}");
        }
    }

    /// Focuses the TextBox under the cursor, or clears focus when clicking elsewhere.
    fn focus_at_cursor(&mut self) {
        let point = (self.cursor.0 as f32, self.cursor.1 as f32);

        let target = self.pick_textbox_at(point);

        self.focused = target.map(|id| id.0);
        self.shared.borrow_mut().focused = self.focused;

        if let Some(id) = target {
            // `Focused`/`FocusLost` listeners drive IY's input handling.
            self.fire_signal(id.0, "Focused");
        }
    }

    /// Focuses a TextBox from a script (`TextBox:CaptureFocus()`).
    ///
    /// Scripts can move a frame and focus its box in the same tick, so the
    /// node rect is only needed for hit testing when the mouse asks for it.
    fn focus_instance(&mut self, id: u32) {
        if self.focused == Some(id) {
            return;
        }

        self.focused = Some(id);
        self.shared.borrow_mut().focused = Some(id);
        self.fire_signal(id, "Focused");
    }

    /// Releases focus from a script (`TextBox:ReleaseFocus([enter])`).
    fn blur_instance(&mut self, id: u32, enter_pressed: bool) {
        if self.focused != Some(id) {
            return;
        }

        self.fire_signal_args(id, "FocusLost", vec![mlua::Value::Boolean(enter_pressed)]);
        self.focused = None;
        self.shared.borrow_mut().focused = None;
    }

    /// Applies `CaptureFocus`/`ReleaseFocus` calls made by the script.
    ///
    /// This mirrors what the mouse path does, so a script can focus or submit a
    /// `TextBox` and the matching `Focused`/`FocusLost` listeners still run in
    /// their own coroutine (rather than re-entering Luau from a binding).
    fn drain_focus_requests(&mut self) {
        loop {
            let request = {
                let mut shared = self.shared.borrow_mut();
                if shared.focus_requests.is_empty() {
                    break;
                }
                shared.focus_requests.remove(0)
            };

            match request {
                (id, None) => self.focus_instance(id),
                (id, Some(enter)) => self.blur_instance(id, enter),
            }
        }
    }

    fn blur_focused(&mut self) {
        self.shared.borrow_mut().focused = None;

        if let Some(id) = self.focused.take() {
            self.fire_signal(id, "FocusLost");
        }
    }

    /// Fires `<instance>.Changed` for property writes made by the script.
    ///
    /// Setters cannot re-enter Luau (the host state is borrowed), so they queue
    /// the instance id in `__inhaler_prop_changed`; this drains it once the
    /// script has yielded, mirroring Roblox's "listeners run after the write".
    fn drain_property_changed(&mut self) {
        let Some(lua) = self.lua.clone() else {
            return;
        };

        let Ok(globals) = lua
            .globals()
            .get::<Option<LuaTable>>("__inhaler_prop_changed")
        else {
            return;
        };
        let Some(pending) = globals else {
            return;
        };

        let mut fired: Vec<u32> = Vec::new();

        for value in pending.sequence_values::<u32>() {
            let Ok(id) = value else {
                continue;
            };

            if !fired.contains(&id) {
                fired.push(id);
            }
        }

        if pending.raw_len() > 0 {
            let _ = pending.clear();
        }

        for id in fired {
            self.fire_signal(id, "Changed");
            self.fire_signal(id, "GetPropertyChangedSignal");
        }
    }

    /// Applies a text edit to the focused TextBox and notifies listeners.
    fn edit_focused(&mut self, edit: impl FnOnce(&mut String)) {
        let Some(id) = self.focused else {
            return;
        };

        {
            let mut shared = self.shared.borrow_mut();
            shared.dirty = true;

            if let Some(node) = shared.tree.get_mut(inhaler_host::instance::InstanceId(id)) {
                if node.props.text.len() > 512 {
                    return;
                }

                edit(&mut node.props.text);
            }
        }

        self.fire_signal(id, "Changed");
    }

    /// Enter in a focused TextBox: notify listeners, then drop focus.
    fn submit_focused(&mut self, enter_pressed: bool) {
        let Some(id) = self.focused else {
            return;
        };

        self.fire_signal_args(id, "FocusLost", vec![mlua::Value::Boolean(enter_pressed)]);
        self.focused = None;
        self.shared.borrow_mut().focused = None;
    }

    fn fire_signal(&self, id: u32, event: &str) {
        self.fire_signal_args(id, event, Vec::new());
    }

    fn fire_signal_args(&self, id: u32, event: &str, args: Vec<mlua::Value>) {
        let Some(lua) = &self.lua else {
            return;
        };

        let listeners: Vec<mlua::Function> = {
            let state = self.shared.borrow();
            state
                .signals
                .get(&(id, event.to_string()))
                .map(|keys| {
                    keys.iter()
                        .filter_map(|key| lua.registry_value::<mlua::Function>(key).ok())
                        .collect()
                })
                .unwrap_or_default()
        };

        for listener in listeners {
            inhaler_host::roblox_api::spawn_listener(
                lua,
                &listener,
                LuaMultiValue::from_vec(args.clone()),
            );
        }
    }

    /// Fires MouseEnter/MouseLeave when the cursor crosses a GUI boundary.
    fn update_hover(&mut self) {
        let point = (self.cursor.0 as f32, self.cursor.1 as f32);

        let under = self.pick_at(point).map(|id| id.0);

        if under == self.hovered {
            return;
        }

        if let Some(previous) = self.hovered {
            self.fire_signal(previous, "MouseLeave");
        }

        if let Some(current) = under {
            self.fire_signal(current, "MouseEnter");
        }

        self.hovered = under;
    }

    fn has_frame_callbacks(&self) -> bool {
        if self.script_pending {
            return true;
        }

        let state = self.shared.borrow();
        if !state.active_tweens.is_empty() {
            return true;
        }

        ["RenderStepped", "Heartbeat", "Stepped"]
            .iter()
            .any(|event| {
                state
                    .signals
                    .get(&(u32::MAX - 4, event.to_string()))
                    .is_some_and(|keys| !keys.is_empty())
            })
    }

    fn request_redraw(&self) {
        if let Some(window) = &self.window {
            window.request_redraw();
        }
        for gui_window in self.gui_windows.values() {
            gui_window.window.request_redraw();
        }
    }

    fn sync_gui_windows(&mut self, event_loop: &ActiveEventLoop) {
        if self.options.screenshot.is_some() {
            return;
        }

        let screens: Vec<InstanceId> = {
            let shared = self.shared.borrow();
            shared
                .tree
                .descendants(shared.tree.root)
                .into_iter()
                .filter(|id| {
                    shared.tree.get(*id).is_some_and(|node| {
                        node.class == Class::ScreenGui
                            && !node.destroyed
                            && !self.closed_gui_windows.contains(id)
                    })
                })
                .collect()
        };
        let primary = screens.first().copied();
        if self.primary_screen != primary {
            self.primary_screen = primary;
            let title = primary
                .and_then(|screen| {
                    self.shared.borrow().tree.get(screen).map(|node| {
                        log::info!("using primary host window for ScreenGui '{}'", node.name);
                        format!("Inhaler Host - {}", node.name)
                    })
                })
                .unwrap_or_else(|| "Inhaler Host".to_string());
            if let Some(window) = &self.window {
                window.set_title(&title);
            }
        }

        let desired: HashSet<InstanceId> = screens.iter().skip(1).copied().collect();
        self.gui_windows
            .retain(|_, gui_window| desired.contains(&gui_window.screen));

        let existing: HashSet<InstanceId> = self
            .gui_windows
            .values()
            .map(|gui_window| gui_window.screen)
            .collect();
        let missing: Vec<InstanceId> = screens
            .iter()
            .skip(1)
            .copied()
            .filter(|screen| !existing.contains(screen))
            .collect();

        for screen in missing {
            let title = self
                .shared
                .borrow()
                .tree
                .get(screen)
                .map(|node| format!("Inhaler Host - {}", node.name))
                .unwrap_or_else(|| "Inhaler Host - ScreenGui".to_string());
            let attributes = Window::default_attributes()
                .with_title(title.clone())
                .with_resizable(false)
                .with_inner_size(winit::dpi::LogicalSize::new(
                    self.options.width as f64,
                    self.options.height as f64,
                ));
            let window = match event_loop.create_window(attributes) {
                Ok(window) => Arc::new(window),
                Err(error) => {
                    eprintln!("failed to create ScreenGui window: {error}");
                    self.closed_gui_windows.insert(screen);
                    continue;
                }
            };
            let renderer = match Renderer::new(window.clone()) {
                Ok(renderer) => renderer,
                Err(error) => {
                    eprintln!("failed to create ScreenGui renderer: {error}");
                    self.closed_gui_windows.insert(screen);
                    continue;
                }
            };

            let id = window.id();
            log::info!("opened host window for ScreenGui '{}'", title);
            window.request_redraw();
            self.gui_windows.insert(
                id,
                GuiWindow {
                    screen,
                    window,
                    renderer,
                },
            );
        }
    }

    fn write_screenshot(&self, path: &str) -> Result<(), String> {
        let renderer = self
            .renderer
            .as_ref()
            .ok_or_else(|| "renderer not initialised".to_string())?;

        renderer
            .capture_png(path)
            .map_err(|error| format!("screenshot failed: {error}"))
    }
}

impl ApplicationHandler for App {
    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        if self.options.screenshot.is_none() && self.shared.borrow().dirty {
            self.sync_gui_windows(event_loop);
            self.request_redraw();
        }
    }

    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }

        let attributes = Window::default_attributes()
            .with_title("Inhaler Host")
            .with_resizable(false)
            .with_inner_size(winit::dpi::LogicalSize::new(
                self.options.width as f64,
                self.options.height as f64,
            ));

        let window = match event_loop.create_window(attributes) {
            Ok(window) => Arc::new(window),
            Err(error) => {
                eprintln!("failed to create window: {error}");
                event_loop.exit();
                return;
            }
        };

        let renderer = match Renderer::new(window.clone()) {
            Ok(renderer) => renderer,
            Err(error) => {
                eprintln!("renderer init failed: {error}");
                event_loop.exit();
                return;
            }
        };

        self.renderer = Some(renderer);
        self.window = Some(window);
        {
            let (width, height) = self.renderer.as_ref().unwrap().size();
            let mut shared = self.shared.borrow_mut();
            shared.viewport = Rect::new(0.0, 0.0, width as f32, height as f32);
            shared.dirty = true;
        }

        if let Err(error) = self.run_script() {
            eprintln!("{error}");
            self.last_error = Some(error);
            event_loop.exit();
            return;
        }

        self.sync_gui_windows(event_loop);
        self.request_redraw();
    }

    fn new_events(&mut self, _event_loop: &ActiveEventLoop, cause: winit::event::StartCause) {
        // Only resume the frame loop when its pacing deadline has elapsed.
        if self.options.screenshot.is_none()
            && self.lua.is_some()
            && matches!(cause, winit::event::StartCause::ResumeTimeReached { .. })
        {
            self.request_redraw();
        }
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, id: WindowId, event: WindowEvent) {
        let is_primary = self.window.as_ref().is_some_and(|window| window.id() == id);
        self.active_screen = if is_primary {
            self.primary_screen
        } else {
            self.gui_windows
                .get(&id)
                .map(|gui_window| gui_window.screen)
        };

        match event {
            WindowEvent::CloseRequested => {
                if is_primary {
                    event_loop.exit();
                } else if let Some(gui_window) = self.gui_windows.remove(&id) {
                    self.closed_gui_windows.insert(gui_window.screen);
                    self.request_redraw();
                }
            }
            WindowEvent::Resized(size) => {
                if is_primary {
                    if let Some(renderer) = &mut self.renderer {
                        renderer.resize(size.width, size.height);
                    }
                } else if let Some(renderer) = self
                    .gui_windows
                    .get_mut(&id)
                    .map(|gui_window| &mut gui_window.renderer)
                {
                    renderer.resize(size.width, size.height);
                }
                {
                    let mut shared = self.shared.borrow_mut();
                    shared.viewport = Rect::new(0.0, 0.0, size.width as f32, size.height as f32);
                    shared.dirty = true;
                }
                self.update_camera_viewport(size.width, size.height);

                self.request_redraw();
            }
            WindowEvent::KeyboardInput { event, .. } => {
                use winit::keyboard::{Key, NamedKey};

                if let Some((key_code, key_text)) = keyboard_event_details(&event.logical_key) {
                    self.set_key_state(&key_code, &key_text, event.state == ElementState::Pressed);
                }

                if event.state != ElementState::Pressed {
                    self.request_redraw();
                    return;
                }

                match event.logical_key {
                    Key::Named(NamedKey::Escape) => {
                        // Esc releases focus first; a second Esc quits.
                        if self.focused.is_some() {
                            self.blur_focused();
                        } else {
                            event_loop.exit();
                        }
                    }
                    Key::Named(NamedKey::Enter) => {
                        self.submit_focused(true);
                    }
                    Key::Named(NamedKey::Backspace) => {
                        self.edit_focused(|text| {
                            text.pop();
                        });
                    }
                    Key::Named(NamedKey::Space) => {
                        self.edit_focused(|text| text.push(' '));
                    }
                    Key::Character(ref chunk) => {
                        let text = chunk.to_string();
                        self.edit_focused(|buffer| buffer.push_str(&text));
                    }
                    _ => {}
                }

                self.request_redraw();
            }
            WindowEvent::MouseWheel { delta, .. } => {
                let amount = match delta {
                    winit::event::MouseScrollDelta::LineDelta(_, y) => y as f32 * 40.0,
                    winit::event::MouseScrollDelta::PixelDelta(position) => position.y as f32,
                };

                self.scroll_at_cursor(-amount);
                self.request_redraw();
            }
            WindowEvent::CursorMoved { position, .. } => {
                let previous = self.cursor;
                self.cursor = (position.x, position.y);
                self.update_drag(position.x as f32, position.y as f32);
                if let Some(lua) = &self.lua {
                    if let Ok(Some(mouse)) = lua.globals().get::<Option<LuaTable>>("_IYMouse") {
                        let _ = mouse.set("X", position.x as f64);
                        let _ = mouse.set("Y", position.y as f64);
                    }
                }

                let dx = position.x - previous.0;
                let dy = position.y - previous.1;
                if let Some(movement) = self.mouse_movement_input(
                    (position.x as f32, position.y as f32),
                    (dx as f32, dy as f32),
                ) {
                    // Drag handlers listen on the element itself
                    // (`Title.InputChanged`), so mirror the event there.
                    let target = self
                        .captured_input
                        .map(inhaler_host::instance::InstanceId)
                        .or_else(|| self.pick_at((position.x as f32, position.y as f32)));

                    if let Some(id) = target {
                        self.fire_instance_input(id.0, "InputChanged", Some(movement.clone()));
                    }

                    self.fire_signal_args(
                        u32::MAX - 3,
                        "InputChanged",
                        vec![mlua::Value::Table(movement)],
                    );
                }
                self.update_hover();
                self.fire_signal_args(
                    u32::MAX - 1,
                    "Move",
                    vec![
                        mlua::Value::Number(position.x),
                        mlua::Value::Number(position.y),
                    ],
                );
            }
            WindowEvent::MouseInput { state, button, .. } => match state {
                ElementState::Pressed => {
                    self.dispatch_button_event(button, true);
                    match button {
                        MouseButton::Left => {
                            self.dispatch_mouse_input("Begin");
                            self.fire_signal_args(u32::MAX - 1, "Button1Down", vec![]);
                            self.begin_drag();
                            self.focus_at_cursor();
                            self.dispatch_click(MouseButton::Left);
                        }
                        MouseButton::Right | MouseButton::Middle => {
                            self.fire_signal_args(u32::MAX - 1, "Button2Down", vec![]);
                            self.dispatch_click(button);
                        }
                        _ => {}
                    }
                }
                ElementState::Released => {
                    self.dispatch_button_event(button, false);
                    match button {
                        MouseButton::Left => {
                            self.dispatch_mouse_input("End");
                            self.fire_signal_args(u32::MAX - 1, "Button1Up", vec![]);
                            self.end_drag();
                        }
                        MouseButton::Right | MouseButton::Middle => {
                            self.fire_signal_args(u32::MAX - 1, "Button2Up", vec![]);
                        }
                        _ => {}
                    }
                }
            },
            WindowEvent::RedrawRequested => {
                if is_primary {
                    let now = std::time::Instant::now();
                    let delta_time = self
                        .last_redraw
                        .map(|last| now.duration_since(last).as_secs_f64())
                        .unwrap_or(0.0);
                    self.last_redraw = Some(now);
                    self.tick_frame_callbacks(delta_time);
                }

                let (should_exit, dirty) = {
                    let mut shared = self.shared.borrow_mut();
                    let dirty = shared.dirty;
                    if dirty {
                        let viewport = shared.viewport;
                        gui::apply_layout_with_viewport(&mut shared.tree, viewport);
                    }
                    if is_primary {
                        shared.dirty = false;
                    }
                    (shared.should_exit, dirty)
                };

                let (width, height) = if is_primary {
                    self.renderer
                        .as_ref()
                        .map(|renderer| renderer.size())
                        .unwrap_or((self.options.width, self.options.height))
                } else {
                    self.gui_windows
                        .get(&id)
                        .map(|gui_window| gui_window.renderer.size())
                        .unwrap_or((self.options.width, self.options.height))
                };
                let viewport = Rect::new(0.0, 0.0, width as f32, height as f32);
                let list = self.build_frame(viewport, self.active_screen, is_primary);
                let alive = if is_primary {
                    self.renderer
                        .as_mut()
                        .is_some_and(|renderer| renderer.render(&list, Color::from_rgb(24, 26, 32)))
                } else {
                    self.gui_windows.get_mut(&id).is_some_and(|gui_window| {
                        gui_window
                            .renderer
                            .render(&list, Color::from_rgb(24, 26, 32))
                    })
                };

                if !alive {
                    if is_primary {
                        if let (Some(renderer), Some(size)) = (
                            self.renderer.as_mut(),
                            self.window.as_ref().map(|window| window.inner_size()),
                        ) {
                            renderer.resize(size.width, size.height);
                        }
                    } else if let Some(gui_window) = self.gui_windows.get_mut(&id) {
                        let size = gui_window.window.inner_size();
                        gui_window.renderer.resize(size.width, size.height);
                    }
                }

                if is_primary {
                    self.frames_rendered += 1;
                }

                if is_primary {
                    if let Some(path) = &self.options.screenshot {
                        if self.frames_rendered >= self.options.frames {
                            match self.write_screenshot(path) {
                                Ok(()) => {
                                    println!("wrote {path} ({} frames)", self.frames_rendered)
                                }
                                Err(error) => eprintln!("{error}"),
                            }

                            event_loop.exit();
                            return;
                        }

                        // Screenshot mode always needs another frame, even when the
                        // scene is idle (no dirty flag, no frame callbacks).
                        event_loop.set_control_flow(ControlFlow::WaitUntil(
                            std::time::Instant::now() + std::time::Duration::from_millis(1),
                        ));
                        self.request_redraw();
                    } else {
                        // Keep the window live, but only as fast as needed: a dirty
                        // frame renders immediately, otherwise we idle ~60fps when
                        // script callbacks exist and sleep entirely when they do not.
                        if dirty || self.has_frame_callbacks() {
                            event_loop.set_control_flow(ControlFlow::WaitUntil(
                                std::time::Instant::now() + std::time::Duration::from_millis(16),
                            ));
                        } else {
                            // Fully idle: only wake on input.
                            event_loop.set_control_flow(ControlFlow::Wait);
                        }
                    }

                    let _ = dirty;
                }

                if should_exit {
                    event_loop.exit();
                }
            }
            _ => {}
        }
    }
}

fn main() {
    env_logger::init();

    let options = match parse_args() {
        Ok(options) => options,
        Err(message) => {
            eprintln!("{message}");
            std::process::exit(2);
        }
    };

    let workspace_path = options
        .workspace
        .as_ref()
        .map(std::path::PathBuf::from)
        .unwrap_or_else(default_workspace);

    let workspace = match Workspace::new(&workspace_path) {
        Ok(workspace) => workspace,
        Err(error) => {
            eprintln!(
                "cannot prepare workspace {}: {error}",
                workspace_path.display()
            );
            std::process::exit(1);
        }
    };

    println!("workspace: {}", workspace.root().display());

    let shared: Shared = Rc::new(RefCell::new(HostState {
        tree: inhaler_host::instance::Tree::new(),
        viewport: Rect::new(0.0, 0.0, options.width as f32, options.height as f32),
        drawing: inhaler_host::drawing::DrawingStore::new(),
        workspace,
        dirty: true,
        drag: None,
        signals: std::collections::HashMap::new(),
        focused: None,
        focus_requests: Vec::new(),
        misc_values: Vec::new(),
        should_exit: false,
        test_input_target: None,
        test_input_object: None,
        test_movement_object: None,
        active_tweens: Vec::new(),
        next_tween_id: 1,
    }));

    let event_loop = match EventLoop::new() {
        Ok(event_loop) => event_loop,
        Err(error) => {
            eprintln!("cannot create event loop: {error}");
            std::process::exit(1);
        }
    };

    event_loop.set_control_flow(ControlFlow::Wait);

    let mut app = App::new(options, shared);

    let result = event_loop.run_app(&mut app);

    if let Err(error) = result {
        eprintln!("event loop error: {error}");
    }

    // wgpu's EGL teardown crashes inside the NVIDIA Wayland driver on some
    // systems (SIGSEGV in wl_proxy_marshal_array_flags after the last frame).
    // Everything has already been flushed by now, so exit without unwinding the
    // GPU objects instead of letting them run their destructors.
    std::process::exit(0);
}
