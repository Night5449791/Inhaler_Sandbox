//! Minimal `Instance` scene graph for script-created GUIs.
//!
//! This is deliberately *not* a Roblox emulator. It implements the subset that
//! GUI scripts actually touch: a parent/child tree, typed properties, and the
//! handful of Ui* layout objects. Rendering reads the tree every frame.
//!
//! Nodes are stored in a slab and referenced by `InstanceId`, so Rust can hold
//! references without `Rc<RefCell<...>>` cycles.

use std::collections::HashMap;

use crate::math::{Color, Corners, Rect, Vec2};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct InstanceId(pub u32);

/// Classes the host understands. Unknown classes are still creatable, but they
/// do not render — mirroring Roblox, where e.g. a `Folder` has no visuals.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Class {
    // Containers
    Folder,
    ScreenGui,
    Frame,
    ScrollingFrame,
    // Text
    TextLabel,
    TextButton,
    TextBox,
    // Images
    ImageLabel,
    ImageButton,
    // Effects / layout
    UICorner,
    UIPadding,
    UIListLayout,
    UIGridLayout,
    UIStroke,
    UIGradient,
    UIAspectRatioConstraint,
    UISizeConstraint,
    UITextSizeConstraint,
    UIScale,
    // Misc that scripts create but that do not render here
    LocalScript,
    Script,
    BindableEvent,
    RemoteEvent,
    Unknown,
}

impl Class {
    pub fn parse(name: &str) -> Self {
        match name {
            "Folder" => Class::Folder,
            "ScreenGui" => Class::ScreenGui,
            "Frame" => Class::Frame,
            "ScrollingFrame" => Class::ScrollingFrame,
            "TextLabel" => Class::TextLabel,
            "TextButton" => Class::TextButton,
            "TextBox" => Class::TextBox,
            "ImageLabel" => Class::ImageLabel,
            "ImageButton" => Class::ImageButton,
            "UICorner" => Class::UICorner,
            "UIPadding" => Class::UIPadding,
            "UIListLayout" => Class::UIListLayout,
            "UIGridLayout" => Class::UIGridLayout,
            "UIStroke" => Class::UIStroke,
            "UIGradient" => Class::UIGradient,
            "UIAspectRatioConstraint" => Class::UIAspectRatioConstraint,
            "UISizeConstraint" => Class::UISizeConstraint,
            "UITextSizeConstraint" => Class::UITextSizeConstraint,
            "UIScale" => Class::UIScale,
            "LocalScript" => Class::LocalScript,
            "Script" => Class::Script,
            "BindableEvent" => Class::BindableEvent,
            "RemoteEvent" => Class::RemoteEvent,
            _ => Class::Unknown,
        }
    }

    pub fn name(&self) -> &'static str {
        match self {
            Class::Folder => "Folder",
            Class::ScreenGui => "ScreenGui",
            Class::Frame => "Frame",
            Class::ScrollingFrame => "ScrollingFrame",
            Class::TextLabel => "TextLabel",
            Class::TextButton => "TextButton",
            Class::TextBox => "TextBox",
            Class::ImageLabel => "ImageLabel",
            Class::ImageButton => "ImageButton",
            Class::UICorner => "UICorner",
            Class::UIPadding => "UIPadding",
            Class::UIListLayout => "UIListLayout",
            Class::UIGridLayout => "UIGridLayout",
            Class::UIStroke => "UIStroke",
            Class::UIGradient => "UIGradient",
            Class::UIAspectRatioConstraint => "UIAspectRatioConstraint",
            Class::UISizeConstraint => "UISizeConstraint",
            Class::UITextSizeConstraint => "UITextSizeConstraint",
            Class::UIScale => "UIScale",
            Class::LocalScript => "LocalScript",
            Class::Script => "Script",
            Class::BindableEvent => "BindableEvent",
            Class::RemoteEvent => "RemoteEvent",
            Class::Unknown => "Instance",
        }
    }

    pub fn is_gui_object(&self) -> bool {
        matches!(
            self,
            Class::Frame
                | Class::ScrollingFrame
                | Class::TextLabel
                | Class::TextButton
                | Class::TextBox
                | Class::ImageLabel
                | Class::ImageButton
        )
    }

    /// Whether `IsA(class)` should return true.
    ///
    /// Roblox class names form a small hierarchy, and scripts branch on the
    /// abstract names (`GuiObject`, `GuiBase2d`, `Instance`, `TextButton`, …).
    /// Matching only the concrete name silently skipped IY's
    /// `if v:IsA("GuiObject")` refresh loop.
    pub fn is_a(&self, class: &str) -> bool {
        if self.name() == class {
            return true;
        }

        match class {
            "Instance" => true,
            "GuiObject" => self.is_gui_object(),
            "GuiBase2d" | "GuiBase" => self.is_gui_object(),
            "LayerCollector" | "ScreenGui" => matches!(self, Class::ScreenGui),
            "GuiButton" => matches!(self, Class::TextButton | Class::ImageButton),
            "GuiLabel" => matches!(self, Class::TextLabel | Class::ImageLabel),
            "UIComponent" | "UIBase" => matches!(
                self,
                Class::UICorner
                    | Class::UIPadding
                    | Class::UIListLayout
                    | Class::UIGridLayout
                    | Class::UIStroke
                    | Class::UIGradient
                    | Class::UIAspectRatioConstraint
                    | Class::UISizeConstraint
                    | Class::UITextSizeConstraint
                    | Class::UIScale
            ),
            _ => false,
        }
    }

    pub fn has_text(&self) -> bool {
        matches!(self, Class::TextLabel | Class::TextButton | Class::TextBox)
    }

    pub fn has_image(&self) -> bool {
        matches!(self, Class::ImageLabel | Class::ImageButton)
    }

    pub fn is_button(&self) -> bool {
        matches!(self, Class::TextButton | Class::ImageButton)
    }
}

/// Where a GUI element gets its size from.
#[derive(Clone, Copy, Debug, Default)]
pub struct UDim2 {
    pub x_scale: f32,
    pub x_offset: f32,
    pub y_scale: f32,
    pub y_offset: f32,
}

impl UDim2 {
    pub fn from_offset(x: f32, y: f32) -> Self {
        Self {
            x_scale: 0.0,
            x_offset: x,
            y_scale: 0.0,
            y_offset: y,
        }
    }

    pub fn from_scale(x: f32, y: f32) -> Self {
        Self {
            x_scale: x,
            x_offset: 0.0,
            y_scale: y,
            y_offset: 0.0,
        }
    }

    pub fn resolve(&self, parent: Rect) -> Vec2 {
        Vec2::new(
            parent.width * self.x_scale + self.x_offset,
            parent.height * self.y_scale + self.y_offset,
        )
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Visibility {
    #[default]
    Visible,
    Hidden,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TextXAlignment {
    #[default]
    Left,
    Center,
    Right,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum TextYAlignment {
    Top,
    #[default]
    Center,
    Bottom,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum FillDirection {
    #[default]
    Vertical,
    Horizontal,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SortOrder {
    #[default]
    Name,
    LayoutOrder,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum AutomaticSize {
    #[default]
    None,
    X,
    Y,
    XY,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ScaleType {
    #[default]
    Stretch,
    Slice,
    Tile,
    Fit,
}

/// Visual + layout properties shared by every GUI object.
#[derive(Clone, Debug)]
pub struct GuiProps {
    pub size: UDim2,
    pub position: UDim2,
    pub anchor: Vec2,
    pub background_color: Color,
    pub background_transparency: f32,
    pub border_size: f32,
    pub border_color: Color,
    pub visible: bool,
    pub enabled: bool,
    /// `Frame.Draggable`: the frame follows the cursor while the left button is
    /// held.
    pub draggable: bool,
    pub z_index: i32,
    pub clip_descendants: bool,

    // Text
    pub text: String,
    pub text_color: Color,
    pub text_size: f32,
    pub font: String,
    pub text_transparency: f32,
    pub text_x_alignment: TextXAlignment,
    pub text_y_alignment: TextYAlignment,
    pub text_wrapped: bool,

    // Images
    pub image: String,
    pub image_color: Color,
    pub image_transparency: f32,
    pub scale_type: ScaleType,

    // ScrollingFrame
    pub canvas_size: UDim2,
    /// Current scroll offset; children are shifted up/left by this amount.
    pub canvas_position: UDim2,
    pub scroll_bar_thickness: f32,
    pub scroll_bar_color: Color,
    pub scroll_bar_transparency: f32,

    // UICorner
    pub corner_radius: UDim2,

    // UIPadding
    pub padding: (f32, f32, f32, f32),

    // UIListLayout
    pub list_padding: f32,
    pub list_direction: FillDirection,
    pub list_horizontal_alignment: TextXAlignment,
    pub list_vertical_alignment: TextYAlignment,
    pub list_sort_order: SortOrder,
    pub layout_order: i32,
    pub grid_cell_size: UDim2,
    pub grid_cell_padding: UDim2,
    pub grid_fill_direction: FillDirection,
    pub grid_max_cells: i32,
    pub automatic_size: AutomaticSize,
    pub aspect_ratio: f32,
    pub constraint_min_size: Vec2,
    pub constraint_max_size: Vec2,
    pub text_min_size: f32,
    pub text_max_size: f32,

    // UIStroke
    pub stroke_thickness: f32,
    pub stroke_color: Color,
    pub stroke_transparency: f32,
    pub stroke_contextual: bool,
    pub gradient_colors: Vec<Color>,
    pub gradient_rotation: f32,
    pub gradient_offset: Vec2,
    pub gradient_transparency: f32,
    pub cursor_position: i32,
    pub selection_start: i32,
    pub text_stroke_color: Color,
    pub text_stroke_transparency: f32,

    // UIScale
    pub scale: f32,
}

impl Default for GuiProps {
    fn default() -> Self {
        Self {
            size: UDim2::from_offset(100.0, 100.0),
            position: UDim2::from_offset(0.0, 0.0),
            anchor: Vec2::ZERO,
            background_color: Color::from_rgb(163, 162, 165),
            background_transparency: 0.0,
            border_size: 0.0,
            border_color: Color::from_rgb(27, 42, 53),
            visible: true,
            enabled: true,
            draggable: false,
            z_index: 1,
            clip_descendants: false,
            text: String::new(),
            text_color: Color::from_rgb(27, 42, 53),
            text_size: 14.0,
            font: "SourceSans".to_string(),
            text_transparency: 0.0,
            text_x_alignment: TextXAlignment::Center,
            text_y_alignment: TextYAlignment::Center,
            text_wrapped: false,
            image: String::new(),
            image_color: Color::WHITE,
            image_transparency: 0.0,
            scale_type: ScaleType::Stretch,
            canvas_size: UDim2::from_offset(0.0, 0.0),
            canvas_position: UDim2::from_offset(0.0, 0.0),
            scroll_bar_thickness: 12.0,
            scroll_bar_color: Color::from_rgb(180, 180, 180),
            scroll_bar_transparency: 0.0,
            corner_radius: UDim2::from_offset(8.0, 8.0),
            padding: (0.0, 0.0, 0.0, 0.0),
            list_padding: 0.0,
            list_direction: FillDirection::Vertical,
            list_horizontal_alignment: TextXAlignment::Left,
            list_vertical_alignment: TextYAlignment::Top,
            list_sort_order: SortOrder::Name,
            layout_order: 0,
            grid_cell_size: UDim2::from_offset(100.0, 100.0),
            grid_cell_padding: UDim2::from_offset(0.0, 0.0),
            grid_fill_direction: FillDirection::Horizontal,
            grid_max_cells: 0,
            automatic_size: AutomaticSize::None,
            aspect_ratio: 1.0,
            constraint_min_size: Vec2::ZERO,
            constraint_max_size: Vec2::new(f32::INFINITY, f32::INFINITY),
            text_min_size: 1.0,
            text_max_size: f32::INFINITY,
            stroke_thickness: 1.0,
            stroke_color: Color::BLACK,
            stroke_transparency: 0.0,
            stroke_contextual: false,
            gradient_colors: vec![Color::WHITE, Color::WHITE],
            gradient_rotation: 0.0,
            gradient_offset: Vec2::ZERO,
            gradient_transparency: 0.0,
            cursor_position: -1,
            selection_start: -1,
            text_stroke_color: Color::BLACK,
            text_stroke_transparency: 1.0,
            scale: 1.0,
        }
    }
}

#[derive(Debug, Clone)]
pub struct Node {
    pub id: InstanceId,
    pub class: Class,
    /// Arbitrary Roblox class name for simulated services. `Class` only
    /// models the GUI subset, so services use this instead of `Class::Unknown`.
    pub class_name: Option<String>,
    pub name: String,
    pub parent: Option<InstanceId>,
    pub children: Vec<InstanceId>,
    pub props: GuiProps,
    /// Position produced by a layout object; `props.position` remains script-owned.
    pub layout: Option<UDim2>,
    /// Size produced by a grid layout; `props.size` remains script-owned.
    pub layout_size: Option<UDim2>,
    /// Catch-all for properties the renderer ignores (`ResetOnSpawn`,
    /// `BorderSizePixel`, `Active`, …). Scripts read back what they wrote.
    pub misc: std::collections::HashMap<String, crate::instance::MiscValue>,
    pub destroyed: bool,
}

/// A value stored in `Node::misc`.
#[derive(Clone, Debug, PartialEq)]
pub enum MiscValue {
    Number(f64),
    Bool(bool),
    Text(String),
    /// Any other Luau value (Enum items, Color3 userdata, tables). Kept as a
    /// registry key because these cannot be compared or cloned cheaply.
    Lua(usize),
    Nil,
}

#[derive(Clone)]
pub struct Tree {
    nodes: HashMap<InstanceId, Node>,
    next_id: u32,
    pub root: InstanceId,
}

impl Tree {
    pub fn new() -> Self {
        let root_id = InstanceId(0);
        let mut nodes = HashMap::new();

        nodes.insert(
            root_id,
            Node {
                id: root_id,
                class: Class::ScreenGui,
                class_name: None,
                name: "Game".to_string(),
                parent: None,
                children: Vec::new(),
                props: GuiProps {
                    size: UDim2::from_scale(1.0, 1.0),
                    background_transparency: 1.0,
                    visible: true,
                    ..GuiProps::default()
                },
                layout: None,
                layout_size: None,
                misc: std::collections::HashMap::new(),
                destroyed: false,
            },
        );

        Self {
            nodes,
            next_id: 1,
            root: root_id,
        }
    }

    pub fn create(&mut self, class: Class, name: Option<String>) -> InstanceId {
        let id = InstanceId(self.next_id);
        self.next_id += 1;

        let node_name = name.unwrap_or_else(|| class.name().to_string());

        let mut props = GuiProps::default();

        // Roblox's ScrollingFrame always clips its canvas to the frame bounds;
        // `ClipDescendants` is implicit there. Without this, an off-screen
        // scroll canvas paints over the whole viewport (Infinite Yield's
        // Reference window bleeds its 1313px canvas across the screen).
        if class == Class::ScrollingFrame {
            props.clip_descendants = true;
        }

        self.nodes.insert(
            id,
            Node {
                id,
                class,
                class_name: None,
                name: node_name,
                parent: None,
                children: Vec::new(),
                props,
                layout: None,
                layout_size: None,
                misc: std::collections::HashMap::new(),
                destroyed: false,
            },
        );

        id
    }

    pub fn get(&self, id: InstanceId) -> Option<&Node> {
        self.nodes.get(&id)
    }

    pub fn get_mut(&mut self, id: InstanceId) -> Option<&mut Node> {
        self.nodes.get_mut(&id)
    }

    pub fn contains(&self, id: InstanceId) -> bool {
        self.nodes.contains_key(&id)
    }

    /// Reparents `child` under `parent`, keeping child order stable.
    pub fn set_parent(&mut self, child: InstanceId, parent: Option<InstanceId>) {
        if child == self.root || !self.contains(child) {
            return;
        }

        if let Some(next_parent) = parent {
            if !self.contains(next_parent) || self.is_ancestor_of(child, next_parent) {
                return;
            }
        }

        let old_parent = self.get(child).and_then(|node| node.parent);

        if let Some(old) = old_parent {
            if let Some(node) = self.get_mut(old) {
                node.children.retain(|existing| *existing != child);
            }
        }

        if let Some(node) = self.get_mut(child) {
            node.parent = parent;
        }

        if let Some(new_parent) = parent {
            if let Some(node) = self.get_mut(new_parent) {
                node.children.push(child);
            }
        }
    }

    pub fn is_ancestor_of(&self, candidate: InstanceId, node: InstanceId) -> bool {
        let mut current = Some(node);

        while let Some(id) = current {
            if id == candidate {
                return true;
            }

            current = self.get(id).and_then(|entry| entry.parent);
        }

        false
    }

    /// Removes a subtree, returning every destroyed id.
    pub fn destroy(&mut self, id: InstanceId) -> Vec<InstanceId> {
        if id == self.root {
            return Vec::new();
        }

        let mut collected = Vec::new();
        self.collect_subtree(id, &mut collected);

        if let Some(parent) = self.get(id).and_then(|node| node.parent) {
            if let Some(node) = self.get_mut(parent) {
                node.children.retain(|existing| *existing != id);
            }
        }

        for child in &collected {
            self.nodes.remove(child);
        }

        collected
    }

    fn collect_subtree(&self, id: InstanceId, out: &mut Vec<InstanceId>) {
        if !self.contains(id) {
            return;
        }

        out.push(id);

        if let Some(node) = self.get(id) {
            let children = node.children.clone();

            for child in children {
                self.collect_subtree(child, out);
            }
        }
    }

    /// Deep-copies a subtree and returns the new root id.
    pub fn clone_subtree(&mut self, source: InstanceId) -> Option<InstanceId> {
        let node = self.get(source)?.clone();
        let new_id = self.create(node.class, Some(node.name.clone()));

        if let Some(created) = self.get_mut(new_id) {
            created.props = node.props.clone();
            created.misc = node.misc.clone();
        }

        for child in node.children {
            if let Some(cloned) = self.clone_subtree(child) {
                self.set_parent(cloned, Some(new_id));
            }
        }

        Some(new_id)
    }

    pub fn get_full_name(&self, id: InstanceId) -> String {
        let mut parts = Vec::new();
        let mut current = Some(id);

        while let Some(node_id) = current {
            let Some(node) = self.get(node_id) else {
                break;
            };

            parts.push(node.name.clone());

            if node_id == self.root {
                break;
            }

            current = node.parent;
        }

        parts.reverse();
        parts.join(".")
    }

    pub fn find_first_child(&self, parent: InstanceId, name: &str) -> Option<InstanceId> {
        self.get(parent)?
            .children
            .iter()
            .copied()
            .find(|child| self.get(*child).is_some_and(|node| node.name == name))
    }

    pub fn find_first_class(&self, parent: InstanceId, class: Class) -> Option<InstanceId> {
        self.get(parent)?
            .children
            .iter()
            .copied()
            .find(|child| self.get(*child).is_some_and(|node| node.class == class))
    }

    pub fn find_first_which_is_a(
        &self,
        parent: InstanceId,
        class: &str,
        recursive: bool,
    ) -> Option<InstanceId> {
        let candidates = if recursive {
            self.descendants(parent)
        } else {
            self.children(parent)
        };

        candidates.into_iter().find(|candidate| {
            self.get(*candidate)
                .is_some_and(|node| node.class.is_a(class))
        })
    }

    pub fn children(&self, parent: InstanceId) -> Vec<InstanceId> {
        self.get(parent)
            .map(|node| node.children.clone())
            .unwrap_or_default()
    }

    pub fn descendants(&self, parent: InstanceId) -> Vec<InstanceId> {
        let mut out = Vec::new();
        self.collect_descendants(parent, &mut out);
        out
    }

    fn collect_descendants(&self, parent: InstanceId, out: &mut Vec<InstanceId>) {
        for child in self.children(parent) {
            out.push(child);
            self.collect_descendants(child, out);
        }
    }

    pub fn len(&self) -> usize {
        self.nodes.len()
    }

    pub fn is_empty(&self) -> bool {
        self.nodes.is_empty()
    }

    /// Finds the `UICorner` child of a GUI object, if any.
    pub fn ui_corner(&self, id: InstanceId) -> Option<Corners> {
        for child in self.children(id) {
            if let Some(node) = self.get(child) {
                if node.class == Class::UICorner {
                    let radius_x = node.props.corner_radius.x_offset;
                    let radius_y = node.props.corner_radius.y_offset;
                    let radius = radius_x.min(radius_y);

                    return Some(Corners::all(radius.max(0.0)));
                }
            }
        }

        None
    }

    /// Scrollable canvas size of a `ScrollingFrame`, in pixels.
    ///
    /// `CanvasSize` scales against the frame rect, matching Roblox; a zero
    /// canvas means "no scrolling", and a canvas smaller than the frame is
    /// clamped so the content never over-scrolls.
    pub fn canvas_size(&self, id: InstanceId, rect: crate::math::Rect) -> (f32, f32) {
        let Some(node) = self.get(id) else {
            return (rect.width, rect.height);
        };

        let canvas = node.props.canvas_size;
        let width = (canvas.x_scale * rect.width + canvas.x_offset).max(0.0);
        let height = (canvas.y_scale * rect.height + canvas.y_offset).max(0.0);

        (width.max(rect.width), height.max(rect.height))
    }

    /// Current scroll offset of a `ScrollingFrame`, clamped to the canvas.
    pub fn canvas_position(&self, id: InstanceId, canvas: (f32, f32)) -> (f32, f32) {
        let Some(node) = self.get(id) else {
            return (0.0, 0.0);
        };

        let position = node.props.canvas_position;

        (
            (position.x_scale * canvas.0 + position.x_offset).max(0.0),
            (position.y_scale * canvas.1 + position.y_offset).max(0.0),
        )
    }

    /// Moves a `ScrollingFrame` canvas by `(dx, dy)`, clamped to its bounds.
    ///
    /// Returns `true` when the offset actually changed.
    pub fn scroll_canvas(
        &mut self,
        id: InstanceId,
        rect: crate::math::Rect,
        dx: f32,
        dy: f32,
    ) -> bool {
        let canvas = self.canvas_size(id, rect);
        let (x, y) = self.canvas_position(id, canvas);

        let max_x = (canvas.0 - rect.width).max(0.0);
        let max_y = (canvas.1 - rect.height).max(0.0);

        let next_x = (x + dx).clamp(0.0, max_x);
        let next_y = (y + dy).clamp(0.0, max_y);

        if (next_x - x).abs() < 0.01 && (next_y - y).abs() < 0.01 {
            return false;
        }

        if let Some(node) = self.get_mut(id) {
            node.props.canvas_position = UDim2 {
                x_scale: 0.0,
                x_offset: next_x,
                y_scale: 0.0,
                y_offset: next_y,
            };
        }

        true
    }

    pub fn ui_padding(&self, id: InstanceId) -> (f32, f32, f32, f32) {
        for child in self.children(id) {
            if let Some(node) = self.get(child) {
                if node.class == Class::UIPadding {
                    return node.props.padding;
                }
            }
        }

        (0.0, 0.0, 0.0, 0.0)
    }

    pub fn ui_stroke(&self, id: InstanceId) -> Option<(f32, Color, bool)> {
        for child in self.children(id) {
            if let Some(node) = self.get(child) {
                if node.class == Class::UIStroke {
                    if !node.props.enabled {
                        continue;
                    }

                    let color = node
                        .props
                        .stroke_color
                        .with_alpha(1.0 - node.props.stroke_transparency);

                    return Some((
                        node.props.stroke_thickness,
                        color,
                        node.props.stroke_contextual,
                    ));
                }
            }
        }

        None
    }

    pub fn ui_gradient(&self, id: InstanceId) -> Option<(&[Color], f32, Vec2, f32)> {
        self.children(id).into_iter().find_map(|child| {
            let node = self.get(child)?;
            (node.class == Class::UIGradient && node.props.enabled).then_some((
                node.props.gradient_colors.as_slice(),
                node.props.gradient_rotation,
                node.props.gradient_offset,
                node.props.gradient_transparency,
            ))
        })
    }

    pub fn ui_list_layout(
        &self,
        id: InstanceId,
    ) -> Option<(f32, FillDirection, TextXAlignment, TextYAlignment)> {
        for child in self.children(id) {
            if let Some(node) = self.get(child) {
                if node.class == Class::UIListLayout {
                    return Some((
                        node.props.list_padding,
                        node.props.list_direction,
                        node.props.list_horizontal_alignment,
                        node.props.list_vertical_alignment,
                    ));
                }
            }
        }

        None
    }
}

impl Default for Tree {
    fn default() -> Self {
        Self::new()
    }
}
