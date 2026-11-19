//! Renderer-agnostic draw list.
//!
//! Both `Drawing` objects and script-created GUI instances are flattened into
//! `DrawCommand`s every frame. The GPU backend only knows about these commands,
//! which keeps wgpu code out of the Luau bindings.

use crate::math::{Color, Corners, Rect};

#[derive(Clone, Debug)]
pub struct TextRun {
    pub text: String,
    pub position: (f32, f32),
    pub size: f32,
    pub color: Color,
    pub align: TextAlign,
    /// Optional clip rectangle, in physical pixels.
    pub clip: Option<Rect>,
    /// Name of the font requested by the script. The renderer currently maps
    /// every family onto the bundled Source Sans 3 atlas, but the property is
    /// part of the text pipeline instead of being silently dropped in `misc`
    /// storage.
    pub font: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextAlign {
    Left,
    Center,
    Right,
}

#[derive(Clone, Debug)]
pub enum DrawCommand {
    /// Axis-aligned, optionally rounded rectangle.
    Rect {
        rect: Rect,
        color: Color,
        corners: Corners,
        /// Width in pixels; `0.0` means filled.
        stroke: f32,
    },
    /// Polyline through the given points.
    Line {
        points: Vec<(f32, f32)>,
        color: Color,
        thickness: f32,
    },
    /// Filled or outlined circle.
    Circle {
        center: (f32, f32),
        radius: f32,
        color: Color,
        stroke: f32,
    },
    /// Filled or outlined convex polygon (triangles, quads, custom polys).
    Polygon {
        points: Vec<(f32, f32)>,
        color: Color,
        stroke: f32,
    },
    /// A decoded image blitted into a rectangle.
    Image {
        /// Filesystem path to decode (resolved from `rbxasset://` by the GUI
        /// layer). The GPU keeps a packed atlas keyed by this path.
        source: std::path::PathBuf,
        rect: Rect,
        color: Color,
        corners: Corners,
        clip: Option<Rect>,
    },
    /// Bitmap text.
    Text(TextRun),
    /// Pushes a clip rectangle for everything drawn after it.
    PushClip(Rect),
    /// Pops the most recent clip rectangle.
    PopClip,
}

/// Accumulates draw commands in paint order.
#[derive(Default)]
pub struct DrawList {
    commands: Vec<DrawCommand>,
}

impl DrawList {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn clear(&mut self) {
        self.commands.clear();
    }

    pub fn commands(&self) -> &[DrawCommand] {
        &self.commands
    }

    pub fn len(&self) -> usize {
        self.commands.len()
    }

    pub fn is_empty(&self) -> bool {
        self.commands.is_empty()
    }

    pub fn push(&mut self, command: DrawCommand) {
        // Skip fully transparent work early: it costs GPU time and can hide bugs
        // where alpha was computed as zero by mistake.
        if let Some(color) = command_color(&command) {
            if color.a <= 0.001 {
                return;
            }
        }

        self.commands.push(command);
    }

    pub fn push_clip(&mut self, rect: Rect) {
        self.commands.push(DrawCommand::PushClip(rect));
    }

    pub fn pop_clip(&mut self) {
        self.commands.push(DrawCommand::PopClip);
    }

    pub fn rect(&mut self, rect: Rect, color: Color) {
        self.push(DrawCommand::Rect {
            rect,
            color,
            corners: Corners::default(),
            stroke: 0.0,
        });
    }

    pub fn rounded_rect(&mut self, rect: Rect, corners: Corners, color: Color) {
        self.push(DrawCommand::Rect {
            rect,
            color,
            corners,
            stroke: 0.0,
        });
    }

    pub fn rect_outline(&mut self, rect: Rect, color: Color, thickness: f32) {
        self.push(DrawCommand::Rect {
            rect,
            color,
            corners: Corners::default(),
            stroke: thickness.max(1.0),
        });
    }

    pub fn text(&mut self, run: TextRun) {
        if run.text.is_empty() {
            return;
        }

        self.push(DrawCommand::Text(run));
    }
}

fn command_color(command: &DrawCommand) -> Option<Color> {
    match command {
        DrawCommand::Rect { color, .. }
        | DrawCommand::Line { color, .. }
        | DrawCommand::Circle { color, .. }
        | DrawCommand::Polygon { color, .. }
        | DrawCommand::Image { color, .. } => Some(*color),
        DrawCommand::Text(run) => Some(run.color),
        DrawCommand::PushClip(_) | DrawCommand::PopClip => None,
    }
}
