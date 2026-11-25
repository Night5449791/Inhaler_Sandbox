//! Luau bindings: exposes `Drawing`, `Instance`, `Enum`, filesystem functions
//! and the handful of executor globals scripts rely on.
//!
//! Design notes:
//!   * Drawing objects are userdata holding a `u32` id into `DrawingStore`.
//!     Property reads/writes go through `__index`/`__newindex`, so `box.Size = …`
//!     works exactly like the pure-Luau version.
//!   * Instances are userdata holding an `InstanceId` into `Tree`.
//!   * Shared state lives in an `Rc<RefCell<HostState>>` cloned into each closure.
//!     The render thread never touches it while Luau runs, so a plain RefCell is
//!     enough; the interpreter is single-threaded.

use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

use mlua::prelude::*;

use crate::drawing::{DrawingStore, DrawingType};
use crate::fs::Workspace;
use crate::instance::{Class, InstanceId, Tree};
use crate::math::{Color, Rect};

/// Everything scripts can mutate. Rendered once per frame by the main loop.
pub struct HostState {
    pub tree: Tree,
    /// Current physical viewport used to resolve absolute GUI properties.
    pub viewport: Rect,
    pub drawing: DrawingStore,
    pub workspace: Workspace,
    /// Set when a frame should be redrawn.
    pub dirty: bool,
    /// Frame currently being dragged with the left button.
    pub drag: Option<DragState>,
    /// Event listeners keyed by `(instance id, event name)`.
    pub signals: HashMap<(u32, String), Vec<LuaRegistryKey>>,
    /// Instance id of the TextBox that currently has keyboard focus.
    pub focused: Option<u32>,
    /// Focus changes requested by a script (`CaptureFocus`/`ReleaseFocus`).
    ///
    /// The hosting `App` cannot be borrowed from Luau, so it drains this queue
    /// after the chunk yields and fires `Focused`/`FocusLost` like a real click.
    /// Entries are `(instance id, Some(enter_pressed))` for release and
    /// `(instance id, None)` for capture.
    pub focus_requests: Vec<(u32, Option<bool>)>,
    /// Values for non-scalar properties (Enum items, Color3, tables).
    /// Indices are referenced by `instance::MiscValue::Lua`.
    pub misc_values: Vec<LuaValue>,
    /// Pending exit request from `game:Shutdown()`-alike helpers.
    pub should_exit: bool,
    /// `__test.input` capture target: keeps receiving events until `end`.
    pub test_input_target: Option<u32>,
    /// `__test.input` MouseButton1 object, reused until the gesture ends.
    pub test_input_object: Option<LuaTable>,
    /// `__test.input` MouseMovement object, reused until the gesture ends.
    pub test_movement_object: Option<LuaTable>,
    /// TweenService work advanced by the frame loop.
    pub active_tweens: Vec<crate::roblox_api::ActiveTween>,
    pub next_tween_id: u32,
}

pub type Shared = Rc<RefCell<HostState>>;

/// Active left-button drag, tracked by the hosting `App`.
#[derive(Clone, Copy, Debug)]
pub struct DragState {
    pub instance: u32,
    /// Cursor position when the button went down, in physical pixels.
    pub start: (f32, f32),
    /// Frame `Position` offset when the drag began.
    pub origin: (f32, f32),
    /// Canvas position when the drag began (for `ScrollingFrame`).
    pub canvas_origin: (f32, f32),
}

/// `Color3.new(r, g, b)` / `Color3.fromRGB(r, g, b)`.
#[derive(Clone, Copy)]
pub struct LuaColor3 {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

fn rgb_to_hsv(r: f32, g: f32, b: f32) -> (f32, f32, f32) {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let delta = max - min;

    let hue = if delta == 0.0 {
        0.0
    } else if max == r {
        ((g - b) / delta).rem_euclid(6.0)
    } else if max == g {
        (b - r) / delta + 2.0
    } else {
        (r - g) / delta + 4.0
    };

    let saturation = if max == 0.0 { 0.0 } else { delta / max };
    (hue / 6.0, saturation, max)
}

fn hsv_to_rgb(h: f32, s: f32, v: f32) -> (f32, f32, f32) {
    let sector = (h * 6.0).rem_euclid(6.0);
    let chroma = v * s;
    let x = chroma * (1.0 - (sector % 2.0 - 1.0).abs());
    let match_value = v - chroma;

    let (r, g, b) = if sector < 1.0 {
        (chroma, x, 0.0)
    } else if sector < 2.0 {
        (x, chroma, 0.0)
    } else if sector < 3.0 {
        (0.0, chroma, x)
    } else if sector < 4.0 {
        (0.0, x, chroma)
    } else if sector < 5.0 {
        (x, 0.0, chroma)
    } else {
        (chroma, 0.0, x)
    };

    (
        (r + match_value).clamp(0.0, 1.0),
        (g + match_value).clamp(0.0, 1.0),
        (b + match_value).clamp(0.0, 1.0),
    )
}

impl LuaUserData for LuaColor3 {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("R", |_, this| Ok(this.r));
        fields.add_field_method_get("G", |_, this| Ok(this.g));
        fields.add_field_method_get("B", |_, this| Ok(this.b));
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_method("Lerp", |_, this, (other, alpha): (LuaAnyUserData, f32)| {
            let other = other.borrow::<LuaColor3>()?;
            Ok(LuaColor3 {
                r: this.r + (other.r - this.r) * alpha,
                g: this.g + (other.g - this.g) * alpha,
                b: this.b + (other.b - this.b) * alpha,
            })
        });

        methods.add_method("ToHSV", |_, this, ()| Ok(rgb_to_hsv(this.r, this.g, this.b)));

        methods.add_method("ToHex", |_, this, ()| {
            let red = (this.r * 255.0).round() as u8;
            let green = (this.g * 255.0).round() as u8;
            let blue = (this.b * 255.0).round() as u8;
            Ok(format!("#{red:02X}{green:02X}{blue:02X}"))
        });
    }
}

#[derive(Clone, Copy, Debug)]
pub struct LuaVector3 {
    pub x: f32,
    pub y: f32,
    pub z: f32,
}

impl LuaUserData for LuaVector3 {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("X", |_, this| Ok(this.x));
        fields.add_field_method_get("Y", |_, this| Ok(this.y));
        fields.add_field_method_get("Z", |_, this| Ok(this.z));
        fields.add_field_method_get("Magnitude", |_, this| {
            Ok((this.x * this.x + this.y * this.y + this.z * this.z).sqrt())
        });
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_meta_method(LuaMetaMethod::Sub, |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector3>()?;
            Ok(LuaVector3 {
                x: this.x - other.x,
                y: this.y - other.y,
                z: this.z - other.z,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Add, |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector3>()?;
            Ok(LuaVector3 {
                x: this.x + other.x,
                y: this.y + other.y,
                z: this.z + other.z,
            })
        });

        methods.add_meta_method(LuaMetaMethod::ToString, |_, this, ()| {
            Ok(format!("{}, {}, {}", this.x, this.y, this.z))
        });

        methods.add_method("Dot", |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector3>()?;
            Ok(this.x * other.x + this.y * other.y + this.z * other.z)
        });

        methods.add_meta_method(LuaMetaMethod::Mul, |_, this, other: LuaValue| match other {
            LuaValue::Number(number) => {
                let scale = number as f32;
                Ok(LuaVector3 {
                    x: this.x * scale,
                    y: this.y * scale,
                    z: this.z * scale,
                })
            }
            LuaValue::Integer(integer) => {
                let scale = integer as f32;
                Ok(LuaVector3 {
                    x: this.x * scale,
                    y: this.y * scale,
                    z: this.z * scale,
                })
            }
            LuaValue::UserData(ud) => {
                let other = ud.borrow::<LuaVector3>()?;
                Ok(LuaVector3 {
                    x: this.x * other.x,
                    y: this.y * other.y,
                    z: this.z * other.z,
                })
            }
            _ => Ok(*this),
        });

        methods.add_meta_method(LuaMetaMethod::Div, |_, this, other: LuaValue| {
            let scale = match other {
                LuaValue::Number(number) => number as f32,
                LuaValue::Integer(integer) => integer as f32,
                _ => 1.0,
            };

            let scale = if scale == 0.0 { 1.0 } else { scale };

            Ok(LuaVector3 {
                x: this.x / scale,
                y: this.y / scale,
                z: this.z / scale,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Unm, |_, this, ()| {
            Ok(LuaVector3 {
                x: -this.x,
                y: -this.y,
                z: -this.z,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Eq, |_, this, other: LuaAnyUserData| {
            let Ok(other) = other.borrow::<LuaVector3>() else {
                return Ok(false);
            };

            Ok((this.x - other.x).abs() < f32::EPSILON
                && (this.y - other.y).abs() < f32::EPSILON
                && (this.z - other.z).abs() < f32::EPSILON)
        });
    }
}

#[derive(Clone, Copy)]
pub struct LuaVector2 {
    pub x: f32,
    pub y: f32,
}

impl LuaUserData for LuaVector2 {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("X", |_, this| Ok(this.x));
        fields.add_field_method_get("Y", |_, this| Ok(this.y));
        fields.add_field_method_get("Magnitude", |_, this| {
            Ok((this.x * this.x + this.y * this.y).sqrt())
        });
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_method("Dot", |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector2>()?;
            Ok(this.x * other.x + this.y * other.y)
        });

        methods.add_meta_method(LuaMetaMethod::Add, |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector2>()?;
            Ok(LuaVector2 {
                x: this.x + other.x,
                y: this.y + other.y,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Sub, |_, this, other: LuaAnyUserData| {
            let other = other.borrow::<LuaVector2>()?;
            Ok(LuaVector2 {
                x: this.x - other.x,
                y: this.y - other.y,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Mul, |_, this, other: LuaValue| {
            let scale = match other {
                LuaValue::Number(number) => number as f32,
                LuaValue::Integer(integer) => integer as f32,
                _ => 1.0,
            };

            Ok(LuaVector2 {
                x: this.x * scale,
                y: this.y * scale,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Div, |_, this, other: LuaValue| {
            let scale = match other {
                LuaValue::Number(number) => number as f32,
                LuaValue::Integer(integer) => integer as f32,
                _ => 1.0,
            };

            let scale = if scale == 0.0 { 1.0 } else { scale };

            Ok(LuaVector2 {
                x: this.x / scale,
                y: this.y / scale,
            })
        });

        methods.add_meta_method(LuaMetaMethod::Eq, |_, this, other: LuaAnyUserData| {
            let Ok(other) = other.borrow::<LuaVector2>() else {
                return Ok(false);
            };

            Ok((this.x - other.x).abs() < f32::EPSILON && (this.y - other.y).abs() < f32::EPSILON)
        });

        methods.add_meta_method(LuaMetaMethod::ToString, |_, this, ()| {
            Ok(format!("{}, {}", this.x, this.y))
        });
    }
}

/// Roblox's `Rect` datatype (`Rect.new(min, max)` / `Rect.new(minX, minY, maxX, maxY)`).
///
/// Luraph-protected scripts import `Rect.new` from the environment even when
/// they never render a rect, so the constructor must exist.
#[derive(Clone, Copy, Default)]
pub struct LuaRect {
    pub min_x: f32,
    pub min_y: f32,
    pub max_x: f32,
    pub max_y: f32,
}

impl LuaUserData for LuaRect {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("Min", |_, this| {
            Ok(LuaVector2 {
                x: this.min_x,
                y: this.min_y,
            })
        });
        fields.add_field_method_get("Max", |_, this| {
            Ok(LuaVector2 {
                x: this.max_x,
                y: this.max_y,
            })
        });
        fields.add_field_method_get("Width", |_, this| Ok(this.max_x - this.min_x));
        fields.add_field_method_get("Height", |_, this| Ok(this.max_y - this.min_y));
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_meta_method(LuaMetaMethod::Eq, |_, this, other: LuaAnyUserData| {
            let Ok(other) = other.borrow::<LuaRect>() else {
                return Ok(false);
            };

            Ok((this.min_x - other.min_x).abs() < f32::EPSILON
                && (this.min_y - other.min_y).abs() < f32::EPSILON
                && (this.max_x - other.max_x).abs() < f32::EPSILON
                && (this.max_y - other.max_y).abs() < f32::EPSILON)
        });

        methods.add_meta_method(LuaMetaMethod::ToString, |_, this, ()| {
            Ok(format!(
                "{}, {}, {}, {}",
                this.min_x, this.min_y, this.max_x, this.max_y
            ))
        });
    }
}

impl From<LuaUDim2> for crate::instance::UDim2 {
    fn from(value: LuaUDim2) -> Self {
        Self {
            x_scale: value.x_scale,
            x_offset: value.x_offset,
            y_scale: value.y_scale,
            y_offset: value.y_offset,
        }
    }
}

impl From<crate::instance::UDim2> for LuaUDim2 {
    fn from(value: crate::instance::UDim2) -> Self {
        Self {
            x_scale: value.x_scale,
            x_offset: value.x_offset,
            y_scale: value.y_scale,
            y_offset: value.y_offset,
        }
    }
}

#[derive(Clone, Copy, Default)]
pub struct LuaUDim2 {
    pub x_scale: f32,
    pub x_offset: f32,
    pub y_scale: f32,
    pub y_offset: f32,
}

impl LuaUserData for LuaUDim2 {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("X", |lua, this| {
            let table = lua.create_table()?;
            table.set("Scale", this.x_scale)?;
            table.set("Offset", this.x_offset)?;
            Ok(table)
        });
        fields.add_field_method_get("Y", |lua, this| {
            let table = lua.create_table()?;
            table.set("Scale", this.y_scale)?;
            table.set("Offset", this.y_offset)?;
            Ok(table)
        });
        fields.add_field_method_get("XScale", |_, this| Ok(this.x_scale));
        fields.add_field_method_get("XOffset", |_, this| Ok(this.x_offset));
        fields.add_field_method_get("YScale", |_, this| Ok(this.y_scale));
        fields.add_field_method_get("YOffset", |_, this| Ok(this.y_offset));
    }
}

fn read_udim2(value: LuaValue) -> LuaResult<LuaUDim2> {
    match value {
        LuaValue::UserData(ud) => {
            let udim = ud.borrow::<LuaUDim2>()?;
            Ok(*udim)
        }
        LuaValue::Table(table) => Ok(LuaUDim2 {
            x_scale: table.get("XScale").unwrap_or(0.0),
            x_offset: table.get("XOffset").unwrap_or(0.0),
            y_scale: table.get("YScale").unwrap_or(0.0),
            y_offset: table.get("YOffset").unwrap_or(0.0),
        }),
        LuaValue::Number(value) => Ok(LuaUDim2 {
            x_scale: 0.0,
            x_offset: value as f32,
            y_scale: 0.0,
            y_offset: value as f32,
        }),
        _ => Ok(LuaUDim2::default()),
    }
}

fn read_padding(value: LuaValue) -> LuaResult<f32> {
    match value {
        LuaValue::UserData(userdata) => userdata
            .borrow::<LuaUDim2>()
            .map(|udim| udim.x_offset)
            .or_else(|_| Ok(0.0)),
        LuaValue::Table(table) => Ok(table.get::<f32>("Offset").unwrap_or(0.0)),
        LuaValue::Number(value) => Ok(value as f32),
        LuaValue::Integer(value) => Ok(value as f32),
        _ => Ok(0.0),
    }
}

fn read_udim2_opt(value: &LuaValue) -> Option<crate::instance::UDim2> {
    match value {
        LuaValue::UserData(ud) => ud
            .borrow::<LuaUDim2>()
            .ok()
            .map(|udim| crate::instance::UDim2 {
                x_scale: udim.x_scale,
                x_offset: udim.x_offset,
                y_scale: udim.y_scale,
                y_offset: udim.y_offset,
            }),
        LuaValue::Table(table) => Some(crate::instance::UDim2 {
            x_scale: table.get("XScale").unwrap_or(0.0),
            x_offset: table.get("XOffset").unwrap_or(0.0),
            y_scale: table.get("YScale").unwrap_or(0.0),
            y_offset: table.get("YOffset").unwrap_or(0.0),
        }),
        _ => None,
    }
}

fn read_color_raw(value: &LuaValue) -> Color {
    match value {
        LuaValue::Table(table) => Color::new(
            table.get("R").unwrap_or(1.0),
            table.get("G").unwrap_or(1.0),
            table.get("B").unwrap_or(1.0),
            1.0,
        ),
        LuaValue::UserData(ud) => match ud.borrow::<LuaColor3>() {
            Ok(color) => Color::new(color.r, color.g, color.b, 1.0),
            Err(_) => Color::WHITE,
        },
        _ => Color::WHITE,
    }
}

fn read_color_sequence(value: &LuaValue) -> Option<Vec<Color>> {
    let LuaValue::Table(sequence) = value else {
        return None;
    };
    let colors: Vec<Color> = sequence
        .sequence_values::<LuaValue>()
        .filter_map(Result::ok)
        .map(|entry| match entry {
            LuaValue::Table(point) => point
                .get::<LuaValue>("Value")
                .or_else(|_| point.get::<LuaValue>("Color"))
                .map(|value| read_color_raw(&value))
                .unwrap_or_else(|_| read_color_raw(&LuaValue::Table(point))),
            other => read_color_raw(&other),
        })
        .collect();
    (!colors.is_empty()).then_some(colors)
}

/// An `Enum.Category.Item` value, kept as userdata so `tostring`, comparison and
/// assignment behave like the real thing.
#[derive(Clone)]
pub struct LuaEnumItem {
    pub name: String,
    pub value: i32,
}

impl LuaUserData for LuaEnumItem {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("Name", |_, this| Ok(this.name.clone()));
        fields.add_field_method_get("Value", |_, this| Ok(this.value));
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_meta_method(LuaMetaMethod::ToString, |_, this, ()| {
            Ok(format!("Enum.{}", this.name))
        });
        methods.add_meta_method(LuaMetaMethod::Eq, |_, this, other: LuaAnyUserData| {
            let Ok(other) = other.borrow::<LuaEnumItem>() else {
                return Ok(false);
            };

            Ok(this.name == other.name)
        });
    }
}

/// Reads an `Enum.X.Y` style value: either a plain string or a table with a
/// `Name`/`Value` field.
fn parse_enum_name(value: &LuaValue) -> String {
    match value {
        LuaValue::String(text) => text.to_string_lossy().to_string(),
        LuaValue::UserData(ud) => match ud.borrow::<LuaEnumItem>() {
            Ok(item) => item.name.clone(),
            Err(_) => String::new(),
        },
        LuaValue::Table(table) => table
            .get::<Option<String>>("Name")
            .ok()
            .flatten()
            .unwrap_or_default(),
        _ => String::new(),
    }
}

fn parse_enum_ordinal(value: &LuaValue) -> Option<usize> {
    let ordinal = match value {
        LuaValue::Integer(integer) => *integer,
        LuaValue::Number(number) if number.is_finite() && number.fract() == 0.0 => *number as i64,
        _ => return None,
    };

    usize::try_from(ordinal).ok()
}

fn parse_enum_choice(value: &LuaValue, choices: &[&str]) -> String {
    let name = parse_enum_name(value);
    if !name.is_empty() {
        return name;
    }

    parse_enum_ordinal(value)
        .and_then(|ordinal| choices.get(ordinal))
        .map(|choice| (*choice).to_string())
        .unwrap_or_default()
}

fn enum_choice_ordinal(name: &str, choices: &[&str]) -> i32 {
    choices
        .iter()
        .position(|choice| *choice == name)
        .unwrap_or_default() as i32
}

fn font_name_from_value(value: &LuaValue) -> String {
    let name = parse_enum_name(value);
    if !name.is_empty() {
        return name;
    }

    match parse_enum_ordinal(value) {
        Some(0) => "Legacy",
        Some(1) => "Arial",
        Some(2) => "ArialBold",
        Some(3) => "SourceSans",
        Some(4) => "SourceSansBold",
        Some(5) => "SourceSansLight",
        Some(6) => "SourceSansItalic",
        Some(7) => "Bodoni",
        Some(8) => "Garamond",
        Some(9) => "Cartoon",
        Some(10) => "Code",
        Some(11) => "Highway",
        Some(12) => "SciFi",
        Some(13) => "Arcade",
        Some(14) => "Fantasy",
        Some(15) => "Antique",
        _ => "",
    }
    .to_string()
}

fn font_ordinal(name: &str) -> i32 {
    match name {
        "Legacy" => 0,
        "Arial" => 1,
        "ArialBold" => 2,
        "SourceSans" => 3,
        "SourceSansBold" => 4,
        "SourceSansLight" => 5,
        "SourceSansItalic" => 6,
        "Bodoni" => 7,
        "Garamond" => 8,
        "Cartoon" => 9,
        "Code" => 10,
        "Highway" => 11,
        "SciFi" => 12,
        "Arcade" => 13,
        "Fantasy" => 14,
        "Antique" => 15,
        _ => 0,
    }
}

/// Numeric coercion for property setters.
fn numeric(value: &LuaValue) -> Option<f64> {
    match value {
        LuaValue::Number(number) => Some(*number),
        LuaValue::Integer(integer) => Some(*integer as f64),
        _ => None,
    }
}

/// Numeric coercion that accepts both Lua numbers and numeric strings, and
/// works whether Luau hands us an integer or a float variant.
fn as_number(value: &LuaValue) -> Option<f64> {
    match value {
        LuaValue::Number(number) => Some(*number),
        LuaValue::Integer(integer) => Some(*integer as f64),
        LuaValue::String(text) => text.to_string_lossy().trim().parse::<f64>().ok(),
        _ => None,
    }
}

fn read_vector(value: &LuaValue) -> (f32, f32) {
    match value {
        LuaValue::Table(table) => (table.get("X").unwrap_or(0.0), table.get("Y").unwrap_or(0.0)),
        LuaValue::UserData(ud) => match ud.borrow::<LuaVector2>() {
            Ok(vector) => (vector.x, vector.y),
            Err(_) => (0.0, 0.0),
        },
        _ => (0.0, 0.0),
    }
}

/// One Drawing object as seen by scripts.
pub struct LuaDrawing {
    pub id: u32,
    pub shared: Shared,
}

/// Property table for `Drawing`: name -> (getter, setter) kind tag.
const DRAWING_PROPERTIES: &[&str] = &[
    "Visible",
    "ZIndex",
    "Transparency",
    "Color",
    "Thickness",
    "Filled",
    "Position",
    "Size",
    "From",
    "To",
    "PointA",
    "PointB",
    "PointC",
    "PointD",
    "Radius",
    "Angle",
    "NumSides",
    "Text",
    "Center",
    "Outline",
    "OutlineColor",
    "Data",
    "Rotation",
    "Font",
];

impl LuaUserData for LuaDrawing {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        for name in DRAWING_PROPERTIES {
            let key = name.to_string();
            let setter_key = key.clone();

            fields.add_field_method_get(*name, move |lua, this| {
                let state = this.shared.borrow();

                let Some(object) = state.drawing.get(this.id) else {
                    return Ok(LuaValue::Nil);
                };

                let vector = |x: f32, y: f32| -> LuaResult<LuaValue> {
                    Ok(LuaValue::UserData(
                        lua.create_userdata(LuaVector2 { x, y })?,
                    ))
                };

                let color = |color: Color| -> LuaResult<LuaValue> {
                    Ok(LuaValue::UserData(lua.create_userdata(LuaColor3 {
                        r: color.r,
                        g: color.g,
                        b: color.b,
                    })?))
                };

                Ok(match key.as_str() {
                    "Visible" => LuaValue::Boolean(object.visible),
                    "ZIndex" => LuaValue::Integer(object.z_index as i64),
                    "Transparency" => LuaValue::Number(object.transparency as f64),
                    "Color" => color(object.color)?,
                    "Thickness" => LuaValue::Number(object.thickness as f64),
                    "Filled" => LuaValue::Boolean(object.filled),
                    "Position" => vector(object.position.0, object.position.1)?,
                    "Size" => vector(object.size.0, object.size.1)?,
                    "From" => vector(object.from.0, object.from.1)?,
                    "To" => vector(object.to.0, object.to.1)?,
                    "PointA" => vector(object.point_a.0, object.point_a.1)?,
                    "PointB" => vector(object.point_b.0, object.point_b.1)?,
                    "PointC" => vector(object.point_c.0, object.point_c.1)?,
                    "PointD" => vector(object.point_d.0, object.point_d.1)?,
                    "Radius" => LuaValue::Number(object.radius as f64),
                    "Angle" => LuaValue::Number(object.angle as f64),
                    "NumSides" => LuaValue::Integer(object.num_sides as i64),
                    "Text" => LuaValue::String(lua.create_string(&object.text)?),
                    "Center" => LuaValue::Boolean(object.center),
                    "Outline" => LuaValue::Boolean(object.outline),
                    "OutlineColor" => color(object.outline_color)?,
                    "Data" => LuaValue::String(lua.create_string(&object.data)?),
                    "Rotation" => LuaValue::Number(object.rotation as f64),
                    "Font" => LuaValue::Integer(object.font as i64),
                    _ => LuaValue::Nil,
                })
            });

            fields.add_field_method_set(*name, move |_, this, value: LuaValue| {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let Some(object) = state.drawing.get_mut(this.id) else {
                    return Ok(());
                };

                let as_string = |value: &LuaValue| -> String {
                    match value {
                        LuaValue::String(text) => text.to_string_lossy().to_string(),
                        LuaValue::Number(number) => number.to_string(),
                        LuaValue::Boolean(flag) => flag.to_string(),
                        _ => String::new(),
                    }
                };

                match setter_key.as_str() {
                    "Visible" => object.visible = value.as_boolean().unwrap_or(true),
                    "ZIndex" => object.z_index = value.as_integer().unwrap_or(1) as i32,
                    "Transparency" => {
                        object.transparency =
                            (as_number(&value).unwrap_or(0.0) as f32).clamp(0.0, 1.0)
                    }
                    "Color" => object.color = read_color_raw(&value),
                    "Thickness" => object.thickness = as_number(&value).unwrap_or(1.0) as f32,
                    "Filled" => object.filled = value.as_boolean().unwrap_or(false),
                    "Position" => object.position = read_vector(&value),
                    "Size" => object.size = read_vector(&value),
                    "From" => object.from = read_vector(&value),
                    "To" => object.to = read_vector(&value),
                    "PointA" => object.point_a = read_vector(&value),
                    "PointB" => object.point_b = read_vector(&value),
                    "PointC" => object.point_c = read_vector(&value),
                    "PointD" => object.point_d = read_vector(&value),
                    "Radius" => object.radius = as_number(&value).unwrap_or(0.0) as f32,
                    "Angle" => object.angle = as_number(&value).unwrap_or(360.0) as f32,
                    "NumSides" => object.num_sides = value.as_integer().unwrap_or(32).max(3) as u32,
                    "Text" => object.text = as_string(&value),
                    "Center" => object.center = value.as_boolean().unwrap_or(false),
                    "Outline" => object.outline = value.as_boolean().unwrap_or(false),
                    "OutlineColor" => object.outline_color = read_color_raw(&value),
                    "Data" => object.data = as_string(&value),
                    "Rotation" => object.rotation = as_number(&value).unwrap_or(0.0) as f32,
                    "Font" => object.font = value.as_integer().unwrap_or(0) as u32,
                    _ => {}
                }

                Ok(())
            });
        }
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_method("Remove", |_, this, ()| {
            let mut state = this.shared.borrow_mut();
            state.drawing.remove(this.id);
            state.dirty = true;
            Ok(())
        });

        methods.add_method("Destroy", |_, this, ()| {
            let mut state = this.shared.borrow_mut();
            state.drawing.remove(this.id);
            state.dirty = true;
            Ok(())
        });
    }
}

/// One Instance as seen by scripts.
pub struct LuaInstance {
    pub id: InstanceId,
    pub shared: Shared,
}

/// Host-driven signal dispatch for one instance.
///
/// `HostState` cannot be borrowed from inside a field setter, so a property
/// write records the instance id here and the hosting `App` fires the
/// listeners in their own coroutines once the current script call returns.
/// The queue lives in a global so setters that only have `&Lua` can reach it.
fn prop_changed_pending(lua: &Lua) -> LuaResult<LuaTable> {
    const KEY: &str = "__inhaler_prop_changed";

    let globals = lua.globals();

    if let Ok(Some(table)) = globals.get::<Option<LuaTable>>(KEY) {
        return Ok(table);
    }

    let table = lua.create_table()?;
    globals.set(KEY, table.clone())?;
    Ok(table)
}
/// Queues `<instance>.Changed` for the current property write.
fn queue_changed(lua: &Lua, id: u32) -> LuaResult<()> {
    let pending = prop_changed_pending(lua)?;
    let next = pending.raw_len() + 1;
    pending.set(next, id)
}

fn dispatch_test_signal(lua: &Lua, shared: &Shared, id: u32, event: &str, args: Vec<LuaValue>) {
    let listeners: Vec<LuaFunction> = {
        let state = shared.borrow();
        state
            .signals
            .get(&(id, event.to_string()))
            .map(|keys| {
                keys.iter()
                    .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                    .collect()
            })
            .unwrap_or_default()
    };

    for listener in listeners {
        crate::roblox_api::spawn_listener(lua, &listener, LuaMultiValue::from_vec(args.clone()));
    }
}

impl LuaUserData for LuaInstance {
    fn add_fields<F: LuaUserDataFields<Self>>(fields: &mut F) {
        fields.add_field_method_get("ClassName", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.class_name.clone().unwrap_or_else(|| node.class.name().to_string()))
                .unwrap_or_default())
        });

        fields.add_field_method_get("Name", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.name.clone())
                .unwrap_or_default())
        });

        fields.add_field_method_set("Name", |lua, this, name: String| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if std::env::var("INHALER_DEBUG_CREATE").is_ok() {
                    eprintln!("[set-name] id={:?} -> '{name}'", this.id);
                }

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.name = name;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Parent", |_, this| {
            let state = this.shared.borrow();
            let parent = state.tree.get(this.id).and_then(|node| node.parent);

            Ok(parent.map(|id| LuaInstance {
                id,
                shared: this.shared.clone(),
            }))
        });

        fields.add_field_method_set("Parent", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                match value {
                    LuaValue::UserData(ud) => {
                        let parent = ud.borrow::<LuaInstance>()?;
                        let parent_id = parent.id;
                        drop(parent);
                        state.tree.set_parent(this.id, Some(parent_id));
                    }
                    LuaValue::Nil => {
                        state.tree.set_parent(this.id, None);
                    }
                    _ => {
                        return Err(LuaError::RuntimeError(
                            "Parent must be an Instance or nil".to_string(),
                        ))
                    }
                }

                let _ = lua;
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("AbsoluteSize", |_, this| {
            let state = this.shared.borrow();
            let rect = crate::gui::layout_absolute_rect(&state.tree, state.viewport, this.id);
            Ok(rect
                .map(|rect| LuaVector2 {
                    x: rect.width,
                    y: rect.height,
                })
                .unwrap_or(LuaVector2 { x: 0.0, y: 0.0 }))
        });

        fields.add_field_method_get("Visible", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.visible)
                .unwrap_or(true))
        });

        fields.add_field_method_set("Visible", |lua, this, visible: bool| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.visible = visible;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Enabled", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.enabled)
                .unwrap_or(true))
        });

        fields.add_field_method_set("Enabled", |lua, this, enabled: bool| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.enabled = enabled;
                }
            }

            queue_changed(lua, this.id.0)
        });

        for (property, getter, setter) in [("Size", true, true), ("Position", true, true)] {
            let key = property.to_string();
            let key_for_setter = key.clone();
            let _ = (getter, setter);

            fields.add_field_method_get(property, move |_, this| {
                let state = this.shared.borrow();
                let node = state.tree.get(this.id);
                let udim = match (key.as_str(), node) {
                    ("Size", Some(node)) => node.props.size,
                    ("Position", Some(node)) => node.props.position,
                    _ => Default::default(),
                };

                Ok(LuaUDim2 {
                    x_scale: udim.x_scale,
                    x_offset: udim.x_offset,
                    y_scale: udim.y_scale,
                    y_offset: udim.y_offset,
                })
            });

            let set_key = key_for_setter;

            fields.add_field_method_set(property, move |lua, this, value: LuaValue| {
                let udim = read_udim2(value)?;

                {
                    let mut state = this.shared.borrow_mut();
                    state.dirty = true;

                    if let Some(node) = state.tree.get_mut(this.id) {
                        match set_key.as_str() {
                            "Size" => node.props.size = udim.into(),
                            "Position" => node.props.position = udim.into(),
                            _ => {}
                        }
                    }
                }

                queue_changed(lua, this.id.0)
            });
        }

        // Cosmetic properties
        fields.add_field_method_get("BackgroundColor3", |_, this| {
            let state = this.shared.borrow();
            Ok(state.tree.get(this.id).map(|node| LuaColor3 {
                r: node.props.background_color.r,
                g: node.props.background_color.g,
                b: node.props.background_color.b,
            }))
        });

        fields.add_field_method_set("BackgroundColor3", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.background_color = read_color_raw(&value);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("BackgroundTransparency", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.background_transparency)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("BackgroundTransparency", |lua, this, value: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.background_transparency = value.clamp(0.0, 1.0);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Text", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.text.clone())
                .unwrap_or_default())
        });

        fields.add_field_method_set("Text", |lua, this, text: String| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text = text;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("TextColor3", |_, this| {
            let state = this.shared.borrow();
            Ok(state.tree.get(this.id).map(|node| LuaColor3 {
                r: node.props.text_color.r,
                g: node.props.text_color.g,
                b: node.props.text_color.b,
            }))
        });

        fields.add_field_method_set("TextColor3", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text_color = read_color_raw(&value);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("TextSize", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.text_size)
                .unwrap_or(14.0))
        });

        fields.add_field_method_set("TextSize", |lua, this, size: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text_size = size.max(1.0);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Font", |lua, this| {
            let state = this.shared.borrow();
            let font = state
                .tree
                .get(this.id)
                .map(|node| node.props.font.clone())
                .unwrap_or_else(|| "SourceSans".to_string());

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                value: font_ordinal(&font),
                name: font,
            })?))
        });

        fields.add_field_method_set("Font", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let name = font_name_from_value(&value);
                let resolved = if name.is_empty() {
                    "SourceSans".to_string()
                } else {
                    name
                };

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.font = resolved;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Image", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.image.clone())
                .unwrap_or_default())
        });

        fields.add_field_method_set("Image", |lua, this, image: String| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.image = image;
                }
            }

            queue_changed(lua, this.id.0)
        });

        // ZIndex, ClipsDescendants, AnchorPoint, layout effect properties
        fields.add_field_method_get("ZIndex", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.z_index)
                .unwrap_or(1))
        });

        fields.add_field_method_set("ZIndex", |lua, this, z: i32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.z_index = z;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("ClipsDescendants", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.clip_descendants)
                .unwrap_or(false))
        });

        fields.add_field_method_set("ClipsDescendants", |lua, this, value: bool| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.clip_descendants = value;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("AnchorPoint", |_, this| {
            let state = this.shared.borrow();
            let anchor = state
                .tree
                .get(this.id)
                .map(|node| node.props.anchor)
                .unwrap_or(crate::math::Vec2::ZERO);

            Ok(LuaVector2 {
                x: anchor.x,
                y: anchor.y,
            })
        });

        fields.add_field_method_set("AnchorPoint", |lua, this, value: LuaValue| {
            let (x, y) = read_vector(&value);
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.anchor = crate::math::Vec2::new(x, y);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("CornerRadius", |_, this| {
            let state = this.shared.borrow();
            let radius = state
                .tree
                .get(this.id)
                .map(|node| node.props.corner_radius)
                .unwrap_or_default();

            Ok(LuaUDim2 {
                x_scale: radius.x_scale,
                x_offset: radius.x_offset,
                y_scale: radius.y_scale,
                y_offset: radius.y_offset,
            })
        });

        fields.add_field_method_set("CornerRadius", |lua, this, value: LuaValue| {
            let udim = read_udim2(value)?;
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.corner_radius = udim.into();
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("PaddingTop", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.padding.0)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("PaddingTop", |lua, this, value: LuaValue| {
            let padding = read_padding(value)?;
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.padding.0 = padding;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("PaddingBottom", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.padding.1)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("PaddingBottom", |lua, this, value: LuaValue| {
            let padding = read_padding(value)?;
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.padding.1 = padding;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("PaddingLeft", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.padding.2)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("PaddingLeft", |lua, this, value: LuaValue| {
            let padding = read_padding(value)?;
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.padding.2 = padding;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("PaddingRight", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.padding.3)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("PaddingRight", |lua, this, value: LuaValue| {
            let padding = read_padding(value)?;
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.padding.3 = padding;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Padding", |_, this| {
            let state = this.shared.borrow();
            let padding = state
                .tree
                .get(this.id)
                .map(|node| node.props.padding)
                .unwrap_or((0.0, 0.0, 0.0, 0.0));

            Ok(LuaUDim2 {
                x_scale: 0.0,
                x_offset: padding.2,
                y_scale: 0.0,
                y_offset: padding.0,
            })
        });

        fields.add_field_method_get("Scale", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.scale)
                .unwrap_or(1.0))
        });

        fields.add_field_method_set("Scale", |lua, this, value: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.scale = value.max(0.0);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Thickness", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.stroke_thickness)
                .unwrap_or(1.0))
        });

        fields.add_field_method_set("Thickness", |lua, this, value: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.stroke_thickness = value.max(0.0);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("Color", |_, this| {
            let state = this.shared.borrow();
            Ok(state.tree.get(this.id).map(|node| LuaColor3 {
                r: node.props.stroke_color.r,
                g: node.props.stroke_color.g,
                b: node.props.stroke_color.b,
            }))
        });

        fields.add_field_method_set("Color", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.stroke_color = read_color_raw(&value);
                }
            }

            queue_changed(lua, this.id.0)
        });

        // Enum-valued layout properties. Scripts may pass an Enum item (a
        // string) or a plain string; unknown values fall back to the default.
        fields.add_field_method_get("TextXAlignment", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.text_x_alignment {
                    crate::instance::TextXAlignment::Left => "Left",
                    crate::instance::TextXAlignment::Center => "Center",
                    crate::instance::TextXAlignment::Right => "Right",
                })
                .unwrap_or("Center");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Left", "Center", "Right"]),
            })?))
        });

        fields.add_field_method_set("TextXAlignment", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed = parse_enum_choice(&value, &["Left", "Center", "Right"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text_x_alignment = match parsed.as_str() {
                        "Left" => crate::instance::TextXAlignment::Left,
                        "Right" => crate::instance::TextXAlignment::Right,
                        _ => crate::instance::TextXAlignment::Center,
                    };
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("TextYAlignment", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.text_y_alignment {
                    crate::instance::TextYAlignment::Top => "Top",
                    crate::instance::TextYAlignment::Center => "Center",
                    crate::instance::TextYAlignment::Bottom => "Bottom",
                })
                .unwrap_or("Center");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Top", "Center", "Bottom"]),
            })?))
        });

        fields.add_field_method_set("TextYAlignment", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed = parse_enum_choice(&value, &["Top", "Center", "Bottom"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text_y_alignment = match parsed.as_str() {
                        "Top" => crate::instance::TextYAlignment::Top,
                        "Bottom" => crate::instance::TextYAlignment::Bottom,
                        _ => crate::instance::TextYAlignment::Center,
                    };
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("FillDirection", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| {
                    match if node.class == Class::UIGridLayout {
                        node.props.grid_fill_direction
                    } else {
                        node.props.list_direction
                    } {
                        crate::instance::FillDirection::Horizontal => "Horizontal",
                        crate::instance::FillDirection::Vertical => "Vertical",
                    }
                })
                .unwrap_or("Vertical");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Vertical", "Horizontal"]),
            })?))
        });

        fields.add_field_method_set("FillDirection", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed = parse_enum_choice(&value, &["Vertical", "Horizontal"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.list_direction = match parsed.as_str() {
                        "Horizontal" => crate::instance::FillDirection::Horizontal,
                        _ => crate::instance::FillDirection::Vertical,
                    };
                    node.props.grid_fill_direction = node.props.list_direction;
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("SortOrder", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.list_sort_order {
                    crate::instance::SortOrder::Name => "Name",
                    crate::instance::SortOrder::LayoutOrder => "LayoutOrder",
                })
                .unwrap_or("Name");
            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Name", "LayoutOrder"]),
            })?))
        });

        fields.add_field_method_set("SortOrder", |lua, this, value: LuaValue| {
            let parsed = parse_enum_choice(&value, &["Name", "LayoutOrder"]);
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.list_sort_order = if parsed == "LayoutOrder" {
                        crate::instance::SortOrder::LayoutOrder
                    } else {
                        crate::instance::SortOrder::Name
                    };
                }
            }
            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("LayoutOrder", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.layout_order)
                .unwrap_or(0))
        });

        fields.add_field_method_set("LayoutOrder", |lua, this, value: i32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.layout_order = value;
                }
            }
            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("AutomaticSize", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.automatic_size {
                    crate::instance::AutomaticSize::None => "None",
                    crate::instance::AutomaticSize::X => "X",
                    crate::instance::AutomaticSize::Y => "Y",
                    crate::instance::AutomaticSize::XY => "XY",
                })
                .unwrap_or("None");
            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["None", "X", "Y", "XY"]),
            })?))
        });

        fields.add_field_method_set("AutomaticSize", |lua, this, value: LuaValue| {
            let parsed = parse_enum_choice(&value, &["None", "X", "Y", "XY"]);
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.automatic_size = match parsed.as_str() {
                        "X" => crate::instance::AutomaticSize::X,
                        "Y" => crate::instance::AutomaticSize::Y,
                        "XY" => crate::instance::AutomaticSize::XY,
                        _ => crate::instance::AutomaticSize::None,
                    };
                }
            }
            queue_changed(lua, this.id.0)
        });

        for (property, is_padding) in [("CellSize", false), ("CellPadding", true)] {
            fields.add_field_method_get(property, move |lua, this| {
                let state = this.shared.borrow();
                let value = state
                    .tree
                    .get(this.id)
                    .map(|node| {
                        if is_padding {
                            node.props.grid_cell_padding
                        } else {
                            node.props.grid_cell_size
                        }
                    })
                    .unwrap_or_default();
                Ok(LuaValue::UserData(lua.create_userdata(LuaUDim2 {
                    x_scale: value.x_scale,
                    x_offset: value.x_offset,
                    y_scale: value.y_scale,
                    y_offset: value.y_offset,
                })?))
            });
            fields.add_field_method_set(property, move |lua, this, value: LuaValue| {
                let udim = read_udim2(value)?;
                {
                    let mut state = this.shared.borrow_mut();
                    state.dirty = true;
                    if let Some(node) = state.tree.get_mut(this.id) {
                        if is_padding {
                            node.props.grid_cell_padding = udim.into();
                        } else {
                            node.props.grid_cell_size = udim.into();
                        }
                    }
                }
                queue_changed(lua, this.id.0)
            });
        }

        fields.add_field_method_get("FillDirectionMaxCells", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.grid_max_cells)
                .unwrap_or(0))
        });
        fields.add_field_method_set("FillDirectionMaxCells", |lua, this, value: i32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.grid_max_cells = value.max(0);
                }
            }
            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("AspectRatio", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.aspect_ratio)
                .unwrap_or(1.0))
        });
        fields.add_field_method_set("AspectRatio", |lua, this, value: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.aspect_ratio = if value.is_finite() {
                        value.max(0.01)
                    } else {
                        1.0
                    };
                }
            }
            queue_changed(lua, this.id.0)
        });

        for (property, is_max) in [("MinSize", false), ("MaxSize", true)] {
            fields.add_field_method_get(property, move |lua, this| {
                let state = this.shared.borrow();
                let value = state
                    .tree
                    .get(this.id)
                    .map(|node| {
                        if is_max {
                            node.props.constraint_max_size
                        } else {
                            node.props.constraint_min_size
                        }
                    })
                    .unwrap_or(crate::math::Vec2::ZERO);
                Ok(LuaValue::UserData(lua.create_userdata(LuaVector2 {
                    x: value.x,
                    y: value.y,
                })?))
            });
            fields.add_field_method_set(property, move |lua, this, value: LuaValue| {
                let (x, y) = read_vector(&value);
                {
                    let mut state = this.shared.borrow_mut();
                    state.dirty = true;
                    if let Some(node) = state.tree.get_mut(this.id) {
                        let size = crate::math::Vec2::new(x.max(0.0), y.max(0.0));
                        if is_max {
                            node.props.constraint_max_size = size;
                        } else {
                            node.props.constraint_min_size = size;
                        }
                    }
                }
                queue_changed(lua, this.id.0)
            });
        }

        for (property, is_max) in [("MinTextSize", false), ("MaxTextSize", true)] {
            fields.add_field_method_get(property, move |_, this| {
                let state = this.shared.borrow();
                Ok(state
                    .tree
                    .get(this.id)
                    .map(|node| {
                        if is_max {
                            node.props.text_max_size
                        } else {
                            node.props.text_min_size
                        }
                    })
                    .unwrap_or(if is_max { f32::INFINITY } else { 1.0 }))
            });
            fields.add_field_method_set(property, move |lua, this, value: f32| {
                {
                    let mut state = this.shared.borrow_mut();
                    state.dirty = true;
                    if let Some(node) = state.tree.get_mut(this.id) {
                        if is_max {
                            node.props.text_max_size = value.max(1.0);
                        } else {
                            node.props.text_min_size = value.max(1.0);
                        }
                    }
                }
                queue_changed(lua, this.id.0)
            });
        }

        fields.add_field_method_get("HorizontalAlignment", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.list_horizontal_alignment {
                    crate::instance::TextXAlignment::Left => "Left",
                    crate::instance::TextXAlignment::Center => "Center",
                    crate::instance::TextXAlignment::Right => "Right",
                })
                .unwrap_or("Center");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Left", "Center", "Right"]),
            })?))
        });

        fields.add_field_method_set("HorizontalAlignment", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed = parse_enum_choice(&value, &["Left", "Center", "Right"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.list_horizontal_alignment = match parsed.as_str() {
                        "Left" => crate::instance::TextXAlignment::Left,
                        "Right" => crate::instance::TextXAlignment::Right,
                        _ => crate::instance::TextXAlignment::Center,
                    };
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("VerticalAlignment", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.list_vertical_alignment {
                    crate::instance::TextYAlignment::Top => "Top",
                    crate::instance::TextYAlignment::Center => "Center",
                    crate::instance::TextYAlignment::Bottom => "Bottom",
                })
                .unwrap_or("Center");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Top", "Center", "Bottom"]),
            })?))
        });

        fields.add_field_method_set("VerticalAlignment", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed = parse_enum_choice(&value, &["Top", "Center", "Bottom"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.list_vertical_alignment = match parsed.as_str() {
                        "Top" => crate::instance::TextYAlignment::Top,
                        "Bottom" => crate::instance::TextYAlignment::Bottom,
                        _ => crate::instance::TextYAlignment::Center,
                    };
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("ScaleType", |lua, this| {
            let state = this.shared.borrow();
            let name = state
                .tree
                .get(this.id)
                .map(|node| match node.props.scale_type {
                    crate::instance::ScaleType::Stretch => "Stretch",
                    crate::instance::ScaleType::Slice => "Slice",
                    crate::instance::ScaleType::Tile => "Tile",
                    crate::instance::ScaleType::Fit => "Fit",
                })
                .unwrap_or("Stretch");

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: name.to_string(),
                value: enum_choice_ordinal(name, &["Stretch", "Slice", "Tile", "Fit"]),
            })?))
        });

        fields.add_field_method_set("ScaleType", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                let parsed =
                    parse_enum_choice(&value, &["Stretch", "Slice", "Tile", "Fit", "Crop"]);

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.scale_type = match parsed.as_str() {
                        "Slice" => crate::instance::ScaleType::Slice,
                        "Tile" => crate::instance::ScaleType::Tile,
                        "Fit" => crate::instance::ScaleType::Fit,
                        _ => crate::instance::ScaleType::Stretch,
                    };
                }
            }

            queue_changed(lua, this.id.0)
        });

        // Unknown property writes land here instead of raising, matching how
        // permissive executor environments behave. Reads of unknown properties
        // return nil, which most scripts tolerate.
        fields.add_field_method_set("TextWrapped", |lua, this, value: LuaValue| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.text_wrapped = value.as_boolean().unwrap_or(false);
                }
            }

            queue_changed(lua, this.id.0)
        });

        fields.add_field_method_get("TextWrapped", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.text_wrapped)
                .unwrap_or(false))
        });

        // Decorative properties the renderer ignores but scripts read back.
        // Stored in `Node::misc` so writes persist.
        for property in [
            "ResetOnSpawn",
            "DisplayOrder",
            "BorderSizePixel",
            "Active",
            "Selectable",
            "Archivable",
            "IgnoreGuiInset",
            "AutoButtonColor",
            "FontSize",
            "RichText",
            "TextScaled",
            "TextTruncate",
            "LineHeight",
            "ScrollBarThickness",
            "VerticalScrollBarInset",
            "ScrollingEnabled",
            "ElasticBehavior",
            "CanvasSize",
            "ImageTransparency",
            "SliceCenter",
            "TileSize",
            "ImageRectSize",
            "ImageRectOffset",
            "Rotation",
            "TextStrokeTransparency",
            "TextStrokeColor3",
            "PlaceholderText",
            "PlaceholderColor3",
            "ClearTextOnFocus",
            "TextEditable",
            "ScrollBarImageColor3",
            "ScrollBarImageTransparency",
            "TopImage",
            "MidImage",
            "BottomImage",
            "Draggable",
            "TextTransparency",
            "CanvasPosition",
            "CursorPosition",
            "BorderColor3",
            "TextStrokeTransparency",
            "PlaceholderText",
            "SizeConstraint",
            "Padding",
            "AspectType",
            "DominantAxis",
            "ApplyStrokeMode",
            "ColorSequence",
            "Transparency",
            "Offset",
            "Rotation",
            "CursorPosition",
            "SelectionStart",
            "MultiLine",
            "ClearTextOnFocus",
        ] {
            let key = property.to_string();
            let setter_key = key.clone();

            fields.add_field_method_get(property, move |lua, this| {
                let state = this.shared.borrow();
                let Some(node) = state.tree.get(this.id) else {
                    return Ok(LuaValue::Nil);
                };

                // A few read back through typed fields rather than `misc`.
                Ok(match key.as_str() {
                    "BorderSizePixel" => LuaValue::Number(node.props.border_size as f64),
                    "TextWrapped" => LuaValue::Boolean(node.props.text_wrapped),
                    "ScrollBarThickness" => {
                        LuaValue::Number(node.props.scroll_bar_thickness as f64)
                    }
                    "ImageTransparency" => LuaValue::Number(node.props.image_transparency as f64),
                    "TextTransparency" => LuaValue::Number(node.props.text_transparency as f64),
                    "TextStrokeTransparency" => {
                        LuaValue::Number(node.props.text_stroke_transparency as f64)
                    }
                    "TextStrokeColor3" => LuaValue::UserData(lua.create_userdata(LuaColor3 {
                        r: node.props.text_stroke_color.r,
                        g: node.props.text_stroke_color.g,
                        b: node.props.text_stroke_color.b,
                    })?),
                    "ScrollBarImageColor3" => {
                        LuaValue::UserData(lua.create_userdata(LuaColor3 {
                            r: node.props.scroll_bar_color.r,
                            g: node.props.scroll_bar_color.g,
                            b: node.props.scroll_bar_color.b,
                        })?)
                    }
                    "ScrollBarImageTransparency" => {
                        LuaValue::Number(node.props.scroll_bar_transparency as f64)
                    }
                    "CursorPosition" => LuaValue::Integer(node.props.cursor_position as i64),
                    "SelectionStart" => LuaValue::Integer(node.props.selection_start as i64),
                    "ApplyStrokeMode" => LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                        name: if node.props.stroke_contextual {
                            "Contextual".to_string()
                        } else {
                            "Border".to_string()
                        },
                        value: i32::from(node.props.stroke_contextual),
                    })?),
                    "Rotation" if node.class == Class::UIGradient => {
                        LuaValue::Number(node.props.gradient_rotation as f64)
                    }
                    "Offset" if node.class == Class::UIGradient => {
                        LuaValue::UserData(lua.create_userdata(LuaVector2 {
                            x: node.props.gradient_offset.x,
                            y: node.props.gradient_offset.y,
                        })?)
                    }
                    "Transparency" if node.class == Class::UIGradient => {
                        LuaValue::Number(node.props.gradient_transparency as f64)
                    }
                    "Draggable" => LuaValue::Boolean(node.props.draggable),
                    "CanvasSize" => LuaValue::UserData(lua.create_userdata(LuaUDim2 {
                        x_scale: node.props.canvas_size.x_scale,
                        x_offset: node.props.canvas_size.x_offset,
                        y_scale: node.props.canvas_size.y_scale,
                        y_offset: node.props.canvas_size.y_offset,
                    })?),
                    "CanvasPosition" => LuaValue::UserData(lua.create_userdata(LuaUDim2 {
                        x_scale: node.props.canvas_position.x_scale,
                        x_offset: node.props.canvas_position.x_offset,
                        y_scale: node.props.canvas_position.y_scale,
                        y_offset: node.props.canvas_position.y_offset,
                    })?),
                    _ => match node.misc.get(key.as_str()) {
                        Some(crate::instance::MiscValue::Number(number)) => {
                            LuaValue::Number(*number)
                        }
                        Some(crate::instance::MiscValue::Bool(flag)) => LuaValue::Boolean(*flag),
                        Some(crate::instance::MiscValue::Text(text)) => {
                            LuaValue::String(lua.create_string(text)?)
                        }
                        Some(crate::instance::MiscValue::Lua(index)) => state
                            .misc_values
                            .get(*index)
                            .cloned()
                            .unwrap_or(LuaValue::Nil),
                        _ => LuaValue::Nil,
                    },
                })
            });

            fields.add_field_method_set(property, move |lua, this, value: LuaValue| {
                let _ = lua;
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                // Reserve a slot for non-scalar values before borrowing the node.
                let scalar_slot = match &value {
                    LuaValue::UserData(_) | LuaValue::Table(_) => {
                        let slot = state.misc_values.len();
                        state.misc_values.push(value.clone());
                        Some(slot)
                    }
                    _ => None,
                };

                if let Some(node) = state.tree.get_mut(this.id) {
                    match setter_key.as_str() {
                        "Draggable" => node.props.draggable = value.as_boolean().unwrap_or(false),
                        "CanvasSize" => {
                            if let Some(udim) = read_udim2_opt(&value) {
                                node.props.canvas_size = udim;
                            }
                        }
                        "CanvasPosition" => {
                            if let Some(udim) = read_udim2_opt(&value) {
                                node.props.canvas_position = udim;
                            }
                        }
                        "BorderSizePixel" => {
                            if let Some(number) = numeric(&value) {
                                node.props.border_size = number as f32;
                            }
                        }
                        "TextWrapped" => {
                            node.props.text_wrapped = value.as_boolean().unwrap_or(false)
                        }
                        "ScrollBarThickness" => {
                            if let Some(number) = numeric(&value) {
                                node.props.scroll_bar_thickness = number as f32;
                            }
                        }
                        "ImageTransparency" => {
                            if let Some(number) = numeric(&value) {
                                node.props.image_transparency = (number as f32).clamp(0.0, 1.0);
                            }
                        }
                        "TextTransparency" => {
                            if let Some(number) = numeric(&value) {
                                node.props.text_transparency = (number as f32).clamp(0.0, 1.0);
                            }
                        }
                        "TextStrokeTransparency" => {
                            if let Some(number) = numeric(&value) {
                                node.props.text_stroke_transparency =
                                    (number as f32).clamp(0.0, 1.0);
                            }
                        }
                        "TextStrokeColor3" => {
                            node.props.text_stroke_color = read_color_raw(&value);
                        }
                        "ScrollBarImageColor3" => {
                            node.props.scroll_bar_color = read_color_raw(&value);
                        }
                        "ScrollBarImageTransparency" => {
                            if let Some(number) = numeric(&value) {
                                node.props.scroll_bar_transparency =
                                    (number as f32).clamp(0.0, 1.0);
                            }
                        }
                        "CursorPosition" => {
                            node.props.cursor_position = numeric(&value).unwrap_or(-1.0) as i32;
                        }
                        "SelectionStart" => {
                            node.props.selection_start = numeric(&value).unwrap_or(-1.0) as i32;
                        }
                        "ApplyStrokeMode" if node.class == Class::UIStroke => {
                            node.props.stroke_contextual =
                                parse_enum_choice(&value, &["Border", "Contextual"])
                                    == "Contextual";
                        }
                        "ColorSequence" if node.class == Class::UIGradient => {
                            if let Some(colors) = read_color_sequence(&value) {
                                node.props.gradient_colors = colors;
                            }
                            node.misc.insert(
                                setter_key.clone(),
                                crate::instance::MiscValue::Lua(scalar_slot.unwrap_or(0)),
                            );
                        }
                        "Rotation" if node.class == Class::UIGradient => {
                            node.props.gradient_rotation = numeric(&value).unwrap_or(0.0) as f32;
                        }
                        "Offset" if node.class == Class::UIGradient => {
                            let (x, y) = read_vector(&value);
                            node.props.gradient_offset = crate::math::Vec2::new(x, y);
                        }
                        "Transparency" if node.class == Class::UIGradient => {
                            if let Some(number) = numeric(&value) {
                                node.props.gradient_transparency = (number as f32).clamp(0.0, 1.0);
                            }
                        }
                        _ => {
                            let stored = match &value {
                                LuaValue::Number(number) => {
                                    crate::instance::MiscValue::Number(*number)
                                }
                                LuaValue::Integer(integer) => {
                                    crate::instance::MiscValue::Number(*integer as f64)
                                }
                                LuaValue::Boolean(flag) => crate::instance::MiscValue::Bool(*flag),
                                LuaValue::String(text) => crate::instance::MiscValue::Text(
                                    text.to_string_lossy().to_string(),
                                ),
                                LuaValue::UserData(_) | LuaValue::Table(_) => {
                                    crate::instance::MiscValue::Lua(scalar_slot.unwrap_or(0))
                                }
                                _ => crate::instance::MiscValue::Bool(true),
                            };

                            node.misc.insert(setter_key.clone(), stored);
                        }
                    }
                }

                let _ = lua;
                Ok(())
            });
        }

        // GUI signals. A fresh signal table per access is fine: listeners are
        // keyed by (instance, event) in the host, so re-acquiring the signal
        // still reaches the same callbacks.
        for signal_name in [
            "Changed",
            "ChildAdded",
            "ChildRemoved",
            "DescendantAdded",
            "DescendantRemoving",
            "AncestryChanged",
            "Destroying",
            "Event",
            "MouseEnter",
            "MouseLeave",
            "MouseMoved",
            "MouseButton1Click",
            "MouseButton1Down",
            "MouseButton1Up",
            "MouseButton2Click",
            "InputBegan",
            "InputChanged",
            "InputEnded",
            "Activated",
            "FocusLost",
            "Focused",
            "GetPropertyChangedSignal",
            "TouchTap",
            "TouchLongPress",
        ] {
            let name = signal_name.to_string();

            fields.add_field_method_get(signal_name, move |lua, this| {
                if name == "GetPropertyChangedSignal" {
                    let shared = this.shared.clone();
                    let id = this.id.0;

                    let function = lua.create_function(
                        move |lua, (_self, _property): (LuaValue, Option<String>)| {
                            crate::roblox_api::make_signal(lua, shared.clone(), id, "Changed")
                        },
                    )?;

                    return Ok(LuaValue::Function(function));
                }

                let signal = crate::roblox_api::make_signal(
                    lua,
                    this.shared.clone(),
                    this.id.0,
                    Box::leak(name.clone().into_boxed_str()),
                )?;

                Ok(LuaValue::Table(signal))
            });
        }

        // Catch-all setter: any property the host does not model explicitly is
        // stored in `Node::misc`, so scripts can round-trip it. This keeps large
        // scripts (Infinite Yield sets `LayoutOrder`, `Visible`, ...) working
        // without hard-coding every Roblox property name.
        fields.add_meta_field_with("__newindex", |lua| {
            let function = lua.create_function(
                |lua, (this, key, value): (LuaAnyUserData, LuaValue, LuaValue)| {
                    let Ok(instance) = this.borrow::<LuaInstance>() else {
                        return Ok(());
                    };

                    let Some(name) = (match &key {
                        LuaValue::String(text) => Some(text.to_string_lossy().to_string()),
                        _ => None,
                    }) else {
                        return Ok(());
                    };

                    let mut state = instance.shared.borrow_mut();
                    state.dirty = true;

                    // Reserve a slot before borrowing the node.
                    let slot = match &value {
                        LuaValue::UserData(_) | LuaValue::Table(_) => {
                            let index = state.misc_values.len();
                            state.misc_values.push(value.clone());
                            Some(index)
                        }
                        _ => None,
                    };

                    if let Some(node) = state.tree.get_mut(instance.id) {
                        let stored = match &value {
                            LuaValue::Number(number) => crate::instance::MiscValue::Number(*number),
                            LuaValue::Integer(integer) => {
                                crate::instance::MiscValue::Number(*integer as f64)
                            }
                            LuaValue::Boolean(flag) => crate::instance::MiscValue::Bool(*flag),
                            LuaValue::String(text) => {
                                crate::instance::MiscValue::Text(text.to_string_lossy().to_string())
                            }
                            LuaValue::UserData(_) | LuaValue::Table(_) => {
                                crate::instance::MiscValue::Lua(slot.unwrap_or(0))
                            }
                            _ => crate::instance::MiscValue::Nil,
                        };

                        node.misc.insert(name, stored);
                    }

                    let _ = lua;
                    Ok(())
                },
            )?;

            Ok(LuaValue::Function(function))
        });

        // Fallback so `frame.TopBar` style child lookup works. mlua only calls
        // this when no declared field matched.
        fields.add_meta_field_with("__index", |lua| {
            let function =
                lua.create_function(|lua, (this, key): (LuaAnyUserData, LuaValue)| {
                    let Ok(instance) = this.borrow::<LuaInstance>() else {
                        return Ok(LuaValue::Nil);
                    };

                    let Some(name) = (match &key {
                        LuaValue::String(text) => Some(text.to_string_lossy().to_string()),
                        _ => None,
                    }) else {
                        return Ok(LuaValue::Nil);
                    };

                    let (child, stored) = {
                        let state = instance.shared.borrow();
                        let child = state.tree.find_first_child(instance.id, &name);

                        let stored = state
                            .tree
                            .get(instance.id)
                            .and_then(|node| node.misc.get(&name))
                            .cloned()
                            .map(|value| match value {
                                crate::instance::MiscValue::Number(number) => {
                                    LuaValue::Number(number)
                                }
                                crate::instance::MiscValue::Bool(flag) => LuaValue::Boolean(flag),
                                crate::instance::MiscValue::Text(text) => lua
                                    .create_string(&text)
                                    .map(LuaValue::String)
                                    .unwrap_or(LuaValue::Nil),
                                crate::instance::MiscValue::Lua(index) => state
                                    .misc_values
                                    .get(index)
                                    .cloned()
                                    .unwrap_or(LuaValue::Nil),
                                crate::instance::MiscValue::Nil => LuaValue::Nil,
                            });

                        (child, stored)
                    };

                    if let Some(value) = stored {
                        return Ok(value);
                    }

                    if let Some(child) = child {
                        return Ok(LuaValue::UserData(lua.create_userdata(LuaInstance {
                            id: child,
                            shared: instance.shared.clone(),
                        })?));
                    }

                    Ok(LuaValue::Nil)
                })?;

            Ok(LuaValue::Function(function))
        });

        // Layout measurements scripts read after building their GUI.
        fields.add_field_method_get("AbsoluteContentSize", |_, this| {
            let state = this.shared.borrow();
            let size = crate::gui::absolute_content_size(&state.tree, state.viewport, this.id);
            Ok(LuaVector2 {
                x: size.x,
                y: size.y,
            })
        });

        fields.add_field_method_get("AbsolutePosition", |_, this| {
            let state = this.shared.borrow();
            let rect = crate::gui::layout_absolute_rect(&state.tree, state.viewport, this.id);
            Ok(rect
                .map(|rect| LuaVector2 {
                    x: rect.x,
                    y: rect.y,
                })
                .unwrap_or(LuaVector2 { x: 0.0, y: 0.0 }))
        });

        fields.add_field_method_get("TextBounds", |lua, this| {
            let state = this.shared.borrow();
            let bounds = crate::gui::text_bounds(&state.tree, state.viewport, this.id)
                .unwrap_or(crate::math::Vec2::ZERO);
            Ok(LuaValue::UserData(lua.create_userdata(LuaVector2 {
                x: bounds.x,
                y: bounds.y,
            })?))
        });

        fields.add_field_method_get("TextFits", |_, this| {
            let state = this.shared.borrow();
            Ok(crate::gui::text_fits(&state.tree, state.viewport, this.id))
        });

        fields.add_field_method_get("PaddingItem", |_, this| {
            let state = this.shared.borrow();
            Ok(state
                .tree
                .get(this.id)
                .map(|node| node.props.list_padding)
                .unwrap_or(0.0))
        });

        fields.add_field_method_set("PaddingItem", |lua, this, value: f32| {
            {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;

                if let Some(node) = state.tree.get_mut(this.id) {
                    node.props.list_padding = value;
                }
            }

            queue_changed(lua, this.id.0)
        });
    }

    fn add_methods<M: LuaUserDataMethods<Self>>(methods: &mut M) {
        methods.add_meta_method(LuaMetaMethod::Eq, |_, this, other: LuaAnyUserData| {
            let Ok(other) = other.borrow::<LuaInstance>() else {
                return Ok(false);
            };

            Ok(this.id == other.id)
        });

        methods.add_meta_method(LuaMetaMethod::ToString, |_, this, ()| {
            Ok(format!("Instance({})", this.id.0))
        });

        methods.add_method("GetChildren", |_, this, ()| {
            let state = this.shared.borrow();
            let children = state.tree.children(this.id);

            children
                .into_iter()
                .map(|id| {
                    Ok(LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    })
                })
                .collect::<LuaResult<Vec<LuaInstance>>>()
        });

        methods.add_method("GetDescendants", |_, this, ()| {
            let state = this.shared.borrow();
            let children = state.tree.descendants(this.id);

            children
                .into_iter()
                .map(|id| {
                    Ok(LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    })
                })
                .collect::<LuaResult<Vec<LuaInstance>>>()
        });

        methods.add_method("QueryDescendants", |_, this, _: LuaMultiValue| {
            let state = this.shared.borrow();
            let children = state.tree.descendants(this.id);

            children
                .into_iter()
                .map(|id| {
                    Ok(LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    })
                })
                .collect::<LuaResult<Vec<LuaInstance>>>()
        });

        methods.add_method(
            "FindFirstChild",
            |_, this, (name, recursive): (String, Option<bool>)| {
                let state = this.shared.borrow();

                let found = if recursive.unwrap_or(false) {
                    state
                        .tree
                        .descendants(this.id)
                        .into_iter()
                        .find(|candidate| {
                            state
                                .tree
                                .get(*candidate)
                                .is_some_and(|node| node.name == name)
                        })
                } else {
                    state.tree.find_first_child(this.id, &name)
                };

                Ok(found.map(|id| LuaInstance {
                    id,
                    shared: this.shared.clone(),
                }))
            },
        );

        // IY calls `:TweenPosition(...)` on frames; apply the goal immediately.
        methods.add_method("TweenPosition", |_, this, args: LuaMultiValue| {
            let mut values = args.into_iter();
            let target = values.next();

            let mut state = this.shared.borrow_mut();
            state.dirty = true;

            if let Some(LuaValue::UserData(ud)) = target {
                if let Ok(udim) = ud.borrow::<LuaUDim2>() {
                    if let Some(node) = state.tree.get_mut(this.id) {
                        node.props.position = crate::instance::UDim2 {
                            x_scale: udim.x_scale,
                            x_offset: udim.x_offset,
                            y_scale: udim.y_scale,
                            y_offset: udim.y_offset,
                        };
                    }
                }
            }

            Ok(())
        });

        methods.add_method("TweenSize", |_, this, _args: LuaMultiValue| {
            let mut state = this.shared.borrow_mut();
            state.dirty = true;
            let _ = this.id;
            Ok(())
        });

        methods.add_method("FindFirstChildOfClass", |_, this, class: String| {
            let state = this.shared.borrow();

            Ok(state
                .tree
                .find_first_class(this.id, Class::parse(&class))
                .map(|id| LuaInstance {
                    id,
                    shared: this.shared.clone(),
                }))
        });

        methods.add_method("FindFirstAncestorOfClass", |_, this, class: String| {
            let state = this.shared.borrow();
            let wanted = Class::parse(&class);
            let mut current = state.tree.get(this.id).and_then(|node| node.parent);

            while let Some(id) = current {
                let node = state.tree.get(id);
                if node.is_some_and(|node| node.class == wanted) {
                    return Ok(Some(LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    }));
                }

                current = node.and_then(|node| node.parent);
            }

            Ok(None)
        });

        methods.add_method(
            "FindFirstChildWhichIsA",
            |_, this, (class, recursive): (String, Option<bool>)| {
                let state = this.shared.borrow();

                Ok(state
                    .tree
                    .find_first_which_is_a(this.id, &class, recursive.unwrap_or(false))
                    .map(|id| LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    }))
            },
        );

        methods.add_method("IsA", |_, this, class: String| {
            let state = this.shared.borrow();

            Ok(state.tree.get(this.id).is_some_and(|node| {
                node.class_name.as_deref() == Some(class.as_str()) || node.class.is_a(&class)
            }))
        });

        methods.add_method("GetFullName", |_, this, ()| {
            let state = this.shared.borrow();
            Ok(state.tree.get_full_name(this.id))
        });

        methods.add_method("Destroy", |_, this, ()| {
            let mut state = this.shared.borrow_mut();
            state.tree.destroy(this.id);
            state.dirty = true;
            Ok(())
        });

        methods.add_method("IsFocused", |_, this, ()| {
            let state = this.shared.borrow();
            Ok(state.focused == Some(this.id.0))
        });

        methods.add_method("CaptureFocus", |_, this, ()| {
            let mut state = this.shared.borrow_mut();
            state.focus_requests.push((this.id.0, None));
            state.dirty = true;
            Ok(())
        });

        methods.add_method(
            "ReleaseFocus",
            |_, this, (enter, _input): (Option<bool>, Option<bool>)| {
                let mut state = this.shared.borrow_mut();
                state
                    .focus_requests
                    .push((this.id.0, Some(enter.unwrap_or(false))));
                state.dirty = true;
                Ok(())
            },
        );

        methods.add_method("Clone", |_, this, ()| {
            let cloned = {
                let mut state = this.shared.borrow_mut();
                state.dirty = true;
                state.tree.clone_subtree(this.id)
            };

            Ok(cloned.map(|id| LuaInstance {
                id,
                shared: this.shared.clone(),
            }))
        });

        methods.add_method("GetAttribute", |lua, this, name: String| {
            let state = this.shared.borrow();

            let Some(value) = state
                .tree
                .get(this.id)
                .and_then(|node| node.misc.get(&name).cloned())
            else {
                return Ok(LuaValue::Nil);
            };

            Ok(match value {
                crate::instance::MiscValue::Number(number) => LuaValue::Number(number),
                crate::instance::MiscValue::Bool(flag) => LuaValue::Boolean(flag),
                crate::instance::MiscValue::Text(text) => lua
                    .create_string(&text)
                    .map(LuaValue::String)
                    .unwrap_or(LuaValue::Nil),
                crate::instance::MiscValue::Lua(index) => state
                    .misc_values
                    .get(index)
                    .cloned()
                    .unwrap_or(LuaValue::Nil),
                crate::instance::MiscValue::Nil => LuaValue::Nil,
            })
        });

        methods.add_method(
            "SetAttribute",
            |_, this, (name, value): (String, LuaValue)| {
                {
                    let mut state = this.shared.borrow_mut();
                    state.dirty = true;

                    let slot = match &value {
                        LuaValue::UserData(_) | LuaValue::Table(_) => {
                            let index = state.misc_values.len();
                            state.misc_values.push(value.clone());
                            Some(index)
                        }
                        _ => None,
                    };

                    if let Some(node) = state.tree.get_mut(this.id) {
                        let stored = match &value {
                            LuaValue::Number(number) => crate::instance::MiscValue::Number(*number),
                            LuaValue::Integer(integer) => {
                                crate::instance::MiscValue::Number(*integer as f64)
                            }
                            LuaValue::Boolean(flag) => crate::instance::MiscValue::Bool(*flag),
                            LuaValue::String(text) => {
                                crate::instance::MiscValue::Text(text.to_string_lossy().to_string())
                            }
                            LuaValue::UserData(_) | LuaValue::Table(_) => {
                                crate::instance::MiscValue::Lua(slot.unwrap_or(0))
                            }
                            _ => crate::instance::MiscValue::Nil,
                        };

                        node.misc.insert(name, stored);
                    }
                }

                Ok(())
            },
        );

        methods.add_method(
            "WaitForChild",
            |_, this, (name, _timeout): (String, Option<f64>)| {
                let state = this.shared.borrow();

                Ok(state
                    .tree
                    .find_first_child(this.id, &name)
                    .map(|id| LuaInstance {
                        id,
                        shared: this.shared.clone(),
                    }))
            },
        );

        methods.add_method("ClearAllChildren", |_, this, ()| {
            let mut state = this.shared.borrow_mut();
            let children = state.tree.children(this.id);

            for child in children {
                state.tree.destroy(child);
            }

            state.dirty = true;
            Ok(())
        });

        methods.add_method_mut("Fire", |lua, this, args: LuaMultiValue| {
            let mut values: Vec<LuaValue> = args.into_iter().collect();

            if matches!(values.first(), Some(LuaValue::UserData(value)) if value.is::<LuaInstance>()) {
                values.remove(0);
            }

            let listeners: Vec<LuaFunction> = {
                let state = this.shared.borrow();
                let Some(keys) = state.signals.get(&(this.id.0, "Event".to_string())) else {
                    return Ok(());
                };
                keys.iter()
                    .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                    .collect()
            };

            for listener in listeners {
                listener.call::<LuaMultiValue>(LuaMultiValue::from_vec(values.clone()))?;
            }

            Ok(())
        });

        // Signals: callbacks live in HostState so the host can fire them on
        // input events (clicks) without going back through Luau.
        for event_name in [
            "MouseButton1Click",
            "MouseButton2Click",
            "Activated",
            "InputBegan",
            "InputChanged",
            "InputEnded",
            "Changed",
            "MouseEnter",
            "MouseLeave",
            "MouseMoved",
        ] {
            let key = event_name.to_string();
            let once_key = key.clone();

            methods.add_method_mut(
                "Connect",
                move |lua, this, (self_event, callback): (String, LuaFunction)| {
                    let event = if self_event.is_empty() {
                        key.clone()
                    } else {
                        self_event
                    };
                    let registry_key = lua.create_registry_value(callback)?;

                    {
                        let mut state = this.shared.borrow_mut();
                        state
                            .signals
                            .entry((this.id.0, event.clone()))
                            .or_default()
                            .push(registry_key);
                    }

                    let shared = this.shared.clone();
                    let instance_id = this.id.0;
                    let disconnect_event = event.clone();

                    let connection = lua.create_table()?;
                    connection.set("Connected", true)?;
                    connection.set(
                        "Disconnect",
                        lua.create_function(move |_, _: LuaMultiValue| {
                            let mut state = shared.borrow_mut();
                            state
                                .signals
                                .remove(&(instance_id, disconnect_event.clone()));
                            Ok(())
                        })?,
                    )?;

                    Ok(connection)
                },
            );

            methods.add_method_mut(
                "Once",
                move |lua, this, (self_event, callback): (String, LuaFunction)| {
                    let event = if self_event.is_empty() {
                        once_key.clone()
                    } else {
                        self_event
                    };
                    let called = lua.create_table()?;
                    called.set("done", false)?;
                    let callback = callback.clone();
                    let wrapper = lua.create_function(move |_lua, args: LuaMultiValue| {
                        let done: bool = called.get("done")?;
                        if done {
                            return Ok(LuaValue::Nil);
                        }

                        called.set("done", true)?;
                        callback.call(args)
                    })?;
                    let registry_key = lua.create_registry_value(wrapper)?;

                    {
                        let mut state = this.shared.borrow_mut();
                        state
                            .signals
                            .entry((this.id.0, event.clone()))
                            .or_default()
                            .push(registry_key);
                    }

                    let shared = this.shared.clone();
                    let instance_id = this.id.0;
                    let disconnect_event = event.clone();

                    let connection = lua.create_table()?;
                    connection.set("Connected", true)?;
                    connection.set(
                        "Disconnect",
                        lua.create_function(move |_, _: LuaMultiValue| {
                            let mut state = shared.borrow_mut();
                            state
                                .signals
                                .remove(&(instance_id, disconnect_event.clone()));
                            Ok(())
                        })?,
                    )?;

                    Ok(connection)
                },
            );
        }
    }
}

/// Installs every global the host provides. Called once after `Lua::new()`.
pub fn install_globals(lua: &Lua, shared: Shared) -> LuaResult<()> {
    let globals = lua.globals();

    lua.set_named_registry_value("__inhaler_signals", lua.create_table()?)?;

    install_math_types(lua, &globals)?;
    install_drawing(lua, &globals, shared.clone())?;
    install_instance(lua, &globals, shared.clone())?;
    install_enums(lua, &globals)?;
    install_filesystem(lua, &globals, shared.clone())?;
    install_misc(lua, &globals, shared.clone())?;
    crate::roblox_api::install_extras(lua, &globals, shared)?;

    Ok(())
}

fn globals_set(globals: &LuaTable, name: &str, value: LuaTable) -> LuaResult<()> {
    globals.set(name, value)
}

fn install_math_types(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    let color3 = lua.create_table()?;

    let new = lua.create_function(|_, (r, g, b): (Option<f32>, Option<f32>, Option<f32>)| {
        Ok(LuaColor3 {
            r: r.unwrap_or(0.0).clamp(0.0, 1.0),
            g: g.unwrap_or(0.0).clamp(0.0, 1.0),
            b: b.unwrap_or(0.0).clamp(0.0, 1.0),
        })
    })?;

    let from_rgb = lua.create_function(|_, (r, g, b): (u8, u8, u8)| {
        Ok(LuaColor3 {
            r: r as f32 / 255.0,
            g: g as f32 / 255.0,
            b: b as f32 / 255.0,
        })
    })?;

    let from_hex = lua.create_function(|_, hex: String| {
        let cleaned = hex.trim_start_matches('#');
        let parse = |slice: &str| u8::from_str_radix(slice, 16).unwrap_or(255);

        Ok(LuaColor3 {
            r: parse(cleaned.get(0..2).unwrap_or("ff")) as f32 / 255.0,
            g: parse(cleaned.get(2..4).unwrap_or("ff")) as f32 / 255.0,
            b: parse(cleaned.get(4..6).unwrap_or("ff")) as f32 / 255.0,
        })
    })?;

    color3.set("new", new)?;
    color3.set("fromRGB", from_rgb.clone())?;
    color3.set("fromHex", from_hex)?;
    color3.set(
        "fromHSV",
        lua.create_function(|_, (h, s, v): (f32, f32, f32)| {
            let (r, g, b) = hsv_to_rgb(h, s, v);
            Ok(LuaColor3 { r, g, b })
        })?,
    )?;
    globals.set("Color3", color3)?;

    let vector2 = lua.create_table()?;
    vector2.set(
        "new",
        lua.create_function(|_, (x, y): (Option<f32>, Option<f32>)| {
            Ok(LuaVector2 {
                x: x.unwrap_or(0.0),
                y: y.unwrap_or(0.0),
            })
        })?,
    )?;
    globals.set("Vector2", vector2)?;

    let rect = lua.create_table()?;
    rect.set(
        "new",
        lua.create_function(|_, args: LuaMultiValue| {
            let values: Vec<LuaValue> = args.into_iter().collect();

            let number = |value: &LuaValue| match value {
                LuaValue::Number(number) => Some(*number as f32),
                LuaValue::Integer(integer) => Some(*integer as f32),
                _ => None,
            };

            if values.len() >= 4 {
                if let (Some(min_x), Some(min_y), Some(max_x), Some(max_y)) = (
                    number(&values[0]),
                    number(&values[1]),
                    number(&values[2]),
                    number(&values[3]),
                ) {
                    return Ok(LuaRect {
                        min_x,
                        min_y,
                        max_x,
                        max_y,
                    });
                }
            }

            if values.len() == 2 {
                if let (LuaValue::UserData(min), LuaValue::UserData(max)) = (&values[0], &values[1])
                {
                    if let (Ok(min), Ok(max)) =
                        (min.borrow::<LuaVector2>(), max.borrow::<LuaVector2>())
                    {
                        return Ok(LuaRect {
                            min_x: min.x,
                            min_y: min.y,
                            max_x: max.x,
                            max_y: max.y,
                        });
                    }
                }
            }

            Ok(LuaRect::default())
        })?,
    )?;
    globals.set("Rect", rect)?;

    // Vector3: kept as a small userdata with arithmetic, since scripts do
    // `input.Position - dragStart` style math on it.
    let vector3 = lua.create_table()?;
    vector3.set(
        "new",
        lua.create_function(|_, (x, y, z): (Option<f32>, Option<f32>, Option<f32>)| {
            Ok(LuaVector3 {
                x: x.unwrap_or(0.0),
                y: y.unwrap_or(0.0),
                z: z.unwrap_or(0.0),
            })
        })?,
    )?;
    globals_set(globals, "Vector3", vector3)?;

    // TweenInfo.new(time, style, direction, repeatCount, reverses, delay)
    let tween_info = lua.create_table()?;
    let new_tween_info = lua.create_function(|lua, args: LuaMultiValue| {
        let values = args.into_iter().collect::<Vec<_>>();
        let number_at = |index: usize, default: f64| match values.get(index) {
            Some(LuaValue::Number(value)) => *value,
            Some(LuaValue::Integer(value)) => *value as f64,
            _ => default,
        };
        let time = number_at(0, 1.0);
        let style = match values.get(1) {
            Some(value) => value.clone(),
            None => LuaValue::String(lua.create_string("Quad")?),
        };
        let direction = match values.get(2) {
            Some(value) => value.clone(),
            None => LuaValue::String(lua.create_string("Out")?),
        };
        let repeat_count = number_at(3, 0.0) as i64;
        let reverses = matches!(values.get(4), Some(LuaValue::Boolean(true)));
        let delay_time = number_at(5, 0.0);

        let table = lua.create_table()?;
        table.set("Time", time)?;
        table.set("EasingStyle", style)?;
        table.set("EasingDirection", direction)?;
        table.set("RepeatCount", repeat_count)?;
        table.set("Reverses", reverses)?;
        table.set("DelayTime", delay_time)?;
        Ok(table)
    })?;
    tween_info.set("new", new_tween_info)?;
    globals_set(globals, "TweenInfo", tween_info)?;

    let udim2 = lua.create_table()?;
    udim2.set(
        "new",
        lua.create_function(|_, args: LuaMultiValue| {
            let values = args.into_iter().collect::<Vec<_>>();
            let number_at = |index: usize, default: f32| match values.get(index) {
                Some(LuaValue::Number(value)) => *value as f32,
                Some(LuaValue::Integer(value)) => *value as f32,
                _ => default,
            };
            Ok(LuaUDim2 {
                x_scale: number_at(0, 0.0),
                x_offset: number_at(1, 0.0),
                y_scale: number_at(2, 0.0),
                y_offset: number_at(3, 0.0),
            })
        })?,
    )?;
    udim2.set(
        "fromScale",
        lua.create_function(|_, (x, y): (Option<f32>, Option<f32>)| {
            Ok(LuaUDim2 {
                x_scale: x.unwrap_or(0.0),
                x_offset: 0.0,
                y_scale: y.unwrap_or(0.0),
                y_offset: 0.0,
            })
        })?,
    )?;
    udim2.set(
        "fromOffset",
        lua.create_function(|_, (x, y): (Option<f32>, Option<f32>)| {
            Ok(LuaUDim2 {
                x_scale: 0.0,
                x_offset: x.unwrap_or(0.0),
                y_scale: 0.0,
                y_offset: y.unwrap_or(0.0),
            })
        })?,
    )?;
    globals.set("UDim2", udim2)?;

    let udim = lua.create_table()?;
    udim.set(
        "new",
        lua.create_function(|_, (scale, offset): (Option<f32>, Option<f32>)| {
            Ok(LuaUDim2 {
                x_scale: scale.unwrap_or(0.0),
                x_offset: offset.unwrap_or(0.0),
                y_scale: scale.unwrap_or(0.0),
                y_offset: offset.unwrap_or(0.0),
            })
        })?,
    )?;
    globals.set("UDim", udim)?;

    Ok(())
}

fn install_drawing(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let drawing = lua.create_table()?;

    let store = shared.clone();
    drawing.set(
        "new",
        lua.create_function(move |_, kind: String| {
            let Some(drawing_type) = DrawingType::parse(&kind) else {
                return Err(LuaError::RuntimeError(format!(
                    "Drawing.new: unsupported type '{kind}'"
                )));
            };

            let id = {
                let mut state = store.borrow_mut();
                state.dirty = true;
                state.drawing.create(drawing_type)
            };

            Ok(LuaDrawing {
                id,
                shared: store.clone(),
            })
        })?,
    )?;

    let clear_store = shared.clone();
    drawing.set(
        "clear",
        lua.create_function(move |_, ()| {
            let mut state = clear_store.borrow_mut();
            state.drawing.clear();
            state.dirty = true;
            Ok(())
        })?,
    )?;

    let fonts = lua.create_table()?;
    for (index, name) in [
        "UI",
        "System",
        "SystemBold",
        "Plex",
        "Monospace",
        "Gotham",
        "GothamBold",
        "GothamBlack",
        "Arial",
        "ArialBold",
        "SourceSans",
        "SourceSansBold",
        "SourceSansSemibold",
        "SourceSansLight",
        "SourceSansItalic",
        "Bodoni",
        "Garamond",
        "Cartoon",
        "Code",
        "Highway",
        "SciFi",
        "Arcade",
        "Fantasy",
        "Antique",
    ]
    .iter()
    .enumerate()
    {
        fonts.set(name.to_string(), index)?;
    }

    drawing.set("Fonts", fonts)?;
    globals.set("Drawing", drawing)?;

    Ok(())
}

/// Instance-shaped table used for services that have no bespoke behaviour.
/// Real Roblox services are Instances; exposing the common members keeps
/// executor scripts working even when the service has no host-side state.
fn generic_service(lua: &Lua, name: &str) -> LuaResult<LuaTable> {
	let service = lua.create_table()?;
	service.set("Name", name)?;
	service.set("ClassName", name)?;

	service.set(
		"GetChildren",
		lua.create_function(|_, _: LuaMultiValue| Ok(Vec::<LuaValue>::new()))?,
	)?;
	service.set(
		"GetDescendants",
		lua.create_function(|_, _: LuaMultiValue| Ok(Vec::<LuaValue>::new()))?,
	)?;
	service.set(
		"FindFirstChild",
		lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
	)?;
	service.set(
		"WaitForChild",
		lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
	)?;
	service.set(
		"FindFirstChildOfClass",
		lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
	)?;

	let class = name.to_string();
	service.set(
		"IsA",
		lua.create_function(move |_, args: LuaMultiValue| {
			let candidate = args.into_iter().rev().find_map(|value| match value {
				LuaValue::String(text) => Some(text.to_string_lossy().to_string()),
				_ => None,
			});
			Ok(candidate.as_deref() == Some(class.as_str()) || candidate.as_deref() == Some("Instance"))
		})?,
	)?;
	service.set(
		"GetAttribute",
		lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
	)?;
	service.set(
		"SetAttribute",
		lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
	)?;
	service.set(
		"AddTag",
		lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
	)?;
	service.set(
		"RemoveTag",
		lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
	)?;
	service.set(
		"HasTag",
		lua.create_function(|_, _: LuaMultiValue| Ok(false))?,
	)?;
	service.set(
		"Destroy",
		lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
	)?;
	service.set(
		"GetService",
		lua.create_function(|lua, args: LuaMultiValue| {
			let game: LuaTable = lua.globals().get("game")?;
			let get_service: LuaFunction = game.get("GetService")?;
			get_service.call::<LuaMultiValue>(args)
		})?,
	)?;

	let clone_name = name.to_string();
	service.set(
		"Clone",
		lua.create_function(move |lua, _: LuaMultiValue| {
			generic_service(lua, &clone_name).map(LuaValue::Table)
		})?,
	)?;

	Ok(service)
}

fn install_instance(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let instance = lua.create_table()?;

    let store = shared.clone();
    instance.set(
        "new",
        lua.create_function(move |_, (class, parent): (String, Option<LuaValue>)| {
            let parsed = Class::parse(&class);

            // Match Roblox: unknown classes still exist, they just do not render.
            let id = {
                let mut state = store.borrow_mut();
                state.dirty = true;
                state.tree.create(parsed, None)
            };

            if std::env::var("INHALER_DEBUG_CREATE").is_ok() {
                eprintln!("[create] {class} -> id {id:?} parsed={parsed:?}");
            }

            let node = LuaInstance {
                id,
                shared: store.clone(),
            };

            if let Some(LuaValue::UserData(ud)) = parent {
                if let Ok(parent_node) = ud.borrow::<LuaInstance>() {
                    let parent_id = parent_node.id;
                    drop(parent_node);

                    let mut state = store.borrow_mut();
                    state.tree.set_parent(id, Some(parent_id));
                }
            }

            Ok(node)
        })?,
    )?;

    globals.set("Instance", instance)?;

    // `game` exposing a few services scripts poke at.
    let game = lua.create_table()?;
    game.set("PlaceId", 0)?;
    game.set("JobId", "inhaler-host")?;

    let store = shared.clone();
    let service_cache = lua.create_table()?;
    // Accepts both `game:GetService("X")` (self first) and `game.GetService("X")`.
    game.set(
        "GetService",
        lua.create_function(move |lua, args: LuaMultiValue| {
            let name = args
                .into_iter()
                .find_map(|value| match value {
                    LuaValue::String(text) => Some(text.to_string_lossy().to_string()),
                    _ => None,
                })
                .ok_or_else(|| {
                    LuaError::RuntimeError("GetService expects a service name".to_string())
                })?;

            if let Ok(cached) = service_cache.get::<LuaValue>(name.clone()) {
                if cached != LuaValue::Nil {
                    return Ok(cached);
                }
            }

            // Services with real behaviour live in the `_IY*` globals installed
            // by `roblox_api`; those take priority over inert tree nodes.
            let extras: &[(&str, &str)] = &[
                ("UserInputService", "_IYUserInputService"),
                ("RunService", "_IYRunService"),
                ("TweenService", "_IYTweenService"),
                ("HttpService", "_IYHttpService"),
                ("Players", "_IYPlayers"),
                ("Workspace", "workspace"),
            ];

            for (service_name, global_name) in extras {
                if *service_name == name {
                    if let Ok(value) = lua.globals().get::<LuaValue>(*global_name) {
                        if value != LuaValue::Nil {
                            return Ok(value);
                        }
                    }
                }
            }

            if name == "TextService" {
                let text_service = generic_service(lua, "TextService")?;
                text_service.set(
                    "GetTextBoundsAsync",
                    lua.create_function(|_lua, args: LuaMultiValue| {
                        let values: Vec<LuaValue> = args.into_iter().collect();
                        let params = values.iter().find_map(|value| match value {
                            LuaValue::Table(table) => Some(table),
                            _ => None,
                        });
                        let (text, size) = match params {
                            Some(table) => {
                                let text = table.get::<String>("Text").unwrap_or_default();
                                let size = table
                                    .get::<f32>("TextSize")
                                    .or_else(|_| table.get::<f32>("Size"))
                                    .unwrap_or(8.0);
                                (text, size)
                            }
                            None => (String::new(), 8.0),
                        };

                        Ok(LuaVector2 {
                            x: text.chars().count() as f32 * size * 0.5,
                            y: size,
                        })
                    })?,
                )?;
                service_cache.set(name.clone(), text_service.clone())?;
                return Ok(LuaValue::Table(text_service));
            }

            // Services without bespoke behaviour still need their signals so
            // scripts can connect at load time (e.g. TextChatService).
            let service_signals: &[(&str, &[&str])] = &[
                ("TextChatService", &["MessageReceived", "OnIncomingMessage"]),
                ("CaptureService", &["CaptureBegan", "CaptureEnded"]),
                (
                    "SocialService",
                    &["GameInvitePromptClosed", "CallInviteStateChanged"],
                ),
                ("ContentProvider", &[]),
                ("CollectionService", &[]),
                ("Debris", &[]),
                ("GroupService", &[]),
                (
                    "Teams",
                    &["PlayerAdded", "PlayerRemoved", "ChildAdded", "ChildRemoved"],
                ),
                ("StarterPlayer", &[]),
                ("Lighting", &[]),
                ("SoundService", &[]),
                (
                    "TeleportService",
                    &["TeleportInitFailed", "LocalPlayerTeleport"],
                ),
                ("InsertService", &[]),
                ("Stats", &[]),
                ("MaterialService", &[]),
                ("AvatarEditorService", &[]),
                ("TextService", &[]),
                ("VoiceChatService", &[]),
                ("ExperienceService", &[]),
                (
                    "ProximityPromptService",
                    &["PromptTriggered", "PromptShown", "PromptHidden"],
                ),
                (
                    "MarketplaceService",
                    &["PromptPurchaseFinished", "PromptGamePassPurchaseFinished"],
                ),
                (
                    "GuiService",
                    &["ErrorMessageChanged", "MenuOpened", "MenuClosed"],
                ),
                ("StarterGui", &["CoreGuiChangedSignal"]),
                ("UserInputService", &[]),
            ];

            let is_gui_service = name == "GuiService";

            for (service_name, events) in service_signals {
                if *service_name != name {
                    continue;
                }

                let table = generic_service(lua, &name)?;

                if name == "CollectionService" {
                    table.set(
                        "GetTagged",
                        lua.create_function(|_, _: LuaMultiValue| Ok(Vec::<LuaValue>::new()))?,
                    )?;
                } else if name == "Debris" {
                    table.set(
                        "AddItem",
                        lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
                    )?;
                } else if name == "ContentProvider" {
                    table.set(
                        "PreloadAsync",
                        lua.create_function(|_, _: LuaMultiValue| Ok(true))?,
                    )?;
                }

                if is_gui_service {
                    table.set(
                        "GetErrorType",
                        lua.create_function(|_, _: LuaMultiValue| Ok(LuaValue::Nil))?,
                    )?;
                }

                for event in *events {
                    table.set(
                        *event,
                        crate::roblox_api::make_signal(
                            lua,
                            store.clone(),
                            u32::MAX - 10,
                            Box::leak(event.to_string().into_boxed_str()),
                        )?,
                    )?;
                }

                service_cache.set(name.clone(), table.clone())?;
                return Ok(LuaValue::Table(table));
            }

            // Everything else is a real instance under the tree root, so
            // `foo.Parent = game:GetService("CoreGui")` works like Roblox.
            let id = {
                let mut state = store.borrow_mut();
                let existing = state
                    .tree
                    .children(state.tree.root)
                    .into_iter()
                    .find(|child| {
                        state
                            .tree
                            .get(*child)
                            .is_some_and(|node| node.name == name && node.class == Class::Folder)
                    });

                match existing {
                    Some(id) => id,
                    None => {
                        let id = state.tree.create(Class::Folder, Some(name.clone()));
                        if let Some(node) = state.tree.get_mut(id) {
                            node.class_name = Some(name.clone());
                        }
                        let root = state.tree.root;
                        state.tree.set_parent(id, Some(root));
                        id
                    }
                }
            };

            let service = lua.create_userdata(LuaInstance {
                id,
                shared: store.clone(),
            })?;

            Ok(LuaValue::UserData(service))
        })?,
    )?;

    let _ = store;
    globals.set("game", game)?;

    Ok(())
}

fn install_enums(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    // Enum categories and items are created on demand: scripts touch dozens of
    // categories, and an unknown one is always a name we can materialize.
    let categories = lua.create_table()?;

    let category_index = lua.create_function(|lua, (categories, name): (LuaTable, String)| {
        // Cache so `Enum.Font` is stable across accesses.
        if let Ok(existing) = categories.get::<LuaValue>(name.clone()) {
            if existing != LuaValue::Nil {
                return Ok(existing);
            }
        }

        let category = lua.create_table()?;

        let index = lua.create_function(|lua, (_t, item): (LuaTable, LuaValue)| {
            let item_name = match &item {
                LuaValue::String(text) => text.to_string_lossy().to_string(),
                _ => return Ok(LuaValue::Nil),
            };

            Ok(LuaValue::UserData(lua.create_userdata(LuaEnumItem {
                name: item_name,
                value: 0,
            })?))
        })?;

        // `Enum.X:GetEnumItems()` returns the items scripts expect to iterate.
        category.set(
            "GetEnumItems",
            lua.create_function(|lua, _args: LuaMultiValue| {
                let items = lua.create_table()?;
                Ok(items)
            })?,
        )?;

        let metatable = lua.create_table()?;
        metatable.set("__index", index)?;
        let _ = category.set_metatable(Some(metatable));

        categories.set(name, category.clone())?;
        Ok(LuaValue::Table(category))
    })?;

    let category_metatable = lua.create_table()?;
    category_metatable.set("__index", category_index)?;
    let _ = categories.set_metatable(Some(category_metatable));

    globals.set("Enum", categories)?;

    Ok(())
}

fn install_filesystem(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    let read = shared.clone();
    globals.set(
        "readfile",
        lua.create_function(move |_, path: String| {
            let state = read.borrow();
            state
                .workspace
                .read(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let write = shared.clone();
    globals.set(
        "writefile",
        lua.create_function(move |_, (path, contents): (String, LuaValue)| {
            let bytes = match contents {
                LuaValue::String(text) => text.as_bytes().to_vec(),
                other => {
                    return Err(LuaError::RuntimeError(format!(
                        "writefile expects a string, got {}",
                        other.type_name()
                    )))
                }
            };

            let state = write.borrow();
            state
                .workspace
                .write(&path, &bytes)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let append = shared.clone();
    globals.set(
        "appendfile",
        lua.create_function(move |_, (path, contents): (String, String)| {
            let state = append.borrow();
            state
                .workspace
                .append(&path, contents.as_bytes())
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let exists = shared.clone();
    globals.set(
        "isfile",
        lua.create_function(move |_, path: String| {
            let state = exists.borrow();
            Ok(state.workspace.is_file(&path))
        })?,
    )?;

    let folder = shared.clone();
    globals.set(
        "isfolder",
        lua.create_function(move |_, path: String| {
            let state = folder.borrow();
            Ok(state.workspace.is_folder(&path))
        })?,
    )?;

    let make = shared.clone();
    globals.set(
        "makefolder",
        lua.create_function(move |_, path: String| {
            let state = make.borrow();
            state
                .workspace
                .make_folder(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let delete_file = shared.clone();
    globals.set(
        "delfile",
        lua.create_function(move |_, path: String| {
            let state = delete_file.borrow();
            state
                .workspace
                .delete_file(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let delete_folder = shared.clone();
    globals.set(
        "delfolder",
        lua.create_function(move |_, path: String| {
            let state = delete_folder.borrow();
            state
                .workspace
                .delete_folder(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))
        })?,
    )?;

    let list = shared.clone();
    globals.set(
        "listfiles",
        lua.create_function(move |lua, path: String| {
            let state = list.borrow();
            let entries = state
                .workspace
                .list(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))?;

            let table = lua.create_table()?;

            for (index, entry) in entries.into_iter().enumerate() {
                table.set(index + 1, entry)?;
            }

            Ok(table)
        })?,
    )?;

    let load = shared.clone();
    globals.set(
        "loadfile",
        lua.create_function(move |lua, path: String| {
            let source = {
                let state = load.borrow();
                state
                    .workspace
                    .read(&path)
                    .map_err(|error| LuaError::RuntimeError(error.to_string()))?
            };

            let chunk_name = format!("={path}");
            let function = lua.load(source).set_name(chunk_name).into_function()?;
            Ok(function)
        })?,
    )?;

    let run = shared.clone();
    globals.set(
        "dofile",
        lua.create_function(move |lua, path: String| {
            let source = {
                let state = run.borrow();
                state
                    .workspace
                    .read(&path)
                    .map_err(|error| LuaError::RuntimeError(error.to_string()))?
            };

            let chunk_name = format!("={path}");
            lua.load(source)
                .set_name(chunk_name)
                .eval::<LuaMultiValue>()
        })?,
    )?;

    let asset = shared.clone();
    globals.set(
        "getcustomasset",
        lua.create_function(move |_, path: String| {
            let state = asset.borrow();
            let resolved = state
                .workspace
                .resolve(&path)
                .map_err(|error| LuaError::RuntimeError(error.to_string()))?;

            Ok(format!("rbxasset://{}", resolved.to_string_lossy()))
        })?,
    )?;

    let workspace_root = shared;
    globals.set(
        "getworkspace",
        lua.create_function(move |_, ()| {
            let state = workspace_root.borrow();
            Ok(state.workspace.root().to_string_lossy().to_string())
        })?,
    )?;

    Ok(())
}

fn install_task(lua: &Lua, globals: &LuaTable) -> LuaResult<()> {
    let task_table: LuaTable = lua
        .load(
            r#"
                local queue = {}

                local function clock()
                    if os and os.clock then
                        return os.clock()
                    end
                    return 0
                end

                local function schedule(co, seconds, resume_value)
                    queue[#queue + 1] = {
                        co = co,
                        due = clock() + math.max(seconds or 0, 0),
                        resume_value = resume_value,
                    }
                end

                local function wait(seconds)
                    local co = coroutine.running()
                    if co == nil then
                        return seconds or 0.03
                    end

                    local delay = seconds or 0.03
                    schedule(co, delay, delay)
                    return coroutine.yield(delay)
                end

                local function spawn(fn, ...)
                    local co = coroutine.create(fn)
                    local ok, err = coroutine.resume(co, ...)
                    if not ok then
                        error(err, 0)
                    end
                    return co
                end

                local function defer(fn, ...)
                    local args = {...}
                    local co = coroutine.create(function()
                        return fn(unpack(args))
                    end)
                    schedule(co, 0)
                    return co
                end

                local function delay(seconds, fn, ...)
                    local args = {...}
                    local co = coroutine.create(function()
                        return fn(unpack(args))
                    end)
                    schedule(co, seconds)
                    return co
                end

                local function cancel(co)
                    if type(co) ~= 'thread' then
                        error('task.cancel expects a thread', 2)
                    end

                    for index = #queue, 1, -1 do
                        if queue[index].co == co then
                            table.remove(queue, index)
                        end
                    end

                    if coroutine.status(co) ~= 'dead' and coroutine.close then
                        pcall(coroutine.close, co)
                    end
                end

                local function synchronize()
                    -- The host has one serial Luau execution context.
                end

                local function __drain()
                    local now = clock()
                    local pending = queue
                    queue = {}
                    for _, entry in ipairs(pending) do
                        if entry.due <= now then
                            local ok, err = coroutine.resume(entry.co, entry.resume_value)
                            if not ok then
                                warn('task error: ' .. tostring(err))
                            end
                        else
                            queue[#queue + 1] = entry
                        end
                    end

                    return #queue
                end

                return {
                    wait = wait,
                    spawn = spawn,
                    defer = defer,
                    delay = delay,
                    cancel = cancel,
                    synchronize = synchronize,
                    desynchronize = synchronize,
                    __drain = __drain,
                }
            "#,
        )
        .eval::<LuaTable>()?;

    globals.set("task", task_table.clone())?;
    let wait_fn = task_table.get::<LuaFunction>("wait")?;
    globals.set("wait", wait_fn.clone())?;
    globals.set("Wait", wait_fn)?;
    Ok(())
}

fn install_misc(lua: &Lua, globals: &LuaTable, shared: Shared) -> LuaResult<()> {
    globals.set(
        "identifyexecutor",
        lua.create_function(|_, ()| Ok(("Inhaler_Host", "0.1.0")))?,
    )?;

    globals.set(
        "getexecutorname",
        lua.create_function(|_, ()| Ok(("Inhaler_Host", "0.1.0")))?,
    )?;

    let getgenv = shared.clone();
    globals.set(
        "getgenv",
        lua.create_function(move |lua, ()| {
            let _ = getgenv;
            // A per-host table so scripts can share state across chunks.
            match lua.named_registry_value::<Option<LuaTable>>("__inhaler_genv")? {
                Some(table) => Ok(table),
                None => {
                    let table = lua.create_table()?;
                    lua.set_named_registry_value("__inhaler_genv", table.clone())?;
                    Ok(table)
                }
            }
        })?,
    )?;

    install_task(lua, globals)?;

    // `warn` prints to stderr in Roblox. Luau's standard libraries do not
    // provide it, and scripts (including IY) call it unconditionally.
    globals.set(
        "warn",
        lua.create_function(|_, args: LuaMultiValue| {
            let parts: Vec<String> = args
                .iter()
                .map(|value| match value {
                    LuaValue::String(text) => text.to_string_lossy().to_string(),
                    other => format!("{other:?}"),
                })
                .collect();

            eprintln!("warn: {}", parts.join("\t"));
            Ok(())
        })?,
    )?;

    globals.set(
        "tick",
        lua.create_function(|_, ()| {
            Ok(std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|duration| duration.as_secs_f64())
                .unwrap_or(0.0))
        })?,
    )?;

    globals.set(
        "time",
        lua.create_function(|_, ()| Ok(std::time::Instant::now().elapsed().as_secs_f64()))?,
    )?;

    // Test hook: lets automated tests drive a click without a real mouse.
    let click_state = shared.clone();
    let test = lua.create_table()?;
    test.set(
        "click",
        lua.create_function(move |lua, args: LuaMultiValue| {
            let mut values = args.into_iter();
            let x = values
                .next()
                .and_then(|value| match value {
                    LuaValue::Integer(number) => Some(number as f64),
                    LuaValue::Number(number) => Some(number),
                    LuaValue::String(text) => text.to_string_lossy().parse::<f64>().ok(),
                    _ => None,
                })
                .unwrap_or(0.0) as f32;
            let y = values
                .next()
                .and_then(|value| match value {
                    LuaValue::Integer(number) => Some(number as f64),
                    LuaValue::Number(number) => Some(number),
                    LuaValue::String(text) => text.to_string_lossy().parse::<f64>().ok(),
                    _ => None,
                })
                .unwrap_or(0.0) as f32;

            let button = values
                .next()
                .and_then(|value| match value {
                    LuaValue::Integer(number) => Some(number),
                    LuaValue::Number(number) => Some(number as i64),
                    LuaValue::String(text) => {
                        let normalized = text.to_string_lossy().to_ascii_lowercase();
                        match normalized.as_str() {
                            "left" | "l" | "1" => Some(1),
                            "right" | "r" | "2" => Some(2),
                            _ => None,
                        }
                    }
                    _ => None,
                })
                .unwrap_or(1);

            let event_name = if button == 2 {
                "MouseButton2Click"
            } else {
                "MouseButton1Click"
            };

            let listeners: Vec<LuaFunction> = {
                let mut state = click_state.borrow_mut();
                let viewport = crate::math::Rect::new(0.0, 0.0, 1280.0, 720.0);
                let hit = crate::gui::hit_test(&state.tree, viewport, (x, y));

                let Some(id) = hit else {
                    return Ok(0);
                };

                let Some(keys) = state.signals.remove(&(id.0, event_name.to_string())) else {
                    return Ok(0);
                };

                // Keep the listeners for the next click.
                let count = keys.len();
                let mut functions = Vec::with_capacity(count);

                for key in &keys {
                    if let Ok(function) = lua.registry_value::<LuaFunction>(key) {
                        functions.push(function);
                    }
                }

                state.signals.insert((id.0, event_name.to_string()), keys);
                functions
            };

            let mut fired = 0;

            for function in listeners {
                crate::roblox_api::spawn_listener(lua, &function, LuaMultiValue::new());
                fired += 1;
            }

            Ok(fired)
        })?,
    )?;

    // Test hook: scroll the `ScrollingFrame` under `(x, y)` without a wheel.
    let scroll_state = shared.clone();
    test.set(
        "scroll",
        lua.create_function(move |_, (x, y, delta): (f32, f32, f32)| {
            let mut state = scroll_state.borrow_mut();
            let viewport = crate::math::Rect::new(0.0, 0.0, 1280.0, 720.0);

            let Some(id) = crate::gui::pick_scrollable(&state.tree, viewport, (x, y)) else {
                return Ok(0);
            };

            let Some(rect) = crate::gui::absolute_rect(&state.tree, viewport, id) else {
                return Ok(0);
            };

            let changed = state.tree.scroll_canvas(id, rect, 0.0, delta);

            if changed {
                state.dirty = true;
                Ok(1)
            } else {
                Ok(0)
            }
        })?,
    )?;

    // Test hook: pretend the left button was pressed / moved / released.
    let drag_state = shared.clone();
    test.set(
        "drag",
        lua.create_function(move |_, (x, y, dx, dy): (f32, f32, f32, f32)| {
            let mut state = drag_state.borrow_mut();
            let viewport = crate::math::Rect::new(0.0, 0.0, 1280.0, 720.0);

            let Some(id) = crate::gui::pick_at(&state.tree, viewport, (x, y)) else {
                return Ok(0);
            };

            let Some(node) = state.tree.get(id) else {
                return Ok(0);
            };

            if !node.props.draggable {
                return Ok(0);
            }

            if let Some(node) = state.tree.get_mut(id) {
                node.props.position.x_offset += dx;
                node.props.position.y_offset += dy;
            }

            state.dirty = true;
            Ok(id.0)
        })?,
    )?;

    // Test hook: drive the executor Mouse object's movement and primary-down signals.
    let mouse_state = shared.clone();
    test.set(
        "mouse",
        lua.create_function(move |lua, (x, y, action): (f32, f32, String)| {
            if let Ok(Some(mouse)) = lua.globals().get::<Option<LuaTable>>("_IYMouse") {
                mouse.set("X", x)?;
                mouse.set("Y", y)?;
            }

            match action.as_str() {
                "move" => dispatch_test_signal(
                    lua,
                    &mouse_state,
                    u32::MAX - 1,
                    "Move",
                    vec![LuaValue::Number(x as f64), LuaValue::Number(y as f64)],
                ),
                "button1down" => {
                    dispatch_test_signal(lua, &mouse_state, u32::MAX - 1, "Button1Down", Vec::new())
                }
                _ => return Ok(0),
            }

            Ok(1)
        })?,
    )?;

    // Test hook: deliver `InputBegan`/`InputChanged`/`InputEnded` to the
    // element under `(x, y)` with a real input table, like the window does.
    let input_state = shared.clone();
    test.set(
        "input",
        lua.create_function(move |lua, (x, y, kind): (f32, f32, String)| {
            let viewport = crate::math::Rect::new(0.0, 0.0, 1280.0, 720.0);

            // `begin` latches onto the element under the cursor; later events
            // keep going there, mimicking the host's mouse capture.
            let target = {
                let mut state = input_state.borrow_mut();

                if kind == "begin" {
                    state.test_input_target =
                        crate::gui::pick_at(&state.tree, viewport, (x, y)).map(|id| id.0);
                    // A new gesture always starts with fresh input objects.
                    state.test_input_object = None;
                    state.test_movement_object = None;
                }

                state
                    .test_input_target
                    .map(crate::instance::InstanceId)
                    .or_else(|| crate::gui::pick_at(&state.tree, viewport, (x, y)))
            };

            let Some(id) = target else {
                return Ok(0);
            };

            let (event, state_name, input_type) = match kind.as_str() {
                "begin" => ("InputBegan", "Begin", "MouseButton1"),
                "end" => ("InputEnded", "End", "MouseButton1"),
                _ => ("InputChanged", "Change", "MouseMovement"),
            };

            // Mouse-button and mouse-movement objects have distinct identities;
            // the movement object is shared between the element and service events.
            let input = {
                let cached = {
                    let state = input_state.borrow();
                    if kind == "change" {
                        state.test_movement_object.clone()
                    } else {
                        state.test_input_object.clone()
                    }
                };

                if let Some(table) = cached {
                    let (previous_x, previous_y) =
                        crate::roblox_api::input_object_position(&table)?;
                    crate::roblox_api::update_input_object_position(
                        &table,
                        (x, y),
                        (x - previous_x, y - previous_y),
                    )?;
                    crate::roblox_api::set_input_object_state(lua, &table, state_name)?;
                    table
                } else {
                    let delta = if kind == "change" {
                        input_state
                            .borrow()
                            .test_input_object
                            .as_ref()
                            .and_then(|button| {
                                crate::roblox_api::input_object_position(button).ok()
                            })
                            .map(|(start_x, start_y)| (x - start_x, y - start_y))
                            .unwrap_or((0.0, 0.0))
                    } else {
                        (0.0, 0.0)
                    };
                    let table = crate::roblox_api::create_input_object(
                        lua,
                        input_type,
                        state_name,
                        (x, y),
                        delta,
                    )?;
                    let mut state = input_state.borrow_mut();
                    if kind == "change" {
                        state.test_movement_object = Some(table.clone());
                    } else {
                        state.test_input_object = Some(table.clone());
                    }
                    table
                }
            };

            if kind == "end" {
                crate::roblox_api::fire_input_object_changed(lua, &input, "UserInputState")?;
            }

            let listeners: Vec<LuaFunction> = {
                let state = input_state.borrow();
                state
                    .signals
                    .get(&(id.0, event.to_string()))
                    .map(|keys| {
                        keys.iter()
                            .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                            .collect()
                    })
                    .unwrap_or_default()
            };

            let mut fired = 0;

            for listener in listeners {
                crate::roblox_api::spawn_listener(
                    lua,
                    &listener,
                    LuaMultiValue::from_vec(vec![
                        LuaValue::Table(input.clone()),
                        LuaValue::Boolean(false),
                    ]),
                );
                fired += 1;
            }

            // Mirror the event on `UserInputService` so service-level handlers
            // (IY's `dragMain`) see the same input table.
            let service_listeners: Vec<LuaFunction> = {
                let state = input_state.borrow();
                state
                    .signals
                    .get(&(u32::MAX - 3, event.to_string()))
                    .map(|keys| {
                        keys.iter()
                            .filter_map(|key| lua.registry_value::<LuaFunction>(key).ok())
                            .collect()
                    })
                    .unwrap_or_default()
            };

            for listener in service_listeners {
                crate::roblox_api::spawn_listener(
                    lua,
                    &listener,
                    LuaMultiValue::from_vec(vec![
                        LuaValue::Table(input.clone()),
                        LuaValue::Boolean(false),
                    ]),
                );
                fired += 1;
            }

            if kind == "end" {
                let mut state = input_state.borrow_mut();
                state.test_input_target = None;
                state.test_input_object = None;
                state.test_movement_object = None;
            }

            Ok(fired)
        })?,
    )?;

    // Test hook: inject characters through the same keyboard-facing signals
    // and focused TextBox state used by the window event loop.
    let keyboard_state = shared.clone();
    test.set(
        "type",
        lua.create_function(move |lua, text: String| {
            let focus_target = {
                let mut state = keyboard_state.borrow_mut();
                while !state.focus_requests.is_empty() {
                    let (id, enter_pressed) = state.focus_requests.remove(0);
                    if enter_pressed.is_none() {
                        state.focused = Some(id);
                    } else if state.focused == Some(id) {
                        state.focused = None;
                    }
                }
                state.focused
            };

            for character in text.chars() {
                let key_name = match character {
                    'a'..='z' | 'A'..='Z' => character.to_ascii_uppercase().to_string(),
                    '0' => "Zero".to_string(),
                    '1' => "One".to_string(),
                    '2' => "Two".to_string(),
                    '3' => "Three".to_string(),
                    '4' => "Four".to_string(),
                    '5' => "Five".to_string(),
                    '6' => "Six".to_string(),
                    '7' => "Seven".to_string(),
                    '8' => "Eight".to_string(),
                    '9' => "Nine".to_string(),
                    ' ' => "Space".to_string(),
                    _ => character.to_string(),
                };
                let key_code = lua
                    .globals()
                    .get::<LuaTable>("Enum")?
                    .get::<LuaTable>("KeyCode")?
                    .get::<LuaValue>(key_name.as_str())
                    .unwrap_or(LuaValue::Nil);
                let held = lua
                    .named_registry_value::<Option<LuaTable>>("__inhaler_keys")?
                    .unwrap_or(lua.create_table()?);
                held.set(key_name.as_str(), true)?;
                lua.set_named_registry_value("__inhaler_keys", &held)?;

                let input = lua.create_table()?;
                input.set("KeyCode", key_code.clone())?;
                input.set("UserInputType", "Keyboard")?;
                input.set("UserInputState", "Begin")?;
                input.set("Position", lua.create_table()?)?;
                input.set("Delta", lua.create_table()?)?;

                let key_text = character.to_string();
                for (id, signal, args) in [
                    (
                        u32::MAX - 3,
                        "InputBegan",
                        vec![LuaValue::Table(input.clone())],
                    ),
                    (
                        u32::MAX - 1,
                        "KeyDown",
                        vec![LuaValue::String(lua.create_string(&key_text)?)],
                    ),
                ] {
                    dispatch_test_signal(lua, &keyboard_state, id, signal, args);
                }

                if let Some(id) = focus_target {
                    let changed = {
                        let mut state = keyboard_state.borrow_mut();
                        let Some(node) = state.tree.get_mut(crate::instance::InstanceId(id)) else {
                            continue;
                        };
                        if node.class != Class::TextBox || node.props.text.len() >= 512 {
                            false
                        } else {
                            node.props.text.push(character);
                            state.dirty = true;
                            true
                        }
                    };
                    if changed {
                        dispatch_test_signal(lua, &keyboard_state, id, "Changed", Vec::new());
                    }
                }

                held.set(key_name.as_str(), false)?;
                let input_ended = lua.create_table()?;
                input_ended.set("KeyCode", key_code)?;
                input_ended.set("UserInputType", "Keyboard")?;
                input_ended.set("UserInputState", "End")?;
                input_ended.set("Position", lua.create_table()?)?;
                input_ended.set("Delta", lua.create_table()?)?;
                dispatch_test_signal(
                    lua,
                    &keyboard_state,
                    u32::MAX - 3,
                    "InputEnded",
                    vec![LuaValue::Table(input_ended)],
                );
                dispatch_test_signal(
                    lua,
                    &keyboard_state,
                    u32::MAX - 1,
                    "KeyUp",
                    vec![LuaValue::String(lua.create_string(&key_text)?)],
                );
            }

            Ok(text.chars().count())
        })?,
    )?;

    globals.set("__test", test)?;

    let exit = shared;
    globals.set(
        "requestexit",
        lua.create_function(move |_, ()| {
            exit.borrow_mut().should_exit = true;
            Ok(())
        })?,
    )?;

    Ok(())
}

#[cfg(test)]
mod task_tests {
    use super::*;

    #[test]
    fn deferred_and_delayed_tasks_can_be_cancelled_and_drained() {
        let lua = Lua::new();
        let globals = lua.globals();
        install_task(&lua, &globals).unwrap();
        lua.load(
            r#"
                local ran = {}
                local cancelled_defer = task.defer(function()
                    ran.cancelled_defer = true
                end)
                task.cancel(cancelled_defer)

                local deferred = task.defer(function(value)
                    ran.deferred = value
                    task.defer(function()
                        ran.next_turn = true
                    end)
                end, 17)
                assert(#ran == 0)
                assert(task.__drain() == 1)
                assert(ran.deferred == 17 and ran.next_turn == nil)
                assert(task.__drain() == 0)
                assert(ran.next_turn == true and ran.cancelled_defer == nil)

                local delayed = task.delay(60, function()
                    ran.delayed = true
                end)
                task.cancel(delayed)
                assert(task.__drain() == 0)
                assert(ran.delayed == nil)

                local waiting = coroutine.create(function()
                    task.wait(60)
                    ran.waiting = true
                end)
                assert(coroutine.resume(waiting))
                task.cancel(waiting)
                assert(coroutine.status(waiting) == 'dead')
                assert(task.__drain() == 0)
                assert(ran.waiting == nil)

                task.synchronize()
                task.desynchronize()
            "#,
        )
        .exec()
        .unwrap();
    }
}
