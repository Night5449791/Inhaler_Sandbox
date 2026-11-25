//! Extra Roblox-API surface needed by large scripts (Infinite Yield and similar).
//!
//! The core bindings in `bindings.rs` cover the common GUI subset. Real scripts
//! additionally touch `game:*` methods, `UserInputService`, `RunService`,
//! `TweenService`, `Mouse`, property-changed signals, `Clone`, attributes and
//! `HttpService:JSONEncode`. Those live here so the main binding file stays
//! readable.
//!
//! Everything is implemented against the in-memory `Tree`, so effects are
//! observable by the renderer (tweens really animate, clicks really fire).

use mlua::prelude::*;

use crate::bindings::{
    LuaColor3, LuaEnumItem, LuaInstance, LuaUDim2, LuaVector2, LuaVector3, Shared,
};
use crate::instance::{Class, InstanceId};

#[derive(Clone, Debug)]
enum TweenValue {
    Number(f32),
    Color(crate::math::Color),
    UDim2(crate::instance::UDim2),
}

#[derive(Clone, Debug)]
struct TweenProperty {
    name: String,
    start: TweenValue,
    goal: TweenValue,
}

pub struct ActiveTween {
    id: u32,
    target: InstanceId,
    owner_id: u32,
    duration: f64,
    delay: f64,
    repeat_count: i64,
    reverses: bool,
    style: String,
    direction: String,
    elapsed: f64,
    properties: Vec<TweenProperty>,
    tween_table: LuaRegistryKey,
}

/// Returns the last string argument of a call, ignoring a leading `self` table.
fn last_string(args: &LuaMultiValue) -> Option<String> {
    args.clone()
        .into_iter()
        .rev()
        .find_map(|value| match value {
            LuaValue::String(text) => Some(text.to_string_lossy().to_string()),
            _ => None,
        })
}

/// Shared signal storage: `(instance id, event name) -> listeners`.
pub type SignalMap = std::collections::HashMap<(u32, String), Vec<LuaRegistryKey>>;

/// A `RBXScriptSignal` stand-in: `:Connect(fn)` works and the host can fire it.
pub fn make_signal(
    lua: &Lua,
    shared: Shared,
    owner_id: u32,
    event: &'static str,
) -> LuaResult<LuaTable> {
    let signal = lua.create_table()?;

    let connect_shared = shared.clone();
    let connect_event = event.to_string();
    let once_shared = shared.clone();
    let once_event = event.to_string();

    signal.set(
        "Connect",
        lua.create_function(
            move |lua, (self_table, callback): (LuaTable, LuaFunction)| {
                let _ = &self_table;
                let key = lua.create_registry_value(callback)?;

                {
                    let mut state = connect_shared.borrow_mut();
                    state
                        .signals
                        .entry((owner_id, connect_event.clone()))
                        .or_default()
                        .push(key);
                }

                // Return a connection object with the usual members.
                let connection = lua.create_table()?;
                connection.set("Connected", true)?;

                let disconnect_shared = connect_shared.clone();
                let disconnect_event = connect_event.clone();

                connection.set(
                    "Disconnect",
                    lua.create_function(move |_, _: LuaMultiValue| {
                        let mut state = disconnect_shared.borrow_mut();
                        state.signals.remove(&(owner_id, disconnect_event.clone()));
                        Ok(())
                    })?,
                )?;

                let disabled_shared = connect_shared.clone();
                let disabled_event = connect_event.clone();

                connection.set(
                    "Disable",
                    lua.create_function(move |_, _: LuaMultiValue| {
                        let mut state = disabled_shared.borrow_mut();
                        state.signals.remove(&(owner_id, disabled_event.clone()));
                        Ok(())
                    })?,
                )?;

                Ok(connection)
            },
        )?,
    )?;

    signal.set(
        "Once",
        lua.create_function(
            move |lua, (self_table, callback): (LuaTable, LuaFunction)| {
                let _ = &self_table;
                let called = lua.create_table()?;
                called.set("done", false)?;
                let wrapper = lua.create_function(move |_lua, args: LuaMultiValue| {
                    let done: bool = called.get("done")?;
                    if done {
                        return Ok(LuaValue::Nil);
                    }

                    called.set("done", true)?;
                    callback.call(args)
                })?;
                let key = lua.create_registry_value(wrapper)?;

                {
                    let mut state = once_shared.borrow_mut();
                    state
                        .signals
                        .entry((owner_id, once_event.clone()))
                        .or_default()
                        .push(key);
                }

                let connection = lua.create_table()?;
                connection.set("Connected", true)?;

                let disconnect_shared = once_shared.clone();
                let disconnect_event = once_event.clone();
                connection.set(
                    "Disconnect",
                    lua.create_function(move |_, _: LuaMultiValue| {
                        let mut state = disconnect_shared.borrow_mut();
                        state.signals.remove(&(owner_id, disconnect_event.clone()));
                        Ok(())
                    })?,
                )?;

                Ok(connection)
            },
        )?,
    )?;

    // `:Wait()` blocks the script; the host cannot yield across frames yet, so it
    // returns immediately with no arguments. Scripts that need a value guard for
    // nil, which is what a timed-out Wait would give them anyway.
    signal.set(
        "Wait",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaMultiValue::new()))?,
    )?;

    let fire_shared = shared.clone();

    signal.set(
        "Fire",
        lua.create_function(move |lua, args: LuaMultiValue| {
            // `signal:Fire(a, b)` passes the signal table as the first argument;
            // `signal.Fire(a, b)` does not. Drop a leading table so listeners
            // always receive just the payload.
            let mut values: Vec<LuaValue> = args.into_iter().collect();

            if matches!(values.first(), Some(LuaValue::Table(_))) {
                values.remove(0);
            }

            let payload = LuaMultiValue::from_vec(values);

            let listeners: Vec<LuaFunction> = {
                let state = fire_shared.borrow();
                let Some(keys) = state.signals.get(&(owner_id, event.to_string())) else {
                    return Ok(());
                };

                keys.iter()
                    .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                    .collect()
            };

            for listener in listeners {
                spawn_listener(lua, &listener, payload.clone());
            }

            Ok(())
        })?,
    )?;

    Ok(signal)
}

pub fn create_input_object(
    lua: &Lua,
    input_type: &str,
    state: &str,
    position: (f32, f32),
    delta: (f32, f32),
) -> LuaResult<LuaTable> {
    let input = lua.create_table()?;
    let position_value = lua.create_userdata(LuaVector3 {
        x: position.0,
        y: position.1,
        z: 0.0,
    })?;
    let delta_value = lua.create_userdata(LuaVector3 {
        x: delta.0,
        y: delta.1,
        z: 0.0,
    })?;

    input.set(
        "UserInputType",
        input_enum_item(lua, "UserInputType", input_type)?,
    )?;
    input.set(
        "UserInputState",
        input_enum_item(lua, "UserInputState", state)?,
    )?;
    input.set("Position", position_value)?;
    input.set("Delta", delta_value)?;
    input.set("KeyCode", LuaValue::Nil)?;

    let changed = lua.create_table()?;
    changed.set("__listeners", lua.create_table()?)?;
    changed.set(
        "Connect",
        lua.create_function(|_, (signal, callback): (LuaTable, LuaFunction)| {
            let listeners = signal.get::<LuaTable>("__listeners")?;
            listeners.raw_set(listeners.raw_len() + 1, callback)?;
            Ok(())
        })?,
    )?;
    input.set("Changed", changed)?;

    Ok(input)
}

pub fn set_input_object_state(lua: &Lua, input: &LuaTable, state: &str) -> LuaResult<()> {
    input.set(
        "UserInputState",
        input_enum_item(lua, "UserInputState", state)?,
    )
}

pub fn input_object_position(input: &LuaTable) -> LuaResult<(f32, f32)> {
    let position: LuaAnyUserData = input.get("Position")?;
    let position = position.borrow::<LuaVector3>()?;
    Ok((position.x, position.y))
}

pub fn update_input_object_position(
    input: &LuaTable,
    position: (f32, f32),
    delta: (f32, f32),
) -> LuaResult<()> {
    let position_value: LuaAnyUserData = input.get("Position")?;
    {
        let mut position_value = position_value.borrow_mut::<LuaVector3>()?;
        position_value.x = position.0;
        position_value.y = position.1;
    }

    let delta_value: LuaAnyUserData = input.get("Delta")?;
    {
        let mut delta_value = delta_value.borrow_mut::<LuaVector3>()?;
        delta_value.x = delta.0;
        delta_value.y = delta.1;
    }

    Ok(())
}

fn input_enum_item(lua: &Lua, category: &str, item: &str) -> LuaResult<LuaValue> {
    let enum_table: LuaTable = lua.globals().get("Enum")?;
    let category_table: LuaTable = enum_table.get(category)?;
    category_table.get(item)
}

pub fn fire_input_object_changed(lua: &Lua, input: &LuaTable, property: &str) -> LuaResult<()> {
    let changed = input.get::<LuaTable>("Changed")?;
    let listeners = changed.get::<LuaTable>("__listeners")?;
    let property = LuaValue::String(lua.create_string(property)?);

    for listener in listeners.sequence_values::<LuaFunction>() {
        spawn_listener(
            lua,
            &listener?,
            LuaMultiValue::from_vec(vec![property.clone()]),
        );
    }

    Ok(())
}

/// Dispatches a signal listener in its own Luau coroutine.
///
/// Roblox runs each handler in a separate thread, so `wait`/`task.wait` inside
/// a handler must be able to yield. Calling the listener directly from the Rust
/// callback cannot cross the C boundary: the yield kills the script coroutine
/// and the scheduler later reports `cannot resume dead coroutine`.
pub fn spawn_listener(lua: &Lua, listener: &LuaFunction, args: LuaMultiValue) {
    match lua.create_thread(listener.clone()) {
        Ok(thread) => {
            if let Err(error) = thread.resume::<LuaMultiValue>(args) {
                log::warn!("signal handler error: {error}");
            }
        }
        Err(error) => log::warn!("cannot create listener thread: {error}"),
    }
}

/// Installs `game:*` methods, services and the remaining API surface.
pub fn install_extras(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    install_game_methods(lua, globals, shared.clone())?;
    install_mouse(lua, globals, shared.clone())?;
    install_user_input_service(lua, globals, shared.clone())?;
    install_run_service(lua, globals, shared.clone())?;
    install_tween_service(lua, globals, shared.clone())?;
    install_http_service(lua, globals)?;
    install_json(lua, globals)?;
    install_input_enum(lua, globals)?;
    install_workspace(lua, globals, shared)?;

    Ok(())
}

fn install_input_enum(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    let enum_table: LuaTable = globals.get("Enum")?;

    let input_types = lua.create_table()?;
    for name in [
        "MouseButton1",
        "MouseButton2",
        "MouseButton3",
        "MouseMovement",
        "MouseWheel",
        "Keyboard",
        "Touch",
        "Focus",
        "Gamepad1",
    ] {
        input_types.set(
            name,
            lua.create_userdata(crate::bindings::LuaEnumItem {
                name: name.to_string(),
                value: 0,
            })?,
        )?;
    }

    enum_table.set("UserInputType", input_types)?;

    let input_states = lua.create_table()?;
    for (value, name) in ["Begin", "Change", "End", "Cancel"].into_iter().enumerate() {
        input_states.set(
            name,
            lua.create_userdata(crate::bindings::LuaEnumItem {
                name: name.to_string(),
                value: value as i32,
            })?,
        )?;
    }

    enum_table.set("UserInputState", input_states)?;

    let key_codes = lua.create_table()?;
    for name in [
        "A",
        "B",
        "C",
        "D",
        "E",
        "F",
        "G",
        "H",
        "I",
        "J",
        "K",
        "L",
        "M",
        "N",
        "O",
        "P",
        "Q",
        "R",
        "S",
        "T",
        "U",
        "V",
        "W",
        "X",
        "Y",
        "Z",
        "One",
        "Two",
        "Three",
        "Four",
        "Five",
        "Six",
        "Seven",
        "Eight",
        "Nine",
        "Zero",
        "Space",
        "Return",
        "Escape",
        "Tab",
        "LeftShift",
        "LeftControl",
        "LeftAlt",
        "RightAlt",
        "RightControl",
        "RightShift",
        "CapsLock",
        "Up",
        "Down",
        "Left",
        "Right",
        "Delete",
        "Backspace",
        "F1",
        "F2",
        "F3",
        "F4",
        "F5",
        "F6",
        "F7",
        "F8",
        "F9",
        "F10",
        "F11",
        "F12",
    ] {
        key_codes.set(
            name,
            lua.create_userdata(crate::bindings::LuaEnumItem {
                name: name.to_string(),
                value: 0,
            })?,
        )?;
    }

    enum_table.set("KeyCode", key_codes)?;

    Ok(())
}

/// `game:IsLoaded()`, `game:GetService` already exists; add the rest.
fn install_game_methods(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let game: LuaTable = globals.get("game")?;

    game.set(
        "IsLoaded",
        lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
    )?;

    game.set(
        "GetFullName",
        lua.create_function(|_, _: LuaMultiValue| Ok("Game"))?,
    )?;

    game.set(
        "IsA",
        lua.create_function(|_, args: LuaMultiValue| {
            Ok(last_string(&args).as_deref() == Some("DataModel"))
        })?,
    )?;

    game.set(
        "FindFirstChild",
        lua.create_function(|_, args: LuaMultiValue| {
            let name = last_string(&args).unwrap_or_default();

            Ok(if name == "CoreGui" || name == "Players" {
                LuaValue::Boolean(true)
            } else {
                LuaValue::Nil
            })
        })?,
    )?;

    // `game.Loaded` is a signal; IY calls `:Wait()` on it.
    let loaded = make_signal(lua, shared.clone(), u32::MAX, "Loaded")?;
    game.set("Loaded", loaded)?;

    // Common game fields.
    game.set("CreatorId", 0)?;
    game.set("CreatorType", "User")?;
    game.set("GameId", 0)?;
    game.set("PlaceVersion", 1)?;
    game.set("PlaceId", 0)?;
    game.set("JobId", "inhaler-host")?;

    let http_get = lua.create_function(|lua, args: LuaMultiValue| {
        let Some(url) = last_string(&args) else {
            return Err(LuaError::RuntimeError(
                "HttpGet expects a URL string".into(),
            ));
        };

        log::info!("HttpGet({url})");

        match crate::net::http_get(&url) {
            Ok(body) => Ok(LuaValue::String(lua.create_string(&body)?)),
            Err(error) => Err(LuaError::RuntimeError(format!("HttpGet: {error}"))),
        }
    })?;

    game.set("HttpGet", http_get.clone())?;
    game.set("HttpGetAsync", http_get)?;

    // `game:GetDescendants()` / `GetChildren()` see the host tree.
    let descendants_shared = shared.clone();
    game.set(
        "GetDescendants",
        lua.create_function(move |_, _: LuaMultiValue| {
            let state = descendants_shared.borrow();
            let ids = state.tree.descendants(state.tree.root);

            let mut list = Vec::with_capacity(ids.len());

            for id in ids {
                if state.tree.get(id).is_some() {
                    list.push(id);
                }
            }

            Ok(list.len())
        })?,
    )?;

    let _ = shared;
    Ok(())
}

/// `Players.LocalPlayer:GetMouse()` and the `Mouse` object IY relies on.
fn install_mouse(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let mouse = lua.create_table()?;

    mouse.set("X", 0)?;
    mouse.set("Y", 0)?;

    mouse.set("Hit", lua.create_table()?)?;

    mouse.set("Target", lua.create_table()?)?;

    // Every mouse signal IY connects to.
    for name in [
        "Button1Down",
        "Button1Up",
        "Button2Down",
        "Button2Up",
        "Move",
        "KeyDown",
        "KeyUp",
        "WheelForward",
        "WheelBackward",
    ] {
        let signal = make_signal(lua, shared.clone(), u32::MAX - 1, name)?;
        mouse.set(name, signal)?;
    }

    mouse.set(
        "GetMouseLocation",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaVector2 { x: 0.0, y: 0.0 }))?,
    )?;

    mouse.set("Icon", lua.create_table()?)?;

    mouse.set("UnitRay", lua.create_table()?)?;

    // `Players.LocalPlayer` needs a few members IY touches.
    let players = lua.create_table()?;
    let local_player = lua.create_table()?;

    local_player.set("Name", "LocalPlayer")?;
    local_player.set("DisplayName", "LocalPlayer")?;
    local_player.set("UserId", 0)?;
    local_player.set("AccountAge", 1)?;
    // A minimal character tree so scripts that probe it do not spin forever.
    let character = lua.create_table()?;
    character.set("ClassName", "Model")?;
    character.set("Name", "LocalPlayer")?;

    let humanoid = lua.create_table()?;
    humanoid.set("ClassName", "Humanoid")?;
    humanoid.set("Name", "Humanoid")?;
    humanoid.set("Health", 100)?;
    humanoid.set("MaxHealth", 100)?;
    humanoid.set("WalkSpeed", 16)?;
    humanoid.set("JumpPower", 50)?;
    humanoid.set("RigType", "R15")?;
    humanoid.set(
        "Died",
        make_signal(lua, shared.clone(), u32::MAX - 8, "Died")?,
    )?;
    humanoid.set(
        "GetState",
        lua.create_function(|_, _: LuaMultiValue| Ok("Running"))?,
    )?;
    humanoid.set(
        "ChangeState",
        lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
    )?;
    humanoid.set("MoveTo", lua.create_function(|_, _: LuaMultiValue| Ok(()))?)?;
    humanoid.set(
        "TakeDamage",
        lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
    )?;

    let root_part = lua.create_table()?;
    root_part.set("ClassName", "Part")?;
    root_part.set("Name", "HumanoidRootPart")?;
    root_part.set("Position", {
        let position = lua.create_table()?;
        position.set("X", 0.0)?;
        position.set("Y", 0.0)?;
        position.set("Z", 0.0)?;
        position
    })?;
    root_part.set("CFrame", lua.create_table()?)?;
    root_part.set("Velocity", lua.create_table()?)?;

    character.set("Humanoid", humanoid.clone())?;
    character.set("HumanoidRootPart", root_part.clone())?;
    character.set("PrimaryPart", root_part.clone())?;

    let character_lookup = lua.create_function({
        let humanoid = humanoid.clone();
        let root_part = root_part.clone();
        move |_, args: LuaMultiValue| {
            let class = last_string(&args).unwrap_or_default();

            Ok(match class.as_str() {
                "Humanoid" => LuaValue::Table(humanoid.clone()),
                "Part" | "BasePart" => LuaValue::Table(root_part.clone()),
                _ => LuaValue::Nil,
            })
        }
    })?;

    character.set("FindFirstChildOfClass", character_lookup.clone())?;
    character.set("FindFirstChildWhichIsA", character_lookup.clone())?;
    character.set(
        "FindFirstChild",
        lua.create_function({
            let humanoid = humanoid.clone();
            let root_part = root_part.clone();
            move |_, args: LuaMultiValue| {
                let name = last_string(&args).unwrap_or_default();

                Ok(match name.as_str() {
                    "Humanoid" => LuaValue::Table(humanoid.clone()),
                    "HumanoidRootPart" => LuaValue::Table(root_part.clone()),
                    _ => LuaValue::Nil,
                })
            }
        })?,
    )?;
    character.set(
        "GetDescendants",
        lua.create_function({
            let humanoid = humanoid.clone();
            let root_part = root_part.clone();
            move |_, _: LuaMultiValue| {
                Ok(vec![
                    LuaValue::Table(humanoid.clone()),
                    LuaValue::Table(root_part.clone()),
                ])
            }
        })?,
    )?;
    character.set(
        "GetChildren",
        lua.create_function({
            let humanoid = humanoid.clone();
            let root_part = root_part.clone();
            move |_, _: LuaMultiValue| {
                Ok(vec![
                    LuaValue::Table(humanoid.clone()),
                    LuaValue::Table(root_part.clone()),
                ])
            }
        })?,
    )?;
    character.set(
        "IsA",
        lua.create_function(|_, args: LuaMultiValue| {
            Ok(last_string(&args).as_deref() == Some("Model"))
        })?,
    )?;
    character.set(
        "GetPivot",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
    )?;
    character.set(
        "PivotTo",
        lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
    )?;

    local_player.set("Character", character)?;
    local_player.set("UserId", 0)?;

    let mouse_ref = mouse.clone();
    local_player.set(
        "GetMouse",
        lua.create_function(move |_, _: LuaMultiValue| Ok(mouse_ref.clone()))?,
    )?;

    local_player.set(
        "FindFirstChildWhichIsA",
        lua.create_function(|lua, args: LuaMultiValue| {
            let class = last_string(&args).unwrap_or_default();

            // A `PlayerGui` stand-in keeps `PlayerGui = ...PlayerGui` non-nil.
            if class == "PlayerGui" {
                let gui = lua.create_table()?;
                gui.set("ClassName", "PlayerGui")?;
                gui.set("Name", "PlayerGui")?;

                // Children of the GUI are looked up by name.
                let metatable = lua.create_table()?;
                metatable.set(
                    "__index",
                    lua.create_function(|lua, (_t, key): (LuaTable, LuaValue)| {
                        let child = lua.create_table()?;
                        child.set("Name", key.clone())?;
                        Ok(child)
                    })?,
                )?;
                let _ = gui.set_metatable(Some(metatable));

                return Ok(LuaValue::Table(gui));
            }

            Ok(LuaValue::Nil)
        })?,
    )?;

    local_player.set(
        "FindFirstChild",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
    )?;

    local_player.set(
        "IsA",
        lua.create_function(|_, args: LuaMultiValue| {
            Ok(last_string(&args).as_deref() == Some("Player"))
        })?,
    )?;

    local_player.set(
        "WaitForChild",
        lua.create_function(|_, args: LuaMultiValue| Ok(last_string(&args).unwrap_or_default()))?,
    )?;

    // Lifecycle signals IY connects to at load time.
    for name in [
        "CharacterAdded",
        "CharacterRemoving",
        "CharacterAppearanceLoaded",
        "Chatted",
        "Idled",
        "OnTeleport",
        "UserIdChanged",
    ] {
        local_player.set(name, make_signal(lua, shared.clone(), u32::MAX - 7, name)?)?;
    }

    local_player.set(
        "GetPropertyChangedSignal",
        lua.create_function({
            let signal_shared = shared.clone();
            move |lua, _args: LuaMultiValue| {
                make_signal(lua, signal_shared.clone(), u32::MAX - 7, "Changed")
            }
        })?,
    )?;

    local_player.set(
        "IsInGroup",
        lua.create_function(|_, _: LuaMultiValue| Ok(false))?,
    )?;

    local_player.set(
        "GetRankInGroup",
        lua.create_function(|_, _: LuaMultiValue| Ok(0))?,
    )?;

    local_player.set("Kick", lua.create_function(|_, _: LuaMultiValue| Ok(()))?)?;

    let players_shared = shared.clone();
    players.set("LocalPlayer", local_player.clone())?;
    players.set(
        "GetPlayers",
        lua.create_function(move |lua, _: LuaMultiValue| {
            let make_player = |name: &str, user_id: i64| -> LuaResult<LuaValue> {
                let player = lua.create_table()?;
                player.set("Name", name)?;
                player.set("DisplayName", name)?;
                player.set("UserId", user_id)?;
                player.set("AccountAge", 1)?;

                let character = lua.create_table()?;
                character.set("ClassName", "Model")?;
                character.set("Name", name)?;

                let humanoid = lua.create_table()?;
                humanoid.set("ClassName", "Humanoid")?;
                humanoid.set("Name", "Humanoid")?;
                humanoid.set("Health", 100)?;
                humanoid.set("MaxHealth", 100)?;
                humanoid.set("WalkSpeed", 16)?;
                humanoid.set("JumpPower", 50)?;
                humanoid.set("RigType", "R15")?;
                humanoid.set(
                    "Died",
                    make_signal(lua, players_shared.clone(), u32::MAX - 8, "Died")?,
                )?;
                humanoid.set(
                    "GetState",
                    lua.create_function(|_, _: LuaMultiValue| Ok("Running"))?,
                )?;
                humanoid.set("MoveTo", lua.create_function(|_, _: LuaMultiValue| Ok(()))?)?;
                humanoid.set(
                    "TakeDamage",
                    lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
                )?;

                let root_part = lua.create_table()?;
                root_part.set("ClassName", "Part")?;
                root_part.set("Name", "HumanoidRootPart")?;
                let position = lua.create_table()?;
                position.set("X", 0.0)?;
                position.set("Y", 0.0)?;
                position.set("Z", 0.0)?;
                root_part.set("Position", position)?;
                root_part.set("CFrame", lua.create_table()?)?;
                root_part.set("Velocity", lua.create_table()?)?;

                character.set("Humanoid", humanoid)?;
                character.set("HumanoidRootPart", root_part.clone())?;
                character.set("PrimaryPart", root_part)?;

                player.set("Character", character)?;

                let team = lua.create_table()?;
                team.set("Name", "Neutral")?;
                player.set("Team", team)?;

                Ok(LuaValue::Table(player))
            };

            Ok(vec![make_player("Player1", 1)?, make_player("Player2", 2)?])
        })?,
    )?;
    players.set(
        "PlayerAdded",
        make_signal(lua, shared.clone(), u32::MAX - 2, "PlayerAdded")?,
    )?;
    players.set(
        "PlayerRemoving",
        make_signal(lua, shared, u32::MAX - 2, "PlayerRemoving")?,
    )?;

    globals.set("_IYMouse", mouse)?;
    globals.set("_IYPlayers", players)?;

    Ok(())
}

fn install_user_input_service(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let service = lua.create_table()?;

    service.set("ClassName", "UserInputService")?;
    service.set("TouchEnabled", false)?;
    service.set("KeyboardEnabled", true)?;
    service.set("MouseEnabled", true)?;
    service.set("GamepadEnabled", false)?;
    service.set("VREnabled", false)?;
    service.set("MouseIconEnabled", true)?;

    let make_key = |value: &LuaValue| -> String {
        match value {
            LuaValue::UserData(ud) => ud
                .borrow::<crate::bindings::LuaEnumItem>()
                .map(|item| item.name.clone())
                .unwrap_or_default(),
            LuaValue::String(text) => text.to_string_lossy().to_string(),
            _ => String::new(),
        }
    };

    service.set(
        "IsKeyDown",
        lua.create_function(move |lua, key: LuaValue| {
            // Nothing is held down unless a test harness populates `__inhaler_keys`.
            let held = match lua.named_registry_value::<Option<LuaTable>>("__inhaler_keys")? {
                Some(table) => table,
                None => lua.create_table()?,
            };

            let name = make_key(&key);
            Ok(held.get::<Option<bool>>(name)?.unwrap_or(false))
        })?,
    )?;

    service.set(
        "GetPlatform",
        lua.create_function(|lua, _: LuaMultiValue| {
            let enum_table: LuaTable = lua.globals().get("Enum")?;
            let platform: LuaTable = enum_table.get("Platform")?;
            platform.get::<LuaValue>("PC")
        })?,
    )?;

    service.set(
        "GetMouseLocation",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaVector2 { x: 0.0, y: 0.0 }))?,
    )?;

    service.set(
        "GetFocusedTextBox",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
    )?;

    for name in [
        "InputBegan",
        "InputChanged",
        "InputEnded",
        "TextBoxFocused",
        "TextBoxFocusReleased",
        "WindowFocused",
        "WindowFocusReleased",
    ] {
        service.set(name, make_signal(lua, shared.clone(), u32::MAX - 3, name)?)?;
    }

    globals.set("_IYUserInputService", service)?;

    Ok(())
}

fn install_run_service(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let service = lua.create_table()?;

    service.set("ClassName", "RunService")?;
    service.set(
        "IsClient",
        lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
    )?;
    service.set(
        "IsServer",
        lua.create_function(|_, _: LuaMultiValue| Ok(false))?,
    )?;
    service.set(
        "IsStudio",
        lua.create_function(|_, _: LuaMultiValue| Ok(false))?,
    )?;

    service.set(
        "BindToRenderStep",
        lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
    )?;
    service.set(
        "UnbindFromRenderStep",
        lua.create_function(|_, _: LuaMultiValue| Ok(()))?,
    )?;

    for name in ["RenderStepped", "Heartbeat", "Stepped"] {
        service.set(name, make_signal(lua, shared.clone(), u32::MAX - 4, name)?)?;
    }

    globals.set("_IYRunService", service)?;

    Ok(())
}

/// Creates local tweens for supported scalar, `Color3`, and `UDim2` properties.
fn install_tween_service(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let service = lua.create_table()?;
    service.set("ClassName", "TweenService")?;

    let create_shared = shared.clone();

    service.set(
        "Create",
        lua.create_function(
            move |lua,
                  (self_table, instance, info, goals): (
                LuaTable,
                LuaAnyUserData,
                LuaTable,
                LuaTable,
            )| {
                let _ = &self_table;
                let target_id = instance.borrow::<LuaInstance>()?.id;
                let shared: Shared = create_shared.clone();
                let duration = info.get::<Option<f64>>("Time")?.unwrap_or(1.0).max(0.0);
                let delay = info
                    .get::<Option<f64>>("DelayTime")?
                    .unwrap_or(0.0)
                    .max(0.0);
                let repeat_count = info.get::<Option<i64>>("RepeatCount")?.unwrap_or(0).max(-1);
                let reverses = info.get::<Option<bool>>("Reverses")?.unwrap_or(false);
                let style = info
                    .get::<LuaValue>("EasingStyle")
                    .map(|value| enum_name(&value))
                    .unwrap_or_default();
                let direction = info
                    .get::<LuaValue>("EasingDirection")
                    .map(|value| enum_name(&value))
                    .unwrap_or_default();
                let style = if style.is_empty() {
                    "Quad".to_string()
                } else {
                    style
                };
                let direction = if direction.is_empty() {
                    "Out".to_string()
                } else {
                    direction
                };
                let tween = lua.create_table()?;
                let id = {
                    let mut state = shared.borrow_mut();
                    let id = state.next_tween_id;
                    state.next_tween_id = state.next_tween_id.wrapping_add(1).max(1);
                    id
                };
                let owner_id = u32::MAX - 100 - id;
                let completed = make_signal(lua, shared.clone(), owner_id, "Completed")?;
                tween.set("Completed", completed)?;
                tween.set("PlaybackState", playback_state(lua, "Begin")?)?;

                let play_shared = shared.clone();
                let play_goals = goals.clone();
                let play_tween = tween.clone();

                tween.set(
                    "Play",
                    lua.create_function(move |lua, _: LuaMultiValue| {
                        if play_shared
                            .borrow()
                            .active_tweens
                            .iter()
                            .any(|active| active.id == id)
                        {
                            return Ok(());
                        }

                        let properties = {
                            let state = play_shared.borrow();
                            let Some(node) = state.tree.get(target_id) else {
                                return Ok(());
                            };
                            play_goals
                                .pairs::<String, LuaValue>()
                                .filter_map(|pair| {
                                    let (name, value) = pair.ok()?;
                                    let goal = tween_value(&value)?;
                                    let start = read_tween_property(node, &name)?;
                                    same_tween_type(&start, &goal).then_some(TweenProperty {
                                        name,
                                        start,
                                        goal,
                                    })
                                })
                                .collect::<Vec<_>>()
                        };

                        let tween_table = lua.create_registry_value(play_tween.clone())?;
                        {
                            let mut state = play_shared.borrow_mut();
                            state.active_tweens.push(ActiveTween {
                                id,
                                target: target_id,
                                owner_id,
                                duration,
                                delay,
                                repeat_count,
                                reverses,
                                style: style.clone(),
                                direction: direction.clone(),
                                elapsed: 0.0,
                                properties,
                                tween_table,
                            });
                            state.dirty = true;
                        }
                        play_tween.set(
                            "PlaybackState",
                            playback_state(lua, if delay > 0.0 { "Delayed" } else { "Playing" })?,
                        )?;
                        Ok(())
                    })?,
                )?;

                let cancel_shared = shared.clone();
                tween.set(
                    "Cancel",
                    lua.create_function(move |lua, _: LuaMultiValue| {
                        let active = {
                            let mut state = cancel_shared.borrow_mut();
                            state
                                .active_tweens
                                .iter()
                                .position(|active| active.id == id)
                                .map(|index| state.active_tweens.remove(index))
                        };
                        if let Some(active) = active {
                            finish_tween(lua, &cancel_shared, active, "Cancelled")?;
                        }
                        Ok(())
                    })?,
                )?;

                Ok(tween)
            },
        )?,
    )?;

    globals.set("_IYTweenService", service)?;

    Ok(())
}

fn enum_name(value: &LuaValue) -> String {
    match value {
        LuaValue::String(value) => value.to_string_lossy().to_string(),
        LuaValue::UserData(value) => value
            .borrow::<LuaEnumItem>()
            .map(|item| item.name.clone())
            .unwrap_or_default(),
        LuaValue::Table(value) => value
            .get::<Option<String>>("Name")
            .ok()
            .flatten()
            .unwrap_or_default(),
        _ => String::new(),
    }
}

fn playback_state(lua: &Lua, name: &str) -> LuaResult<LuaValue> {
    Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
        name: name.to_string(),
        value: 0,
    })?))
}

fn tween_value(value: &LuaValue) -> Option<TweenValue> {
    match value {
        LuaValue::Number(number) => Some(TweenValue::Number(*number as f32)),
        LuaValue::Integer(integer) => Some(TweenValue::Number(*integer as f32)),
        LuaValue::UserData(value) => {
            if let Ok(color) = value.borrow::<LuaColor3>() {
                return Some(TweenValue::Color(crate::math::Color::new(
                    color.r, color.g, color.b, 1.0,
                )));
            }
            value.borrow::<LuaUDim2>().ok().map(|udim| {
                TweenValue::UDim2(crate::instance::UDim2 {
                    x_scale: udim.x_scale,
                    x_offset: udim.x_offset,
                    y_scale: udim.y_scale,
                    y_offset: udim.y_offset,
                })
            })
        }
        _ => None,
    }
}

fn read_tween_property(node: &crate::instance::Node, name: &str) -> Option<TweenValue> {
    let props = &node.props;
    match name {
        "BackgroundTransparency" => Some(TweenValue::Number(props.background_transparency)),
        "TextTransparency" => Some(TweenValue::Number(props.text_transparency)),
        "ImageTransparency" => Some(TweenValue::Number(props.image_transparency)),
        "TextSize" => Some(TweenValue::Number(props.text_size)),
        "Thickness" => Some(TweenValue::Number(props.stroke_thickness)),
        "BackgroundColor3" => Some(TweenValue::Color(props.background_color)),
        "TextColor3" => Some(TweenValue::Color(props.text_color)),
        "Size" => Some(TweenValue::UDim2(props.size)),
        "Position" => Some(TweenValue::UDim2(props.position)),
        _ => None,
    }
}

fn same_tween_type(left: &TweenValue, right: &TweenValue) -> bool {
    matches!(
        (left, right),
        (TweenValue::Number(_), TweenValue::Number(_))
            | (TweenValue::Color(_), TweenValue::Color(_))
            | (TweenValue::UDim2(_), TweenValue::UDim2(_))
    )
}

fn interpolate_tween_value(start: &TweenValue, goal: &TweenValue, alpha: f32) -> TweenValue {
    match (start, goal) {
        (TweenValue::Number(start), TweenValue::Number(goal)) => {
            TweenValue::Number(start + (goal - start) * alpha)
        }
        (TweenValue::Color(start), TweenValue::Color(goal)) => {
            TweenValue::Color(crate::math::Color::new(
                start.r + (goal.r - start.r) * alpha,
                start.g + (goal.g - start.g) * alpha,
                start.b + (goal.b - start.b) * alpha,
                start.a + (goal.a - start.a) * alpha,
            ))
        }
        (TweenValue::UDim2(start), TweenValue::UDim2(goal)) => {
            TweenValue::UDim2(crate::instance::UDim2 {
                x_scale: start.x_scale + (goal.x_scale - start.x_scale) * alpha,
                x_offset: start.x_offset + (goal.x_offset - start.x_offset) * alpha,
                y_scale: start.y_scale + (goal.y_scale - start.y_scale) * alpha,
                y_offset: start.y_offset + (goal.y_offset - start.y_offset) * alpha,
            })
        }
        _ => start.clone(),
    }
}

fn write_tween_property(node: &mut crate::instance::Node, name: &str, value: &TweenValue) {
    let props = &mut node.props;
    match (name, value) {
        ("BackgroundTransparency", TweenValue::Number(value)) => {
            props.background_transparency = value.clamp(0.0, 1.0)
        }
        ("TextTransparency", TweenValue::Number(value)) => {
            props.text_transparency = value.clamp(0.0, 1.0)
        }
        ("ImageTransparency", TweenValue::Number(value)) => {
            props.image_transparency = value.clamp(0.0, 1.0)
        }
        ("TextSize", TweenValue::Number(value)) => props.text_size = value.max(1.0),
        ("Thickness", TweenValue::Number(value)) => props.stroke_thickness = value.max(0.0),
        ("BackgroundColor3", TweenValue::Color(value)) => props.background_color = *value,
        ("TextColor3", TweenValue::Color(value)) => props.text_color = *value,
        ("Size", TweenValue::UDim2(value)) => props.size = *value,
        ("Position", TweenValue::UDim2(value)) => props.position = *value,
        _ => {}
    }
}

fn tween_progress(tween: &ActiveTween) -> (f32, bool, bool) {
    let active_time = tween.elapsed - tween.delay;
    if active_time < 0.0 {
        return (0.0, false, true);
    }
    if tween.duration <= f64::EPSILON {
        return (1.0, true, false);
    }

    let total_legs = tween.repeat_count.saturating_add(1);
    let total_duration = tween.duration * total_legs.max(1) as f64;
    if tween.repeat_count >= 0 && active_time >= total_duration {
        let last_leg = tween.repeat_count;
        let final_progress = if tween.reverses && last_leg % 2 == 1 {
            0.0
        } else {
            1.0
        };
        return (final_progress, true, false);
    }

    let leg = (active_time / tween.duration).floor() as i64;
    let mut progress = ((active_time / tween.duration) - leg as f64) as f32;
    if tween.reverses && leg % 2 == 1 {
        progress = 1.0 - progress;
    }
    (progress.clamp(0.0, 1.0), false, false)
}

fn ease(progress: f32, style: &str, direction: &str) -> f32 {
    let t = progress.clamp(0.0, 1.0);
    let base = |value: f32| match style {
        "Sine" => 1.0 - (value * std::f32::consts::FRAC_PI_2).cos(),
        "Quad" => value * value,
        "Cubic" => value.powi(3),
        "Quart" => value.powi(4),
        "Quint" => value.powi(5),
        "Exponential" => {
            if value == 0.0 {
                0.0
            } else {
                2.0_f32.powf(10.0 * value - 10.0)
            }
        }
        "Circular" => 1.0 - (1.0 - value * value).sqrt(),
        "Back" => {
            let c1 = 1.70158;
            let c3 = c1 + 1.0;
            c3 * value.powi(3) - c1 * value.powi(2)
        }
        "Bounce" => {
            if value < 1.0 / 2.75 {
                7.5625 * value * value
            } else if value < 2.0 / 2.75 {
                let x = value - 1.5 / 2.75;
                7.5625 * x * x + 0.75
            } else if value < 2.5 / 2.75 {
                let x = value - 2.25 / 2.75;
                7.5625 * x * x + 0.9375
            } else {
                let x = value - 2.625 / 2.75;
                7.5625 * x * x + 0.984375
            }
        }
        "Elastic" => {
            if value == 0.0 || value == 1.0 {
                value
            } else {
                -2.0_f32.powf(10.0 * value - 10.0)
                    * ((value * 10.0 - 10.75) * (2.0 * std::f32::consts::PI / 3.0)).sin()
            }
        }
        _ => value,
    };

    match direction {
        "In" => base(t),
        "InOut" => {
            if t < 0.5 {
                (1.0 - base(1.0 - 2.0 * t)) / 2.0
            } else {
                (1.0 + base(2.0 * t - 1.0)) / 2.0
            }
        }
        _ => 1.0 - base(1.0 - t),
    }
}

pub fn advance_tweens(lua: &Lua, shared: &Shared, delta_time: f64) {
    let completed = {
        let mut state = shared.borrow_mut();
        let active = std::mem::take(&mut state.active_tweens);
        let mut remaining = Vec::new();
        let mut completed = Vec::new();

        for mut tween in active {
            tween.elapsed += delta_time.max(0.0);
            let (progress, done, delayed) = tween_progress(&tween);
            if let Some(node) = state.tree.get_mut(tween.target) {
                let eased = ease(progress, &tween.style, &tween.direction);
                for property in &tween.properties {
                    let value = if done {
                        if tween.reverses && tween.repeat_count % 2 == 1 {
                            &property.start
                        } else {
                            &property.goal
                        }
                    } else {
                        let value = interpolate_tween_value(&property.start, &property.goal, eased);
                        write_tween_property(node, &property.name, &value);
                        continue;
                    };
                    write_tween_property(node, &property.name, value);
                }
                state.dirty = true;
            }

            if done {
                completed.push(tween);
            } else {
                let status = if delayed { "Delayed" } else { "Playing" };
                if let Ok(table) = lua.registry_value::<LuaTable>(&tween.tween_table) {
                    if let Ok(value) = playback_state(lua, status) {
                        let _ = table.set("PlaybackState", value);
                    }
                }
                remaining.push(tween);
            }
        }

        state.active_tweens = remaining;
        completed
    };

    for tween in completed {
        if let Err(error) = finish_tween(lua, shared, tween, "Completed") {
            log::warn!("failed to finish tween: {error}");
        }
    }
}

fn finish_tween(lua: &Lua, shared: &Shared, tween: ActiveTween, status: &str) -> LuaResult<()> {
    if let Ok(table) = lua.registry_value::<LuaTable>(&tween.tween_table) {
        table.set("PlaybackState", playback_state(lua, status)?)?;
    }
    let payload = LuaMultiValue::from_vec(vec![playback_state(lua, status)?]);
    let listeners: Vec<LuaFunction> = {
        let state = shared.borrow();
        state
            .signals
            .get(&(tween.owner_id, "Completed".to_string()))
            .map(|keys| {
                keys.iter()
                    .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                    .collect()
            })
            .unwrap_or_default()
    };
    for listener in listeners {
        spawn_listener(lua, &listener, payload.clone());
    }
    lua.remove_registry_value(tween.tween_table)?;
    Ok(())
}

/// A minimal `workspace`: camera, gravity and a few signals. IY mostly reads
/// `CurrentCamera` and connects `DescendantAdded`.
fn install_workspace(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let workspace = lua.create_table()?;

    workspace.set("ClassName", "Workspace")?;
    workspace.set("Name", "Workspace")?;
    workspace.set("Gravity", 196.2)?;
    workspace.set("FallenPartsDestroyHeight", -500.0)?;
    workspace.set("DistributedGameTime", 0.0)?;
    workspace.set("StreamingEnabled", false)?;

    let camera = lua.create_table()?;
    camera.set("ClassName", "Camera")?;
    camera.set("Name", "Camera")?;
    camera.set("FieldOfView", 70.0)?;
    camera.set("CameraType", "Custom")?;
    camera.set("CameraSubject", LuaValue::Nil)?;
    camera.set("CFrame", lua.create_table()?)?;
    let viewport = shared.borrow().viewport;
    camera.set(
        "ViewportSize",
        lua.create_userdata(LuaVector2 {
            x: viewport.width,
            y: viewport.height,
        })?,
    )?;

    let position = lua.create_table()?;
    position.set("X", 0.0)?;
    position.set("Y", 0.0)?;
    position.set("Z", 0.0)?;
    camera.set("Position", position)?;

    let look = lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?;
    camera.set("WorldToViewportPoint", look.clone())?;
    camera.set("WorldToScreenPoint", look)?;

    workspace.set("CurrentCamera", camera)?;

    for name in [
        "DescendantAdded",
        "DescendantRemoving",
        "ChildAdded",
        "ChildRemoved",
    ] {
        workspace.set(name, make_signal(lua, shared.clone(), u32::MAX - 5, name)?)?;
    }

    workspace.set(
        "GetChildren",
        lua.create_function(|_, _: LuaMultiValue| Ok(Vec::<LuaValue>::new()))?,
    )?;

    workspace.set(
        "GetDescendants",
        lua.create_function(|_, _: LuaMultiValue| Ok(Vec::<LuaValue>::new()))?,
    )?;

    workspace.set(
        "FindFirstChild",
        lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
    )?;

    let changed_shared = shared.clone();
    workspace.set(
        "GetPropertyChangedSignal",
        lua.create_function(move |lua, _args: LuaMultiValue| {
            make_signal(lua, changed_shared.clone(), u32::MAX - 5, "Changed")
        })?,
    )?;

    workspace.set(
        "IsA",
        lua.create_function(|_, args: LuaMultiValue| {
            Ok(last_string(&args).as_deref() == Some("Workspace"))
        })?,
    )?;

    // The camera needs its own change signals plus the instance ones IY hooks.
    let camera_changed_shared = shared.clone();
    if let Ok(camera) = workspace.get::<LuaTable>("CurrentCamera") {
        camera.set(
            "GetPropertyChangedSignal",
            lua.create_function(move |lua, _args: LuaMultiValue| {
                make_signal(lua, camera_changed_shared.clone(), u32::MAX - 6, "Changed")
            })?,
        )?;

        for name in [
            "AncestryChanged",
            "ChildAdded",
            "ChildRemoved",
            "Changed",
            "Destroying",
        ] {
            let camera_signal_shared = shared.clone();
            camera.set(
                name,
                make_signal(lua, camera_signal_shared, u32::MAX - 6, name)?,
            )?;
        }

        camera.set("Parent", workspace.clone())?;

        camera.set(
            "IsA",
            lua.create_function(|_, args: LuaMultiValue| {
                Ok(last_string(&args).as_deref() == Some("Camera"))
            })?,
        )?;
    }

    globals.set("workspace", workspace.clone())?;
    globals.set("Workspace", workspace)?;

    Ok(())
}

#[cfg(test)]
mod tween_tests {
    use super::*;
    use crate::bindings::HostState;
    use crate::drawing::DrawingStore;
    use crate::fs::Workspace;
    use crate::instance::Tree;
    use crate::math::Rect;
    use std::cell::RefCell;
    use std::rc::Rc;

    fn test_shared() -> (Shared, InstanceId) {
        let workspace_path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../workspace");
        let mut tree = Tree::new();
        let target = tree.create(Class::Frame, None);
        let shared = Rc::new(RefCell::new(HostState {
            tree,
            viewport: Rect::new(0.0, 0.0, 640.0, 480.0),
            drawing: DrawingStore::new(),
            workspace: Workspace::new(workspace_path).unwrap(),
            dirty: false,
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
        (shared, target)
    }

    #[test]
    fn tween_interpolates_reverses_and_completes_once() {
        let lua = Lua::new();
        let globals = lua.globals();
        let (shared, target) = test_shared();
        install_tween_service(&lua, &globals, shared.clone()).unwrap();

        let instance = lua
            .create_userdata(LuaInstance {
                id: target,
                shared: shared.clone(),
            })
            .unwrap();
        globals.set("target", instance).unwrap();
        lua.load(
            r#"
                TweenService = _IYTweenService
                local info = {
                    Time = 1,
                    EasingStyle = 'Linear',
                    EasingDirection = 'In',
                    RepeatCount = 1,
                    Reverses = true,
                }
                local tween = TweenService:Create(target, info, {BackgroundTransparency = 1})
                local completed = 0
                tween.Completed:Connect(function(state)
                    assert(state.Name == 'Completed')
                    completed += 1
                end)
                tween:Play()
                assert(tween.PlaybackState.Name == 'Playing')
                testTween = tween
                testCompleted = function() return completed end
            "#,
        )
        .exec()
        .unwrap();

        advance_tweens(&lua, &shared, 0.5);
        assert!(
            (shared
                .borrow()
                .tree
                .get(target)
                .unwrap()
                .props
                .background_transparency
                - 0.5)
                .abs()
                < 0.001
        );
        advance_tweens(&lua, &shared, 0.5);
        assert!(
            (shared
                .borrow()
                .tree
                .get(target)
                .unwrap()
                .props
                .background_transparency
                - 1.0)
                .abs()
                < 0.001
        );
        advance_tweens(&lua, &shared, 0.5);
        assert!(
            (shared
                .borrow()
                .tree
                .get(target)
                .unwrap()
                .props
                .background_transparency
                - 0.5)
                .abs()
                < 0.001
        );
        advance_tweens(&lua, &shared, 0.5);
        assert!(
            shared
                .borrow()
                .tree
                .get(target)
                .unwrap()
                .props
                .background_transparency
                .abs()
                < 0.001
        );
        let playback_state: String = lua
            .load("return testTween.PlaybackState.Name")
            .eval()
            .unwrap();
        let completed: i64 = lua.load("return testCompleted()").eval().unwrap();
        assert_eq!(playback_state, "Completed");
        assert_eq!(completed, 1);

        advance_tweens(&lua, &shared, 1.0);
        let completed: i64 = lua.load("return testCompleted()").eval().unwrap();
        assert_eq!(completed, 1);
        lua.load(
            r#"
                local cancelled = 0
                local tween = TweenService:Create(target, {Time = 5}, {
                    BackgroundTransparency = 0.25,
                })
                tween.Completed:Connect(function(state)
                    assert(state.Name == 'Cancelled')
                    cancelled += 1
                end)
                tween:Play()
                tween:Cancel()
                assert(tween.PlaybackState.Name == 'Cancelled')
                assert(cancelled == 1)
            "#,
        )
        .exec()
        .unwrap();

        {
            let mut state = shared.borrow_mut();
            let node = state.tree.get_mut(target).unwrap();
            node.props.background_color = crate::math::Color::new(0.0, 0.0, 0.0, 1.0);
            node.props.size = crate::instance::UDim2::from_offset(0.0, 0.0);
        }
        globals
            .set(
                "colorGoal",
                lua.create_userdata(LuaColor3 {
                    r: 1.0,
                    g: 0.0,
                    b: 0.0,
                })
                .unwrap(),
            )
            .unwrap();
        globals
            .set(
                "sizeGoal",
                lua.create_userdata(LuaUDim2 {
                    x_scale: 0.5,
                    x_offset: 100.0,
                    y_scale: 0.0,
                    y_offset: 80.0,
                })
                .unwrap(),
            )
            .unwrap();
        lua.load(
            r#"
                local tween = TweenService:Create(target, {
                    Time = 2,
                    EasingStyle = 'Linear',
                }, {
                    BackgroundColor3 = colorGoal,
                    Size = sizeGoal,
                })
                tween:Play()
            "#,
        )
        .exec()
        .unwrap();
        advance_tweens(&lua, &shared, 1.0);
        {
            let state = shared.borrow();
            let props = &state.tree.get(target).unwrap().props;
            assert!((props.background_color.r - 0.5).abs() < 0.001);
            assert!((props.background_color.g).abs() < 0.001);
            assert!((props.size.x_scale - 0.25).abs() < 0.001);
            assert!((props.size.x_offset - 50.0).abs() < 0.001);
            assert!((props.size.y_offset - 40.0).abs() < 0.001);
        }
    }

    #[test]
    fn easing_supports_common_styles_and_directions() {
        assert!((ease(0.5, "Quad", "In") - 0.25).abs() < 0.001);
        assert!((ease(0.5, "Quad", "Out") - 0.75).abs() < 0.001);
        assert!((ease(0.5, "Quad", "InOut") - 0.5).abs() < 0.001);
        assert!((ease(0.0, "Elastic", "Out")).abs() < 0.001);
        assert!((ease(1.0, "Bounce", "Out") - 1.0).abs() < 0.001);
    }
}

/// Adds a signal to a service table (kept for future services).
pub fn add_service_signal(
    lua: &Lua,
    service: &LuaTable,
    name: &'static str,
    shared: Shared,
) -> LuaResult<()> {
    service.set(name, make_signal(lua, shared, u32::MAX - 9, name)?)?;
    Ok(())
}

fn install_http_service(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    let service = lua.create_table()?;
    service.set("ClassName", "HttpService")?;

    // JSON round-trip. Values are encoded by a Luau-side implementation so any
    // table shape (including nested arrays/objects) is handled consistently.
    service.set(
        "JSONEncode",
        lua.load(
            r#"
            return function(self, value)
                local function esc(text)
                    return '"' .. tostring(text):gsub('[%c"\\]', function(ch)
                        if ch == '"' then return '\\"' end
                        if ch == '\\' then return '\\\\' end
                        if ch == '\n' then return '\\n' end
                        if ch == '\r' then return '\\r' end
                        if ch == '\t' then return '\\t' end
                        return string.format('\\u%04x', string.byte(ch))
                    end) .. '"'
                end

                local function encode(value)
                    local valueType = type(value)
                    if valueType == 'nil' then return 'null' end
                    if valueType == 'boolean' then return value and 'true' or 'false' end
                    if valueType == 'number' then return tostring(value) end
                    if valueType == 'string' then return esc(value) end

                    if valueType ~= 'table' then return 'null' end

                    local count = 0
                    for _ in pairs(value) do count = count + 1 end

                    local isArray = count > 0
                    for key in pairs(value) do
                        if type(key) ~= 'number' then isArray = false break end
                    end

                    local parts = {}
                    if isArray then
                        for index, item in ipairs(value) do
                            parts[#parts + 1] = encode(item)
                        end
                        return '[' .. table.concat(parts, ',') .. ']'
                    end

                    for key, item in pairs(value) do
                        parts[#parts + 1] = esc(tostring(key)) .. ':' .. encode(item)
                    end
                    return '{' .. table.concat(parts, ',') .. '}'
                end

                return encode(value)
            end
            "#,
        )
        .eval::<LuaFunction>()?,
    )?;

    service.set(
        "JSONDecode",
        lua.load(
            r#"
            return function(self, text)
                -- Minimal decoder sufficient for saved settings blobs.
                local position = 1

                local function skip()
                    while position <= #text and text:sub(position, position):match('%s') do
                        position = position + 1
                    end
                end

                local parseValue

                local function parseString()
                    position = position + 1
                    local out = {}

                    while position <= #text do
                        local ch = text:sub(position, position)
                        if ch == '"' then
                            position = position + 1
                            return table.concat(out)
                        elseif ch == '\\' then
                            local next_ch = text:sub(position + 1, position + 1)
                            local map = { n = '\n', r = '\r', t = '\t', b = '\b', f = '\f', ['"'] = '"', ['\\'] = '\\', ['/'] = '/' }
                            if map[next_ch] then
                                out[#out + 1] = map[next_ch]
                                position = position + 2
                            elseif next_ch == 'u' then
                                local code = tonumber(text:sub(position + 2, position + 5), 16) or 63
                                out[#out + 1] = utf8.char(code)
                                position = position + 6
                            else
                                position = position + 1
                            end
                        else
                            out[#out + 1] = ch
                            position = position + 1
                        end
                    end

                    return table.concat(out)
                end

                function parseValue()
                    skip()
                    local ch = text:sub(position, position)

                    if ch == '{' then
                        position = position + 1
                        local object = {}
                        skip()
                        if text:sub(position, position) == '}' then
                            position = position + 1
                            return object
                        end

                        while true do
                            skip()
                            local key = parseString()
                            skip()
                            position = position + 1 -- colon
                            object[key] = parseValue()
                            skip()
                            local sep = text:sub(position, position)
                            position = position + 1
                            if sep == '}' then break end
                        end

                        return object
                    elseif ch == '[' then
                        position = position + 1
                        local array = {}
                        skip()
                        if text:sub(position, position) == ']' then
                            position = position + 1
                            return array
                        end

                        while true do
                            array[#array + 1] = parseValue()
                            skip()
                            local sep = text:sub(position, position)
                            position = position + 1
                            if sep == ']' then break end
                        end

                        return array
                    elseif ch == '"' then
                        return parseString()
                    else
                        local literal = text:match('^[%w%.%-%+]+', position)
                        position = position + #literal
                        if literal == 'true' then return true end
                        if literal == 'false' then return false end
                        if literal == 'null' then return nil end
                        return tonumber(literal)
                    end
                end

                local ok, result = pcall(parseValue)
                if not ok then
                    error('JSONDecode failed: ' .. tostring(result), 0)
                end
                return result
            end
            "#,
        )
        .eval::<LuaFunction>()?,
    )?;

    service.set(
        "GetAsync",
        lua.create_function(|lua, args: LuaMultiValue| {
            let Some(url) = last_string(&args) else {
                return Err(LuaError::RuntimeError(
                    "GetAsync expects a URL string".into(),
                ));
            };

            log::info!("HttpService:GetAsync({url})");

            match crate::net::http_get(&url) {
                Ok(body) => Ok(LuaValue::String(lua.create_string(&body)?)),
                Err(error) => Err(LuaError::RuntimeError(format!("GetAsync: {error}"))),
            }
        })?,
    )?;

    service.set(
        "PostAsync",
        lua.create_function(|_, _: LuaMultiValue| Ok("{}"))?,
    )?;

    service.set(
        "RequestAsync",
        lua.create_function(|lua, args: LuaMultiValue| {
            let values: Vec<LuaValue> = args.into_iter().collect();
            let options = values.iter().find_map(|value| match value {
                LuaValue::Table(table) => Some(table),
                _ => None,
            });
            let url = options
                .and_then(|table| table.get::<String>("Url").ok())
                .unwrap_or_default();
            match crate::net::http_get(&url) {
                Ok(body) => {
                    let response = lua.create_table()?;
                    response.set("Success", true)?;
                    response.set("StatusCode", 200)?;
                    response.set("StatusMessage", "OK")?;
                    response.set("Headers", lua.create_table()?)?;
                    response.set("Body", String::from_utf8_lossy(&body).into_owned())?;
                    Ok(LuaValue::Table(response))
                }
                Err(error) => {
                    let response = lua.create_table()?;
                    response.set("Success", false)?;
                    response.set("StatusCode", 0)?;
                    response.set("StatusMessage", error.to_string())?;
                    response.set("Headers", lua.create_table()?)?;
                    response.set("Body", "")?;
                    Ok(LuaValue::Table(response))
                }
            }
        })?,
    )?;

    service.set(
        "GenerateGUID",
        lua.create_function(|_, _: LuaMultiValue| {
            Ok(format!(
                "{:08x}-0000-4000-8000-000000000000",
                std::process::id()
            ))
        })?,
    )?;

    service.set(
        "UrlEncode",
        lua.create_function(|_, text: String| {
            let mut encoded = String::new();

            for byte in text.bytes() {
                match byte {
                    b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                        encoded.push(byte as char)
                    }
                    _ => encoded.push_str(&format!("%{byte:02X}")),
                }
            }

            Ok(encoded)
        })?,
    )?;

    globals.set("_IYHttpService", service)?;

    Ok(())
}

/// `HttpService:JSONEncode` / `JSONDecode` for tables the host can represent.
fn install_json(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    globals.set(
        "__inhaler_json_encode",
        lua.create_function(|_, value: LuaValue| {
            fn encode(value: LuaValue, out: &mut String) {
                match value {
                    LuaValue::Nil => out.push_str("null"),
                    LuaValue::Boolean(flag) => {
                        out.push_str(if flag { "true" } else { "false" })
                    }
                    LuaValue::Integer(integer) => out.push_str(&integer.to_string()),
                    LuaValue::Number(number) => out.push_str(&number.to_string()),
                    LuaValue::String(text) => {
                        out.push('"');
                        out.push_str(&text.to_string_lossy().replace('\\', "\\\\").replace('"', "\\\""));
                        out.push('"');
                    }
                    LuaValue::Table(table) => {
                        let mut entries: Vec<(LuaValue, LuaValue)> =
                            table.clone().pairs::<LuaValue, LuaValue>().flatten().collect();

                        let is_array = entries
                            .iter()
                            .enumerate()
                            .all(|(index, (key, _))| {
                                matches!(key, LuaValue::Integer(value) if *value as usize == index + 1)
                            });

                        entries.sort_by_key(|(key, _)| match key {
                            LuaValue::Integer(value) => *value,
                            _ => i64::MIN,
                        });

                        if is_array {
                            out.push('[');

                            for (index, (_, item)) in entries.into_iter().enumerate() {
                                if index > 0 {
                                    out.push(',');
                                }

                                encode(item, out);
                            }

                            out.push(']');
                        } else {
                            out.push('{');

                            for (index, (key, item)) in entries.into_iter().enumerate() {
                                if index > 0 {
                                    out.push(',');
                                }

                                out.push('"');
                                out.push_str(&match key {
                                    LuaValue::String(text) => text.to_string_lossy().to_string(),
                                    LuaValue::Integer(value) => value.to_string(),
                                    _ => String::new(),
                                });
                                out.push_str("\":");
                                encode(item, out);
                            }

                            out.push('}');
                        }
                    }
                    _ => out.push_str("null"),
                }
            }

            let mut out = String::new();
            encode(value, &mut out);
            Ok(out)
        })?,
    )?;

    Ok(())
}

/// Attributes, `Clone`, `FindFirstChildWhichIsA` and friends on `LuaInstance`.
pub fn install_instance_extras(lua: &Lua, shared: Shared) -> LuaResult<()> {
    let metatable = lua.create_table()?;

    // Additional instance behaviour is added through the existing userdata impl;
    // this keeps a handle around for future hooks.
    let _ = (metatable, shared);
    Ok(())
}

/// Creates a `PlayerGui`-like `Folder` under the root for scripts to parent into.
pub fn ensure_player_gui(shared: &Shared) -> InstanceId {
    let mut state = shared.borrow_mut();
    let root = state.tree.root;

    if let Some(existing) = state.tree.find_first_child(root, "PlayerGui") {
        return existing;
    }

    let id = state
        .tree
        .create(Class::Folder, Some("PlayerGui".to_string()));
    state.tree.set_parent(id, Some(root));
    id
}
