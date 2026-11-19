//! Walks the `Instance` tree and emits draw commands.
//!
//! Layout supports the common subset: absolute/relative `Size`+`Position` with
//! `AnchorPoint`, `UIPadding`, `UIListLayout` (vertical/horizontal), `UICorner`
//! and `UIStroke`. `ScrollingFrame` clips its descendants.

use crate::fs::Workspace;
use crate::instance::{
    AutomaticSize, Class, FillDirection, InstanceId, Node, ScaleType, SortOrder, TextXAlignment,
    TextYAlignment, Tree, UDim2,
};
use crate::math::{Color, Corners, Rect};
use crate::scene::{DrawList, TextAlign, TextRun};

pub struct GuiRenderer<'a> {
    tree: &'a Tree,
    workspace: &'a Workspace,
    scale: f32,
    focused: Option<InstanceId>,
}

impl<'a> GuiRenderer<'a> {
    pub fn new(tree: &'a Tree, workspace: &'a Workspace, scale: f32) -> Self {
        Self {
            tree,
            workspace,
            scale,
            focused: None,
        }
    }

    pub fn with_focused(mut self, focused: Option<InstanceId>) -> Self {
        self.focused = focused;
        self
    }

    /// Draws the whole tree into `list`. `viewport` is in physical pixels.
    ///
    /// Call [`apply_layout`] on the tree first when `UIListLayout` is in use.
    pub fn draw(&self, list: &mut DrawList, viewport: Rect) {
        let roots = self.tree.children(self.tree.root);

        for root in roots {
            self.draw_node(list, root, viewport, viewport, None);
        }
    }

    pub fn draw_screen(&self, list: &mut DrawList, viewport: Rect, screen: InstanceId) {
        let Some(node) = self.tree.get(screen) else {
            return;
        };
        if node.class != Class::ScreenGui
            || !node.props.visible
            || !node.props.enabled
            || node.destroyed
        {
            return;
        }

        for child in self.tree.children(screen) {
            self.draw_node(list, child, viewport, viewport, Some(screen));
        }
    }

    fn draw_node(
        &self,
        list: &mut DrawList,
        id: InstanceId,
        parent: Rect,
        viewport: Rect,
        screen_root: Option<InstanceId>,
    ) {
        let Some(node) = self.tree.get(id) else {
            return;
        };

        if !node.props.visible || !node.props.enabled || node.destroyed {
            return;
        }
        if node.class == Class::ScreenGui && screen_root.is_some_and(|root| id != root) {
            return;
        }

        // Effect objects are consumed by their parent, never drawn themselves.
        if matches!(
            node.class,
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
        ) {
            return;
        }

        if !node.class.is_gui_object() {
            // Containers like Folder/ScreenGui do not paint, but children still
            // inherit the parent rect.
            for child in self.tree.children(id) {
                self.draw_node(list, child, parent, viewport, screen_root);
            }
            return;
        }

        let rect = resolve_gui_rect(self.tree, node, parent);

        let corners = self.tree.ui_corner(id).unwrap_or_default();
        let clips = node.props.clip_descendants;

        // ScrollingFrame children live on a canvas that is scrolled by
        // `CanvasPosition`: the frame stays put and the content moves under the
        // clip rectangle.
        let child_parent = if node.class == Class::ScrollingFrame {
            let canvas_size = self.tree.canvas_size(id, rect);
            let offset = self.tree.canvas_position(id, canvas_size);
            Rect::new(
                rect.x - offset.0,
                rect.y - offset.1,
                rect.width,
                rect.height,
            )
        } else {
            rect
        };
        let child_parent = inset_padding(child_parent, self.tree.ui_padding(id));

        if clips {
            list.push_clip(rect);
        }

        let stroke = self.tree.ui_stroke(id);
        let contextual_stroke = stroke
            .filter(|(_, _, contextual)| *contextual)
            .map(|(thickness, color, _)| (thickness, color));
        self.paint_element(list, id, rect, corners, contextual_stroke);

        if let Some((thickness, color, false)) = stroke {
            list.push(crate::scene::DrawCommand::Rect {
                rect,
                color,
                corners,
                stroke: thickness,
            });
        }

        for child in self.tree.children(id) {
            self.draw_node(list, child, child_parent, viewport, screen_root);
        }

        if node.class == Class::ScrollingFrame {
            self.paint_scrollbars(list, id, rect);
        }

        if self.focused == Some(id) {
            list.push(crate::scene::DrawCommand::Rect {
                rect: Rect::new(rect.x, rect.y, rect.width, rect.height),
                color: node.props.text_color.with_alpha(0.9),
                corners,
                stroke: 1.0,
            });
        }

        if clips {
            list.pop_clip();
        }
    }

    fn paint_scrollbars(&self, list: &mut DrawList, id: InstanceId, rect: Rect) {
        let Some(node) = self.tree.get(id) else {
            return;
        };
        let thickness = node
            .props
            .scroll_bar_thickness
            .max(0.0)
            .min(rect.width.min(rect.height));
        if thickness <= 0.0 {
            return;
        }
        let color = node
            .props
            .scroll_bar_color
            .with_alpha(1.0 - node.props.scroll_bar_transparency.clamp(0.0, 1.0));
        let canvas = self.tree.canvas_size(id, rect);
        let position = self.tree.canvas_position(id, canvas);
        if canvas.1 > rect.height {
            let track = (rect.height - thickness).max(0.0);
            let thumb = (rect.height * rect.height / canvas.1)
                .max(thickness)
                .min(rect.height);
            let max_scroll = (canvas.1 - rect.height).max(1.0);
            let y = rect.y + (track - thumb).max(0.0) * (position.1 / max_scroll);
            list.push(crate::scene::DrawCommand::Rect {
                rect: Rect::new(rect.right() - thickness, y, thickness, thumb),
                color,
                corners: Corners::default(),
                stroke: 0.0,
            });
        }
        if canvas.0 > rect.width {
            let track = (rect.width - thickness).max(0.0);
            let thumb = (rect.width * rect.width / canvas.0)
                .max(thickness)
                .min(rect.width);
            let max_scroll = (canvas.0 - rect.width).max(1.0);
            let x = rect.x + (track - thumb).max(0.0) * (position.0 / max_scroll);
            list.push(crate::scene::DrawCommand::Rect {
                rect: Rect::new(x, rect.bottom() - thickness, thumb, thickness),
                color,
                corners: Corners::default(),
                stroke: 0.0,
            });
        }
    }

    fn paint_element(
        &self,
        list: &mut DrawList,
        id: InstanceId,
        rect: Rect,
        corners: Corners,
        contextual_stroke: Option<(f32, Color)>,
    ) {
        let Some(node) = self.tree.get(id) else {
            return;
        };

        let props = &node.props;

        // Background
        if props.background_transparency < 1.0 {
            let color = props
                .background_color
                .with_alpha(1.0 - props.background_transparency);

            if let Some((colors, rotation, offset, transparency)) = self.tree.ui_gradient(id) {
                paint_gradient(list, rect, colors, rotation, offset, transparency, color.a);
            } else {
                list.push(crate::scene::DrawCommand::Rect {
                    rect,
                    color,
                    corners,
                    stroke: 0.0,
                });
            }
        }

        // Border
        if props.border_size > 0.0 {
            let color = props
                .border_color
                .with_alpha((1.0 - props.background_transparency).max(0.5));

            list.push(crate::scene::DrawCommand::Rect {
                rect,
                color,
                corners,
                stroke: props.border_size,
            });
        }

        // Image
        if node.class.has_image() && !props.image.is_empty() {
            let color = props.image_color.with_alpha(1.0 - props.image_transparency);

            if let Some(source) = self.workspace.resolve_asset(&props.image) {
                let dimensions = image::image_dimensions(&source).ok();
                match props.scale_type {
                    ScaleType::Fit => {
                        if let Some((width, height)) = dimensions {
                            let ratio =
                                (rect.width / width as f32).min(rect.height / height as f32);
                            let fitted = Rect::new(
                                rect.x + (rect.width - width as f32 * ratio) / 2.0,
                                rect.y + (rect.height - height as f32 * ratio) / 2.0,
                                width as f32 * ratio,
                                height as f32 * ratio,
                            );
                            push_image(list, source, fitted, color, corners, rect);
                        }
                    }
                    ScaleType::Tile => {
                        if let Some((width, height)) = dimensions.filter(|(w, h)| *w > 0 && *h > 0)
                        {
                            let mut y = rect.y;
                            let mut count = 0;
                            while y < rect.bottom() && count < 4096 {
                                let mut x = rect.x;
                                while x < rect.right() && count < 4096 {
                                    push_image(
                                        list,
                                        source.clone(),
                                        Rect::new(x, y, width as f32, height as f32),
                                        color,
                                        corners,
                                        rect,
                                    );
                                    x += width as f32;
                                    count += 1;
                                }
                                y += height as f32;
                            }
                        }
                    }
                    ScaleType::Stretch | ScaleType::Slice => {
                        push_image(list, source, rect, color, corners, rect);
                    }
                }
            }
        }

        let focused_textbox = node.class == Class::TextBox && self.focused == Some(id);
        if focused_textbox {
            let size = props.text_size * self.scale;
            let lines = if props.text_wrapped && rect.width > 0.0 {
                wrap_text(&props.text, rect.width, size, Some(&props.font))
            } else {
                props.text.split('\n').map(str::to_string).collect()
            };
            let line_height = size * 1.15;
            let top = match props.text_y_alignment {
                TextYAlignment::Top => rect.y,
                TextYAlignment::Center => {
                    rect.y + (rect.height - line_height * lines.len() as f32) / 2.0
                }
                TextYAlignment::Bottom => rect.bottom() - line_height * lines.len() as f32,
            };
            let anchor_x = match props.text_x_alignment {
                TextXAlignment::Left => rect.x,
                TextXAlignment::Center => rect.x + rect.width / 2.0,
                TextXAlignment::Right => rect.right(),
            };
            let cursor = if props.cursor_position < 1 {
                props.text.chars().count() as i32 + 1
            } else {
                props.cursor_position
            };
            let cursor_index = (cursor - 1).max(0) as usize;
            let start = props.selection_start;
            if start >= 1 && start != cursor {
                let selection_index = (start - 1).max(0) as usize;
                let low = selection_index.min(cursor_index);
                let high = selection_index.max(cursor_index);
                let before = props.text.chars().take(low).collect::<String>();
                let selected = props
                    .text
                    .chars()
                    .skip(low)
                    .take(high.saturating_sub(low))
                    .collect::<String>();
                if !selected.contains('\n') {
                    let line_index = before.matches('\n').count();
                    let line = before.rsplit('\n').next().unwrap_or("");
                    let line_text = lines.get(line_index).map(String::as_str).unwrap_or("");
                    let line_width =
                        crate::text::measure_text_width(line_text, size, Some(&props.font));
                    let left = match props.text_x_alignment {
                        TextXAlignment::Left => anchor_x,
                        TextXAlignment::Center => anchor_x - line_width / 2.0,
                        TextXAlignment::Right => anchor_x - line_width,
                    };
                    let x = left + crate::text::measure_text_width(line, size, Some(&props.font));
                    let width = crate::text::measure_text_width(&selected, size, Some(&props.font));
                    list.push(crate::scene::DrawCommand::Rect {
                        rect: Rect::new(
                            x,
                            top + line_index as f32 * line_height,
                            width,
                            line_height,
                        ),
                        color: Color::from_rgb(50, 120, 220).with_alpha(0.45),
                        corners: Corners::default(),
                        stroke: 0.0,
                    });
                }
            }
        }

        // Text
        if node.class.has_text() && !props.text.is_empty() {
            let color = props.text_color.with_alpha(1.0 - props.text_transparency);
            let size = props.text_size * self.scale;
            let lines = if props.text_wrapped && rect.width > 0.0 {
                wrap_text(&props.text, rect.width, size, Some(&props.font))
            } else {
                props
                    .text
                    .split('\n')
                    .map(str::to_string)
                    .collect::<Vec<_>>()
            };
            let line_height = size * 1.15;
            let total_height = line_height * lines.len() as f32;

            let top = match props.text_y_alignment {
                TextYAlignment::Top => rect.y,
                TextYAlignment::Center => rect.y + (rect.height - total_height) / 2.0,
                TextYAlignment::Bottom => rect.bottom() - total_height,
            };

            let (anchor_x, align) = match props.text_x_alignment {
                TextXAlignment::Left => (rect.x, TextAlign::Left),
                TextXAlignment::Center => (rect.x + rect.width / 2.0, TextAlign::Center),
                TextXAlignment::Right => (rect.right(), TextAlign::Right),
            };

            let stroke = node
                .props
                .text_stroke_color
                .with_alpha(1.0 - node.props.text_stroke_transparency);
            let stroke_visible = stroke.a > 0.001;
            let stroke_radius = size / 14.0;
            let contextual = contextual_stroke
                .filter(|_| node.class.has_text())
                .map(|(thickness, color)| (thickness.max(1.0), color));

            for (index, line) in lines.iter().enumerate() {
                let line_pos = (anchor_x, top + index as f32 * line_height);

                let text_stroke = contextual.unwrap_or((stroke_radius, stroke));
                if contextual.is_some() || stroke_visible {
                    for (dx, dy) in [
                        (-1.0, 0.0),
                        (1.0, 0.0),
                        (0.0, -1.0),
                        (0.0, 1.0),
                        (-1.0, -1.0),
                        (1.0, 1.0),
                        (-1.0, 1.0),
                        (1.0, -1.0),
                    ] {
                        list.text(TextRun {
                            text: (*line).to_string(),
                            position: (
                                line_pos.0 + dx * text_stroke.0,
                                line_pos.1 + dy * text_stroke.0,
                            ),
                            size,
                            color: text_stroke.1,
                            align,
                            clip: Some(rect),
                            font: Some(props.font.clone()),
                        });
                    }
                }

                list.text(TextRun {
                    text: (*line).to_string(),
                    position: line_pos,
                    size,
                    color,
                    align,
                    clip: Some(rect),
                    font: Some(props.font.clone()),
                });
            }
        }

        if focused_textbox {
            let size = props.text_size * self.scale;
            let lines = if props.text_wrapped && rect.width > 0.0 {
                wrap_text(&props.text, rect.width, size, Some(&props.font))
            } else {
                props.text.split('\n').map(str::to_string).collect()
            };
            let line_height = size * 1.15;
            let top = match props.text_y_alignment {
                TextYAlignment::Top => rect.y,
                TextYAlignment::Center => {
                    rect.y + (rect.height - line_height * lines.len() as f32) / 2.0
                }
                TextYAlignment::Bottom => rect.bottom() - line_height * lines.len() as f32,
            };
            let cursor = if props.cursor_position < 1 {
                props.text.chars().count() as i32 + 1
            } else {
                props.cursor_position
            };
            let prefix = props
                .text
                .chars()
                .take((cursor - 1).max(0) as usize)
                .collect::<String>();
            let line_index = prefix.matches('\n').count();
            let prefix = prefix.rsplit('\n').next().unwrap_or("");
            let line = lines.get(line_index).map(String::as_str).unwrap_or("");
            let line_width = crate::text::measure_text_width(line, size, Some(&props.font));
            let anchor_x = match props.text_x_alignment {
                TextXAlignment::Left => rect.x,
                TextXAlignment::Center => rect.x + rect.width / 2.0,
                TextXAlignment::Right => rect.right(),
            };
            let left = match props.text_x_alignment {
                TextXAlignment::Left => anchor_x,
                TextXAlignment::Center => anchor_x - line_width / 2.0,
                TextXAlignment::Right => anchor_x - line_width,
            };
            let prefix_width = crate::text::measure_text_width(prefix, size, Some(&props.font));
            list.push(crate::scene::DrawCommand::Rect {
                rect: Rect::new(
                    left + prefix_width,
                    top + line_index as f32 * line_height + 1.0,
                    1.0,
                    size,
                ),
                color: props.text_color.with_alpha(1.0),
                corners: Corners::default(),
                stroke: 0.0,
            });
        }
    }
}

fn push_image(
    list: &mut DrawList,
    source: std::path::PathBuf,
    rect: Rect,
    color: Color,
    corners: Corners,
    clip: Rect,
) {
    list.push(crate::scene::DrawCommand::Image {
        source,
        rect,
        color,
        corners,
        clip: Some(clip),
    });
}

fn paint_gradient(
    list: &mut DrawList,
    rect: Rect,
    colors: &[Color],
    rotation: f32,
    offset: crate::math::Vec2,
    transparency: f32,
    base_alpha: f32,
) {
    let colors = if colors.is_empty() {
        &[Color::WHITE, Color::WHITE][..]
    } else {
        colors
    };
    let steps = 48;
    let angle = rotation.to_radians();
    let (dx, dy) = (angle.cos(), angle.sin());
    let horizontal = dy.abs() < 0.25;
    let vertical = dx.abs() < 0.25;
    let (columns, rows) = if horizontal {
        (steps, 1)
    } else if vertical {
        (1, steps)
    } else {
        (steps, steps)
    };
    let gradient_offset = offset.x * dx + offset.y * dy;
    let sample = |t: f32| {
        let t = (t + gradient_offset).clamp(0.0, 1.0);
        let scaled = t * (colors.len() - 1) as f32;
        let index = (scaled.floor() as usize).min(colors.len() - 1);
        let next = (index + 1).min(colors.len() - 1);
        let alpha = scaled - index as f32;
        let a = colors[index];
        let b = colors[next];
        Color::new(
            a.r + (b.r - a.r) * alpha,
            a.g + (b.g - a.g) * alpha,
            a.b + (b.b - a.b) * alpha,
            base_alpha * (1.0 - transparency.clamp(0.0, 1.0)),
        )
    };
    for row in 0..rows {
        for column in 0..columns {
            let u = (column as f32 + 0.5) / columns as f32;
            let v = (row as f32 + 0.5) / rows as f32;
            let t = ((u - 0.5) * dx + (v - 0.5) * dy + 0.5).clamp(0.0, 1.0);
            list.push(crate::scene::DrawCommand::Rect {
                rect: Rect::new(
                    rect.x + rect.width * column as f32 / columns as f32,
                    rect.y + rect.height * row as f32 / rows as f32,
                    rect.width / columns as f32 + 0.5,
                    rect.height / rows as f32 + 0.5,
                ),
                color: sample(t),
                corners: Corners::default(),
                stroke: 0.0,
            });
        }
    }
}

fn wrap_text(text: &str, max_width: f32, size: f32, font: Option<&str>) -> Vec<String> {
    if max_width <= 0.0 || text.is_empty() {
        return text.split('\n').map(str::to_string).collect();
    }

    let mut lines = Vec::new();

    for paragraph in text.split('\n') {
        if paragraph.trim().is_empty() {
            lines.push(String::new());
            continue;
        }

        let mut current = String::new();

        for word in paragraph.split_whitespace() {
            let candidate = if current.is_empty() {
                word.to_string()
            } else {
                format!("{} {}", current, word)
            };

            if !current.is_empty()
                && crate::text::measure_text_width(&candidate, size, font) > max_width
            {
                lines.push(std::mem::take(&mut current));
            }

            if crate::text::measure_text_width(word, size, font) > max_width {
                let mut chunk = String::new();
                for character in word.chars() {
                    let mut candidate = chunk.clone();
                    candidate.push(character);

                    if !chunk.is_empty()
                        && crate::text::measure_text_width(&candidate, size, font) > max_width
                    {
                        lines.push(std::mem::take(&mut chunk));
                    }

                    chunk.push(character);
                }

                current = chunk;
            } else if current.is_empty() {
                current = word.to_string();
            } else {
                current.push(' ');
                current.push_str(word);
            }
        }

        if !current.is_empty() {
            lines.push(current);
        }
    }

    if lines.is_empty() {
        lines.push(text.to_string());
    }

    lines
}

#[cfg(test)]
mod tests {
    use super::{
        absolute_rect, apply_layout, apply_layout_with_viewport, hit_test, hit_test_screen,
        pick_at_screen, text_bounds, text_fits, wrap_text, GuiRenderer,
    };
    use crate::fs::Workspace;
    use crate::instance::{
        AutomaticSize, Class, FillDirection, SortOrder, TextXAlignment, Tree, UDim2,
    };
    use crate::math::Rect;
    use crate::scene::{DrawCommand, DrawList};

    #[test]
    fn wrapping_uses_real_glyph_widths_and_breaks_long_words() {
        let narrow_width = crate::text::measure_text_width("iiiiiiiiii", 14.0, Some("SourceSans"));
        let narrow = wrap_text("iiiiiiiiii", narrow_width, 14.0, Some("SourceSans"));
        let wide = wrap_text("WWWWWWWWWW", narrow_width, 14.0, Some("SourceSans"));

        assert_eq!(narrow, vec!["iiiiiiiiii"]);
        assert!(wide.len() > 1);
        assert!(wide.iter().all(|line| {
            crate::text::measure_text_width(line, 14.0, Some("SourceSans")) <= narrow_width
        }));
    }

    #[test]
    fn contextual_stroke_outlines_text_instead_of_the_object_border() {
        let mut tree = Tree::new();
        let label = tree.create(Class::TextLabel, None);
        let stroke = tree.create(Class::UIStroke, None);
        tree.set_parent(label, Some(tree.root));
        tree.set_parent(stroke, Some(label));
        {
            let node = tree.get_mut(label).unwrap();
            node.props.text = "A".to_string();
            node.props.background_transparency = 1.0;
        }
        let stroke_color = crate::math::Color::from_rgb(10, 220, 80);
        {
            let props = &mut tree.get_mut(stroke).unwrap().props;
            props.stroke_color = stroke_color;
            props.stroke_contextual = true;
        }

        let workspace = Workspace::new(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("workspace"),
        )
        .unwrap();
        let mut list = DrawList::new();
        GuiRenderer::new(&tree, &workspace, 1.0)
            .draw(&mut list, Rect::new(0.0, 0.0, 1280.0, 720.0));

        assert!(list.commands().iter().any(|command| {
            matches!(command, DrawCommand::Text(run) if run.color == stroke_color)
        }));
        assert!(!list.commands().iter().any(|command| {
            matches!(command, DrawCommand::Rect { stroke, .. } if *stroke > 0.0)
        }));
    }

    #[test]
    fn screen_gui_renderer_and_hit_testing_are_isolated_per_screen() {
        let mut tree = Tree::new();
        let core_gui = tree.create(Class::Folder, Some("CoreGui".to_string()));
        tree.set_parent(core_gui, Some(tree.root));
        let red_screen = tree.create(Class::ScreenGui, Some("RedScreen".to_string()));
        let blue_screen = tree.create(Class::ScreenGui, Some("BlueScreen".to_string()));
        tree.set_parent(red_screen, Some(core_gui));
        tree.set_parent(blue_screen, Some(core_gui));

        let red_button = tree.create(Class::TextButton, None);
        let blue_button = tree.create(Class::TextButton, None);
        tree.set_parent(red_button, Some(red_screen));
        tree.set_parent(blue_button, Some(blue_screen));
        for (button, color) in [
            (red_button, crate::math::Color::from_rgb(240, 40, 40)),
            (blue_button, crate::math::Color::from_rgb(40, 110, 240)),
        ] {
            let props = &mut tree.get_mut(button).unwrap().props;
            props.size = UDim2::from_offset(40.0, 40.0);
            props.background_color = color;
            props.background_transparency = 0.0;
        }

        let workspace = Workspace::new(
            std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("workspace"),
        )
        .unwrap();
        let viewport = Rect::new(0.0, 0.0, 1280.0, 720.0);
        let mut red_list = DrawList::new();
        GuiRenderer::new(&tree, &workspace, 1.0).draw_screen(&mut red_list, viewport, red_screen);

        assert!(red_list.commands().iter().any(|command| {
            matches!(command, DrawCommand::Rect { color, .. } if *color == crate::math::Color::from_rgb(240, 40, 40))
        }));
        assert!(!red_list.commands().iter().any(|command| {
            matches!(command, DrawCommand::Rect { color, .. } if *color == crate::math::Color::from_rgb(40, 110, 240))
        }));
        assert_eq!(
            pick_at_screen(&tree, viewport, (10.0, 10.0), red_screen),
            Some(red_button)
        );
        assert_eq!(
            pick_at_screen(&tree, viewport, (10.0, 10.0), blue_screen),
            Some(blue_button)
        );
        assert_eq!(
            hit_test_screen(&tree, viewport, (10.0, 10.0), red_screen),
            Some(red_button)
        );
        assert_eq!(
            hit_test_screen(&tree, viewport, (10.0, 10.0), blue_screen),
            Some(blue_button)
        );
    }

    #[test]
    fn list_layout_keeps_script_position_and_drives_rendering_and_hits() {
        let mut tree = Tree::new();
        let frame = tree.create(Class::Frame, None);
        let layout = tree.create(Class::UIListLayout, None);
        let button = tree.create(Class::TextButton, None);
        tree.set_parent(frame, Some(tree.root));
        tree.set_parent(layout, Some(frame));
        tree.set_parent(button, Some(frame));

        tree.get_mut(frame).unwrap().props.size = UDim2::from_offset(100.0, 50.0);
        tree.get_mut(frame).unwrap().props.clip_descendants = true;
        tree.get_mut(layout).unwrap().props.list_direction = FillDirection::Vertical;
        tree.get_mut(layout)
            .unwrap()
            .props
            .list_horizontal_alignment = TextXAlignment::Center;
        let button_position = UDim2 {
            x_scale: 0.25,
            x_offset: 7.0,
            y_scale: 0.2,
            y_offset: 3.0,
        };
        let button_node = tree.get_mut(button).unwrap();
        button_node.props.size = UDim2::from_offset(20.0, 10.0);
        button_node.props.position = button_position;

        apply_layout(&mut tree);
        apply_layout(&mut tree);

        let button_node = tree.get(button).unwrap();
        assert_eq!(button_node.props.position.x_scale, button_position.x_scale);
        assert_eq!(
            button_node.props.position.x_offset,
            button_position.x_offset
        );
        assert_eq!(button_node.props.position.y_scale, button_position.y_scale);
        assert_eq!(
            button_node.props.position.y_offset,
            button_position.y_offset
        );

        let viewport = Rect::new(0.0, 0.0, 100.0, 50.0);
        let rect = absolute_rect(&tree, viewport, button).unwrap();
        assert_eq!(rect, Rect::new(40.0, 0.0, 20.0, 10.0));
        assert_eq!(hit_test(&tree, viewport, (45.0, 5.0)), Some(button));

        let root = std::env::temp_dir().join(format!(
            "inhaler-layout-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let workspace = Workspace::new(&root).unwrap();
        let mut draw_list = DrawList::new();
        GuiRenderer::new(&tree, &workspace, 1.0).draw(&mut draw_list, viewport);
        assert!(draw_list.commands().iter().any(|command| {
            matches!(
                command,
                DrawCommand::Rect { rect, .. }
                    if *rect == Rect::new(40.0, 0.0, 20.0, 10.0)
            )
        }));
        assert!(draw_list.commands().iter().any(|command| {
            matches!(command, DrawCommand::PushClip(rect) if *rect == Rect::new(0.0, 0.0, 100.0, 50.0))
        }));

        tree.destroy(layout);
        apply_layout(&mut tree);
        assert!(tree.get(button).unwrap().layout.is_none());
        assert_eq!(
            absolute_rect(&tree, viewport, button).unwrap(),
            Rect::new(32.0, 13.0, 20.0, 10.0)
        );

        let scale = tree.create(Class::UIScale, None);
        tree.set_parent(scale, Some(frame));
        tree.get_mut(scale).unwrap().props.scale = 2.0;
        let scaled_rect = absolute_rect(&tree, viewport, button).unwrap();
        assert_eq!(scaled_rect, Rect::new(7.0, -2.0, 20.0, 10.0));
        assert_eq!(hit_test(&tree, viewport, (8.0, -1.0)), Some(button));

        draw_list.clear();
        GuiRenderer::new(&tree, &workspace, 1.0).draw(&mut draw_list, viewport);
        assert!(draw_list.commands().iter().any(|command| {
            matches!(
                command,
                DrawCommand::Rect { rect, .. } if *rect == scaled_rect
            )
        }));

        drop(workspace);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn list_layout_resolves_percent_sizes_order_and_padding_against_parent() {
        let mut tree = Tree::new();
        let frame = tree.create(Class::Frame, None);
        let padding = tree.create(Class::UIPadding, None);
        let layout = tree.create(Class::UIListLayout, None);
        tree.set_parent(frame, Some(tree.root));
        tree.set_parent(padding, Some(frame));
        tree.set_parent(layout, Some(frame));
        tree.get_mut(frame).unwrap().props.size = UDim2::from_offset(300.0, 100.0);
        tree.get_mut(padding).unwrap().props.padding = (5.0, 0.0, 0.0, 0.0);
        tree.get_mut(layout).unwrap().props.list_direction = FillDirection::Vertical;
        tree.get_mut(layout).unwrap().props.list_padding = 0.0;
        tree.get_mut(layout).unwrap().props.list_sort_order = SortOrder::LayoutOrder;
        tree.get_mut(layout)
            .unwrap()
            .props
            .list_horizontal_alignment = TextXAlignment::Center;

        let mut rows = Vec::new();
        for (name, order) in [("third", 3), ("first", 1), ("second", 2)] {
            let row = tree.create(Class::TextButton, Some(name.to_string()));
            tree.set_parent(row, Some(frame));
            let node = tree.get_mut(row).unwrap();
            node.props.size = UDim2 {
                x_scale: 1.0,
                x_offset: -10.0,
                y_scale: 0.0,
                y_offset: 20.0,
            };
            node.props.layout_order = order;
            rows.push(row);
        }

        let viewport = Rect::new(0.0, 0.0, 400.0, 200.0);
        apply_layout_with_viewport(&mut tree, viewport);
        let rects: Vec<_> = rows
            .iter()
            .map(|row| absolute_rect(&tree, viewport, *row).unwrap())
            .collect();
        assert_eq!(rects[1], Rect::new(5.0, 5.0, 290.0, 20.0));
        assert_eq!(rects[2], Rect::new(5.0, 25.0, 290.0, 20.0));
        assert_eq!(rects[0], Rect::new(5.0, 45.0, 290.0, 20.0));
    }

    #[test]
    fn grid_constraints_auto_size_and_viewport_are_resolved() {
        let mut tree = Tree::new();
        let frame = tree.create(Class::Frame, None);
        let grid = tree.create(Class::UIGridLayout, None);
        tree.set_parent(frame, Some(tree.root));
        tree.set_parent(grid, Some(frame));
        tree.get_mut(frame).unwrap().props.size = UDim2::from_offset(100.0, 100.0);
        {
            let props = &mut tree.get_mut(grid).unwrap().props;
            props.grid_cell_size = UDim2::from_offset(30.0, 20.0);
            props.grid_cell_padding = UDim2::from_offset(5.0, 3.0);
            props.grid_max_cells = 2;
        }
        let cells: Vec<_> = ["a", "b", "c"]
            .into_iter()
            .map(|name| {
                let cell = tree.create(Class::TextButton, Some(name.to_string()));
                tree.set_parent(cell, Some(frame));
                cell
            })
            .collect();

        let label = tree.create(Class::TextLabel, None);
        tree.set_parent(label, Some(tree.root));
        {
            let props = &mut tree.get_mut(label).unwrap().props;
            props.position = UDim2 {
                x_scale: 0.5,
                x_offset: 0.0,
                y_scale: 0.5,
                y_offset: 0.0,
            };
            props.size = UDim2::from_scale(0.5, 0.5);
        }
        let aspect = tree.create(Class::UIAspectRatioConstraint, None);
        tree.set_parent(aspect, Some(label));
        tree.get_mut(aspect).unwrap().props.aspect_ratio = 2.0;
        let size_constraint = tree.create(Class::UISizeConstraint, None);
        tree.set_parent(size_constraint, Some(label));
        tree.get_mut(size_constraint)
            .unwrap()
            .props
            .constraint_max_size = crate::math::Vec2::new(120.0, 120.0);

        let text = tree.create(Class::TextLabel, None);
        tree.set_parent(text, Some(tree.root));
        {
            let props = &mut tree.get_mut(text).unwrap().props;
            props.text = "bounds".to_string();
            props.text_size = 12.0;
            props.automatic_size = AutomaticSize::XY;
        }

        let viewport = Rect::new(0.0, 0.0, 400.0, 200.0);
        apply_layout_with_viewport(&mut tree, viewport);
        assert_eq!(
            absolute_rect(&tree, viewport, cells[0]).unwrap(),
            Rect::new(0.0, 0.0, 30.0, 20.0)
        );
        assert_eq!(
            absolute_rect(&tree, viewport, cells[1]).unwrap(),
            Rect::new(35.0, 0.0, 30.0, 20.0)
        );
        assert_eq!(
            absolute_rect(&tree, viewport, cells[2]).unwrap(),
            Rect::new(0.0, 23.0, 30.0, 20.0)
        );
        assert_eq!(
            absolute_rect(&tree, viewport, label).unwrap(),
            Rect::new(200.0, 100.0, 120.0, 60.0)
        );

        let bounds = text_bounds(&tree, viewport, text).unwrap();
        let text_rect = absolute_rect(&tree, viewport, text).unwrap();
        assert!((bounds.x - text_rect.width).abs() < 0.01);
        assert!((bounds.y - text_rect.height).abs() < 0.01);
        assert!(text_fits(&tree, viewport, text));
    }
}

/// Resolves layout positions into each child's layout field.
///
/// This runs before rendering so the draw pass can stay read-only, which keeps
/// it safe to call from a `&Tree` borrow held across the whole frame.
pub fn apply_layout(tree: &mut Tree) {
    apply_layout_with_viewport(tree, Rect::new(0.0, 0.0, 1280.0, 720.0));
}

/// Resolves layout using the current physical viewport dimensions.
pub fn apply_layout_with_viewport(tree: &mut Tree, viewport: Rect) {
    let roots: Vec<InstanceId> = tree.children(tree.root);

    for root in roots {
        apply_layout_node(tree, root, viewport);
    }
}

fn apply_layout_node(tree: &mut Tree, id: InstanceId, parent: Rect) {
    let children: Vec<InstanceId> = tree.children(id);
    let node = tree.get(id).cloned();
    let mut object_rect = parent;
    if let Some(node) = node.as_ref().filter(|node| node.class.is_gui_object()) {
        object_rect = resolve_gui_rect(tree, node, parent);
    }
    let content = inset_padding(object_rect, tree.ui_padding(id));
    solve_children_layout(tree, id, content);

    for child in children {
        let child_parent = tree
            .get(id)
            .map(|node| child_rect_for(tree, node, object_rect))
            .unwrap_or(object_rect);
        let child_parent = inset_padding(child_parent, tree.ui_padding(id));
        apply_layout_node(tree, child, child_parent);
    }
}

fn inset_padding(rect: Rect, padding: (f32, f32, f32, f32)) -> Rect {
    Rect::new(
        rect.x + padding.2,
        rect.y + padding.0,
        (rect.width - padding.2 - padding.3).max(0.0),
        (rect.height - padding.0 - padding.1).max(0.0),
    )
}

fn solve_children_layout(tree: &mut Tree, id: InstanceId, parent: Rect) {
    let layout_id = tree.children(id).into_iter().find(|child| {
        tree.get(*child)
            .is_some_and(|node| matches!(node.class, Class::UIListLayout | Class::UIGridLayout))
    });
    let Some(layout_id) = layout_id else {
        for child in tree.children(id) {
            if let Some(node) = tree.get_mut(child) {
                node.layout = None;
                node.layout_size = None;
            }
        }
        return;
    };
    let Some(layout) = tree.get(layout_id).cloned() else {
        return;
    };

    let mut items: Vec<InstanceId> = tree
        .children(id)
        .into_iter()
        .filter(|child| {
            tree.get(*child)
                .is_some_and(|node| node.class.is_gui_object())
        })
        .collect();
    match layout.props.list_sort_order {
        SortOrder::Name => items.sort_by(|left, right| {
            let a = tree.get(*left).map(|node| node.name.as_str()).unwrap_or("");
            let b = tree
                .get(*right)
                .map(|node| node.name.as_str())
                .unwrap_or("");
            a.cmp(b).then_with(|| left.cmp(right))
        }),
        SortOrder::LayoutOrder => items.sort_by(|left, right| {
            let a = tree
                .get(*left)
                .map(|node| node.props.layout_order)
                .unwrap_or(0);
            let b = tree
                .get(*right)
                .map(|node| node.props.layout_order)
                .unwrap_or(0);
            a.cmp(&b).then_with(|| left.cmp(right))
        }),
    }

    if layout.class == Class::UIListLayout {
        let mut cursor = 0.0;
        for child in items {
            let Some(node) = tree.get(child).cloned() else {
                continue;
            };
            let size = resolved_size(tree, &node, parent);
            let (x, y) = match layout.props.list_direction {
                FillDirection::Vertical => {
                    let x = match layout.props.list_horizontal_alignment {
                        TextXAlignment::Left => 0.0,
                        TextXAlignment::Center => (parent.width - size.0) / 2.0,
                        TextXAlignment::Right => parent.width - size.0,
                    };
                    (x, cursor)
                }
                FillDirection::Horizontal => {
                    let y = match layout.props.list_vertical_alignment {
                        TextYAlignment::Top => 0.0,
                        TextYAlignment::Center => (parent.height - size.1) / 2.0,
                        TextYAlignment::Bottom => parent.height - size.1,
                    };
                    (cursor, y)
                }
            };
            let position = UDim2::from_offset(
                x + size.0 * node.props.anchor.x,
                y + size.1 * node.props.anchor.y,
            );
            if let Some(node) = tree.get_mut(child) {
                node.layout = Some(position);
                node.layout_size = None;
            }
            cursor += match layout.props.list_direction {
                FillDirection::Vertical => size.1,
                FillDirection::Horizontal => size.0,
            } + layout.props.list_padding;
        }
        return;
    }

    let cell = layout.props.grid_cell_size.resolve(parent);
    let cell_padding = layout.props.grid_cell_padding.resolve(parent);
    let direction = layout.props.grid_fill_direction;
    let max_cells = layout.props.grid_max_cells.max(0) as usize;
    let automatic_cells = match direction {
        FillDirection::Horizontal => {
            ((parent.width + cell_padding.x) / (cell.x + cell_padding.x).max(1.0)).floor() as usize
        }
        FillDirection::Vertical => {
            ((parent.height + cell_padding.y) / (cell.y + cell_padding.y).max(1.0)).floor() as usize
        }
    }
    .max(1);
    let cells_per_line = if max_cells == 0 {
        automatic_cells
    } else {
        max_cells
    };
    for (index, child) in items.into_iter().enumerate() {
        if tree.get(child).is_none() {
            continue;
        }
        let (column, row) = match direction {
            FillDirection::Horizontal => (index % cells_per_line, index / cells_per_line),
            FillDirection::Vertical => (index / cells_per_line, index % cells_per_line),
        };
        let x = column as f32 * (cell.x + cell_padding.x);
        let y = row as f32 * (cell.y + cell_padding.y);
        if let Some(node) = tree.get_mut(child) {
            node.layout_size = Some(layout.props.grid_cell_size);
            node.layout = Some(UDim2::from_offset(
                x + cell.x * node.props.anchor.x,
                y + cell.y * node.props.anchor.y,
            ));
        }
    }
}

fn resolved_size(tree: &Tree, node: &Node, parent: Rect) -> (f32, f32) {
    let mut size = node.layout_size.unwrap_or(node.props.size).resolve(parent);
    if node.props.automatic_size != AutomaticSize::None && node.class.has_text() {
        let font_size = node.props.text_size;
        let width =
            crate::text::measure_text_width(&node.props.text, font_size, Some(&node.props.font));
        let lines = if node.props.text_wrapped && size.x > 0.0 {
            wrap_text(&node.props.text, size.x, font_size, Some(&node.props.font)).len()
        } else {
            node.props.text.split('\n').count()
        };
        let height = lines as f32 * font_size * 1.15;
        match node.props.automatic_size {
            AutomaticSize::X => size.x = width,
            AutomaticSize::Y => size.y = height,
            AutomaticSize::XY => size = crate::math::Vec2::new(width, height),
            AutomaticSize::None => {}
        }
    }
    let min_size = tree
        .children(node.id)
        .into_iter()
        .find_map(|child| {
            tree.get(child)
                .filter(|child| child.class == Class::UISizeConstraint)
        })
        .map(|constraint| constraint.props.constraint_min_size)
        .unwrap_or(crate::math::Vec2::ZERO);
    let max_size = tree
        .children(node.id)
        .into_iter()
        .find_map(|child| {
            tree.get(child)
                .filter(|child| child.class == Class::UISizeConstraint)
        })
        .map(|constraint| constraint.props.constraint_max_size)
        .unwrap_or(crate::math::Vec2::new(f32::INFINITY, f32::INFINITY));
    size.x = size.x.clamp(min_size.x, max_size.x);
    size.y = size.y.clamp(min_size.y, max_size.y);

    if let Some(ratio) = tree
        .children(node.id)
        .into_iter()
        .find_map(|child| {
            tree.get(child)
                .filter(|child| child.class == Class::UIAspectRatioConstraint)
        })
        .map(|constraint| constraint.props.aspect_ratio)
        .filter(|ratio| ratio.is_finite() && *ratio > 0.0)
    {
        if size.x / size.y.max(f32::EPSILON) > ratio {
            size.x = size.y * ratio;
        } else {
            size.y = size.x / ratio;
        }
    }
    (size.x.max(0.0), size.y.max(0.0))
}

/// Returns the topmost button under `point`, or `None`.
///
/// Walks the tree in reverse paint order so the visually topmost element wins,
/// Rect children are laid out in: a `ScrollingFrame` shifts its content by
/// `CanvasPosition`, so hit testing has to follow the same offset as drawing.
fn child_rect_for(tree: &Tree, node: &crate::instance::Node, rect: Rect) -> Rect {
    if node.class == Class::ScrollingFrame {
        let canvas = tree.canvas_size(node.id, rect);
        let offset = tree.canvas_position(node.id, canvas);
        Rect::new(
            rect.x - offset.0,
            rect.y - offset.1,
            rect.width,
            rect.height,
        )
    } else {
        rect
    }
}

/// which is what a user expects when clicking overlapping frames.
pub fn hit_test(tree: &Tree, viewport: Rect, point: (f32, f32)) -> Option<InstanceId> {
    hit_test_in_screen(tree, viewport, point, None)
}

pub fn hit_test_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: InstanceId,
) -> Option<InstanceId> {
    hit_test_in_screen(tree, viewport, point, Some(screen))
}

fn hit_test_in_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
) -> Option<InstanceId> {
    let roots = screen_children(tree, screen)?;
    let mut best: Option<(i32, u32, InstanceId)> = None;

    for root in roots {
        collect_hits(tree, root, viewport, point, screen, &mut best);
    }

    best.map(|(_, _, id)| id)
}

fn collect_hits(
    tree: &Tree,
    id: InstanceId,
    parent: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
    best: &mut Option<(i32, u32, InstanceId)>,
) {
    let Some(node) = tree.get(id) else {
        return;
    };

    if !node.props.visible || !node.props.enabled || node.destroyed {
        return;
    }
    if node.class == Class::ScreenGui && screen.is_some_and(|root| id != root) {
        return;
    }

    if !node.class.is_gui_object() {
        for child in tree.children(id) {
            collect_hits(tree, child, parent, point, screen, best);
        }
        return;
    }

    let rect = resolve_gui_rect(tree, node, parent);

    let inside = point.0 >= rect.x
        && point.0 <= rect.right()
        && point.1 >= rect.y
        && point.1 <= rect.bottom();

    // A `ScrollingFrame` with clipping hides whatever falls outside it.
    if node.props.clip_descendants && !inside {
        return;
    }

    if inside && node.class.is_button() {
        let priority = (node.props.z_index, id.0);

        let better = match best {
            Some((z, order, _)) => priority > (*z, *order),
            None => true,
        };

        if better {
            *best = Some((node.props.z_index, id.0, id));
        }
    }

    let child_parent = inset_padding(child_rect_for(tree, node, rect), tree.ui_padding(id));
    for child in tree.children(id) {
        collect_hits(tree, child, child_parent, point, screen, best);
    }
}

/// Returns the topmost interactive element under `point`, including TextBoxes.
///
/// `hit_test` only reports buttons (for clicks); focus and hover need any
/// GUI object, so this variant mirrors the same walk without the button filter.
pub fn pick_at(tree: &Tree, viewport: Rect, point: (f32, f32)) -> Option<InstanceId> {
    pick_at_in_screen(tree, viewport, point, None)
}

pub fn pick_at_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: InstanceId,
) -> Option<InstanceId> {
    pick_at_in_screen(tree, viewport, point, Some(screen))
}

fn pick_at_in_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
) -> Option<InstanceId> {
    let roots = screen_children(tree, screen)?;
    let mut best: Option<(i32, u32, InstanceId)> = None;

    for root in roots {
        collect_pick(tree, root, viewport, point, screen, &mut best);
    }

    best.map(|(_, _, id)| id)
}

fn collect_pick(
    tree: &Tree,
    id: InstanceId,
    parent: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
    best: &mut Option<(i32, u32, InstanceId)>,
) {
    let Some(node) = tree.get(id) else {
        return;
    };

    if !node.props.visible || !node.props.enabled || node.destroyed {
        return;
    }
    if node.class == Class::ScreenGui && screen.is_some_and(|root| id != root) {
        return;
    }

    if !node.class.is_gui_object() {
        for child in tree.children(id) {
            collect_pick(tree, child, parent, point, screen, best);
        }
        return;
    }

    let rect = resolve_gui_rect(tree, node, parent);

    let inside = point.0 >= rect.x
        && point.0 <= rect.right()
        && point.1 >= rect.y
        && point.1 <= rect.bottom();

    if node.props.clip_descendants && !inside {
        return;
    }

    if inside {
        let priority = (node.props.z_index, id.0);
        let better = match best {
            Some((z, order, _)) => priority > (*z, *order),
            None => true,
        };

        if better {
            *best = Some((node.props.z_index, id.0, id));
        }
    }

    let child_parent = inset_padding(child_rect_for(tree, node, rect), tree.ui_padding(id));
    for child in tree.children(id) {
        collect_pick(tree, child, child_parent, point, screen, best);
    }
}

/// Deepest TextBox that contains `point`, used for click-to-focus.
pub fn pick_textbox(tree: &Tree, viewport: Rect, point: (f32, f32)) -> Option<InstanceId> {
    pick_textbox_in_screen(tree, viewport, point, None)
}

pub fn pick_textbox_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: InstanceId,
) -> Option<InstanceId> {
    pick_textbox_in_screen(tree, viewport, point, Some(screen))
}

fn pick_textbox_in_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
) -> Option<InstanceId> {
    let roots = screen_children(tree, screen)?;
    let mut best: Option<(u32, InstanceId)> = None;
    let mut stack: Vec<(InstanceId, Rect)> =
        roots.into_iter().map(|root| (root, viewport)).collect();

    while let Some((id, parent)) = stack.pop() {
        let Some(node) = tree.get(id) else {
            continue;
        };

        if let Some(child_rect) = gui_rect(tree, id, parent) {
            if child_rect.contains(crate::math::Vec2::new(point.0, point.1)) {
                if node.class == Class::ScreenGui && screen.is_some_and(|root| id != root) {
                    continue;
                }
                if node.class == Class::TextBox {
                    // Later (deeper / higher id) wins.
                    if best.map(|(order, _)| id.0 > order).unwrap_or(true) {
                        best = Some((id.0, id));
                    }
                }

                let child_parent =
                    inset_padding(child_rect_for(tree, node, child_rect), tree.ui_padding(id));
                for child in tree.children(id) {
                    stack.push((child, child_parent));
                }
            }
        } else {
            for child in tree.children(id) {
                stack.push((child, parent));
            }
        }
    }

    best.map(|(_, id)| id)
}

fn screen_children(tree: &Tree, screen: Option<InstanceId>) -> Option<Vec<InstanceId>> {
    let Some(screen) = screen else {
        return Some(tree.children(tree.root));
    };
    let node = tree.get(screen)?;
    if node.class != Class::ScreenGui
        || !node.props.visible
        || !node.props.enabled
        || node.destroyed
    {
        return None;
    }

    Some(tree.children(screen))
}

fn gui_rect(tree: &Tree, id: InstanceId, parent: Rect) -> Option<Rect> {
    let node = tree.get(id)?;

    if !node.props.visible || !node.props.enabled || node.destroyed {
        return None;
    }

    if !node.class.is_gui_object() {
        return Some(parent);
    }

    Some(resolve_gui_rect(tree, node, parent))
}

fn resolve_gui_rect(tree: &Tree, node: &Node, parent: Rect) -> Rect {
    let size = resolved_size(tree, node, parent);
    let position = node.layout.unwrap_or(node.props.position).resolve(parent);

    let rect = Rect::new(
        parent.x + position.x - size.0 * node.props.anchor.x,
        parent.y + position.y - size.1 * node.props.anchor.y,
        size.0.max(0.0),
        size.1.max(0.0),
    );
    let scale = tree
        .children(node.id)
        .iter()
        .fold(1.0f32, |acc, child| match tree.get(*child) {
            Some(child) if child.class == Class::UIScale => acc * child.props.scale.max(0.0),
            _ => acc,
        });

    if (scale - 1.0).abs() <= f32::EPSILON {
        return rect;
    }

    let center_x = rect.x + rect.width / 2.0;
    let center_y = rect.y + rect.height / 2.0;
    Rect::new(
        center_x - rect.width * scale / 2.0,
        center_y - rect.height * scale / 2.0,
        rect.width * scale,
        rect.height * scale,
    )
}

/// Absolute on-screen rect of `target`, following `ScrollingFrame` canvas offsets.
pub fn absolute_rect(tree: &Tree, viewport: Rect, target: InstanceId) -> Option<Rect> {
    let mut chain: Vec<InstanceId> = Vec::new();
    let mut current = Some(target);

    while let Some(id) = current {
        chain.push(id);
        current = tree.get(id).and_then(|node| node.parent);
    }

    chain.reverse();

    let mut parent = viewport;

    for (index, id) in chain.iter().enumerate() {
        let node = tree.get(*id)?;
        let rect = gui_rect(tree, *id, parent)?;
        if index + 1 == chain.len() {
            return Some(rect);
        }
        parent = inset_padding(child_rect_for(tree, node, rect), tree.ui_padding(*id));
    }
    Some(parent)
}

/// Computes a fresh layout snapshot for script-side absolute-property reads.
pub fn layout_absolute_rect(tree: &Tree, viewport: Rect, target: InstanceId) -> Option<Rect> {
    let mut snapshot = tree.clone();
    apply_layout_with_viewport(&mut snapshot, viewport);
    absolute_rect(&snapshot, viewport, target)
}

pub fn absolute_content_size(
    tree: &Tree,
    viewport: Rect,
    layout_id: InstanceId,
) -> crate::math::Vec2 {
    let mut snapshot = tree.clone();
    apply_layout_with_viewport(&mut snapshot, viewport);
    let owner = snapshot
        .get(layout_id)
        .and_then(|node| match node.class {
            Class::UIListLayout | Class::UIGridLayout => node.parent,
            _ => None,
        })
        .unwrap_or(layout_id);
    let owner_rect = absolute_rect(&snapshot, viewport, owner).unwrap_or(viewport);
    let mut width = 0.0f32;
    let mut height = 0.0f32;
    for child in snapshot.children(owner) {
        if let Some(node) = snapshot.get(child) {
            if !node.class.is_gui_object() || !node.props.visible || node.destroyed {
                continue;
            }
            if let Some(rect) = absolute_rect(&snapshot, viewport, child) {
                width = width.max(rect.right() - owner_rect.x);
                height = height.max(rect.bottom() - owner_rect.y);
            }
        }
    }
    crate::math::Vec2::new(width.max(0.0), height.max(0.0))
}

/// Approximate Roblox `TextBounds` using the host's glyph metrics and wrapping.
pub fn text_bounds(tree: &Tree, viewport: Rect, target: InstanceId) -> Option<crate::math::Vec2> {
    let node = tree.get(target)?;
    let rect = absolute_rect(tree, viewport, target)?;
    if !node.class.has_text() {
        return Some(crate::math::Vec2::ZERO);
    }

    let size_constraint = tree.children(target).into_iter().find_map(|child| {
        tree.get(child)
            .filter(|child| child.class == Class::UITextSizeConstraint)
    });
    let size = size_constraint
        .map(|constraint| {
            node.props.text_size.clamp(
                constraint.props.text_min_size,
                constraint.props.text_max_size,
            )
        })
        .unwrap_or(node.props.text_size);
    let lines = if node.props.text_wrapped && rect.width > 0.0 {
        wrap_text(&node.props.text, rect.width, size, Some(&node.props.font))
    } else {
        node.props
            .text
            .split('\n')
            .map(str::to_string)
            .collect::<Vec<_>>()
    };
    let width = lines
        .iter()
        .map(|line| crate::text::measure_text_width(line, size, Some(&node.props.font)))
        .fold(0.0f32, f32::max);
    Some(crate::math::Vec2::new(
        width,
        lines.len() as f32 * size * 1.15,
    ))
}

pub fn text_fits(tree: &Tree, viewport: Rect, target: InstanceId) -> bool {
    let Some(bounds) = text_bounds(tree, viewport, target) else {
        return false;
    };
    let Some(rect) = absolute_rect(tree, viewport, target) else {
        return false;
    };
    bounds.x <= rect.width + 0.5 && bounds.y <= rect.height + 0.5
}

/// Deepest `ScrollingFrame` containing `point` whose canvas can actually scroll.
pub fn pick_scrollable(tree: &Tree, viewport: Rect, point: (f32, f32)) -> Option<InstanceId> {
    pick_scrollable_in_screen(tree, viewport, point, None)
}

pub fn pick_scrollable_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: InstanceId,
) -> Option<InstanceId> {
    pick_scrollable_in_screen(tree, viewport, point, Some(screen))
}

fn pick_scrollable_in_screen(
    tree: &Tree,
    viewport: Rect,
    point: (f32, f32),
    screen: Option<InstanceId>,
) -> Option<InstanceId> {
    let roots = screen_children(tree, screen)?;
    let mut best: Option<(u32, InstanceId)> = None;
    let mut stack: Vec<(InstanceId, Rect)> =
        roots.into_iter().map(|root| (root, viewport)).collect();

    while let Some((id, parent)) = stack.pop() {
        let Some(node) = tree.get(id) else {
            continue;
        };

        let Some(rect) = gui_rect(tree, id, parent) else {
            continue;
        };
        if node.class == Class::ScreenGui && screen.is_some_and(|root| id != root) {
            continue;
        }

        if !rect.contains(crate::math::Vec2::new(point.0, point.1)) {
            continue;
        }

        if node.class == Class::ScrollingFrame && node.props.visible {
            let canvas = tree.canvas_size(id, rect);

            if canvas.1 > rect.height + 0.5 || canvas.0 > rect.width + 0.5 {
                if best.map(|(order, _)| id.0 > order).unwrap_or(true) {
                    best = Some((id.0, id));
                }
            }
        }

        let child_parent = inset_padding(child_rect_for(tree, node, rect), tree.ui_padding(id));
        for child in tree.children(id) {
            stack.push((child, child_parent));
        }
    }

    best.map(|(_, id)| id)
}
