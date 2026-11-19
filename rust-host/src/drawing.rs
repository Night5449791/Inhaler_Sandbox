//! `Drawing` object storage.
//!
//! Mirrors the shape of the pure-Luau implementation in `src/80_drawing.luau`
//! so scripts behave the same in both runtimes: a flat property bag per object,
//! with defaults supplied by the object type.

use std::collections::HashMap;

use crate::math::{Color, Rect};
use crate::scene::{DrawList, TextAlign};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum DrawingType {
    Line,
    Square,
    Circle,
    Triangle,
    Quad,
    Text,
    Image,
    Arc,
    Polygon,
}

impl DrawingType {
    pub fn parse(name: &str) -> Option<Self> {
        // Case-insensitive: Delta accepts both `Line` and `line`.
        match name.trim().to_ascii_lowercase().as_str() {
            "line" => Some(Self::Line),
            "square" => Some(Self::Square),
            "rectangle" => Some(Self::Square),
            "circle" => Some(Self::Circle),
            "triangle" => Some(Self::Triangle),
            "quad" => Some(Self::Quad),
            "text" => Some(Self::Text),
            "image" => Some(Self::Image),
            "arc" => Some(Self::Arc),
            "polygon" => Some(Self::Polygon),
            _ => None,
        }
    }

    pub fn name(&self) -> &'static str {
        match self {
            Self::Line => "Line",
            Self::Square => "Square",
            Self::Circle => "Circle",
            Self::Triangle => "Triangle",
            Self::Quad => "Quad",
            Self::Text => "Text",
            Self::Image => "Image",
            Self::Arc => "Arc",
            Self::Polygon => "Polygon",
        }
    }
}

#[derive(Clone, Debug)]
pub struct DrawingObject {
    pub kind: DrawingType,
    pub id: u32,
    pub visible: bool,
    pub removed: bool,
    pub z_index: i32,
    pub transparency: f32,
    pub color: Color,
    pub thickness: f32,
    pub filled: bool,
    pub position: (f32, f32),
    pub size: (f32, f32),
    pub from: (f32, f32),
    pub to: (f32, f32),
    pub point_a: (f32, f32),
    pub point_b: (f32, f32),
    pub point_c: (f32, f32),
    pub point_d: (f32, f32),
    pub radius: f32,
    pub angle: f32,
    pub num_sides: u32,
    pub text: String,
    pub text_size: f32,
    pub font: u32,
    pub center: bool,
    pub outline: bool,
    pub outline_color: Color,
    pub data: String,
    pub rotation: f32,
}

impl DrawingObject {
    pub fn new(kind: DrawingType, id: u32) -> Self {
        Self {
            kind,
            id,
            visible: true,
            removed: false,
            z_index: 1,
            transparency: 0.0,
            color: Color::WHITE,
            thickness: 1.0,
            filled: false,
            position: (0.0, 0.0),
            size: (100.0, 100.0),
            from: (0.0, 0.0),
            to: (100.0, 100.0),
            point_a: (0.0, 0.0),
            point_b: (100.0, 0.0),
            point_c: (50.0, 100.0),
            point_d: (0.0, 100.0),
            radius: 50.0,
            angle: 360.0,
            num_sides: 32,
            text: String::new(),
            text_size: 16.0,
            font: 0,
            center: false,
            outline: false,
            outline_color: Color::BLACK,
            data: String::new(),
            rotation: 0.0,
        }
    }

    fn rotate_point(center: (f32, f32), point: (f32, f32), angle: f32) -> (f32, f32) {
        let radians = angle.to_radians();
        let dx = point.0 - center.0;
        let dy = point.1 - center.1;

        (
            center.0 + dx * radians.cos() - dy * radians.sin(),
            center.1 + dx * radians.sin() + dy * radians.cos(),
        )
    }

    fn rotate_points(points: Vec<(f32, f32)>, center: (f32, f32), angle: f32) -> Vec<(f32, f32)> {
        if angle.abs() <= f32::EPSILON {
            return points;
        }

        points
            .into_iter()
            .map(|point| Self::rotate_point(center, point, angle))
            .collect()
    }

    fn polygon_center(points: &[(f32, f32)]) -> (f32, f32) {
        let mut x = 0.0;
        let mut y = 0.0;

        for (px, py) in points {
            x += px;
            y += py;
        }

        let count = points.len() as f32;
        (x / count, y / count)
    }

    fn effective_color(&self) -> Color {
        self.color.with_alpha(1.0 - self.transparency)
    }

    /// Appends this object's commands to `list`, in the given parent rect's
    /// coordinate space (Drawing coordinates are absolute screen pixels).
    pub fn emit(&self, list: &mut DrawList) {
        if !self.visible || self.removed {
            return;
        }

        let color = self.effective_color();

        if color.a <= 0.001 {
            return;
        }

        match self.kind {
            DrawingType::Line => list.push(crate::scene::DrawCommand::Line {
                points: vec![self.from, self.to],
                color,
                thickness: self.thickness,
            }),
            DrawingType::Square => {
                let (x, y) = self.position;
                let (width, height) = self.size;
                let center = (x + width * 0.5, y + height * 0.5);
                let points = vec![
                    (x, y),
                    (x + width, y),
                    (x + width, y + height),
                    (x, y + height),
                ];

                list.push(crate::scene::DrawCommand::Polygon {
                    points: Self::rotate_points(points, center, self.rotation),
                    color,
                    stroke: if self.filled {
                        0.0
                    } else {
                        self.thickness.max(1.0)
                    },
                });
            }
            DrawingType::Circle => {
                list.push(crate::scene::DrawCommand::Circle {
                    center: self.position,
                    radius: self.radius,
                    color,
                    stroke: if self.filled {
                        0.0
                    } else {
                        self.thickness.max(1.0)
                    },
                });
            }
            DrawingType::Triangle => {
                let points = vec![self.point_a, self.point_b, self.point_c];
                let center = Self::polygon_center(&points);

                list.push(crate::scene::DrawCommand::Polygon {
                    points: Self::rotate_points(points, center, self.rotation),
                    color,
                    stroke: if self.filled {
                        0.0
                    } else {
                        self.thickness.max(1.0)
                    },
                });
            }
            DrawingType::Quad => {
                let points = vec![self.point_a, self.point_b, self.point_c, self.point_d];
                let center = Self::polygon_center(&points);

                list.push(crate::scene::DrawCommand::Polygon {
                    points: Self::rotate_points(points, center, self.rotation),
                    color,
                    stroke: if self.filled {
                        0.0
                    } else {
                        self.thickness.max(1.0)
                    },
                });
            }
            DrawingType::Polygon => {
                let sides = self.num_sides.max(3);
                let mut points = Vec::with_capacity(sides as usize);

                for step in 0..sides {
                    let angle = step as f32 / sides as f32 * std::f32::consts::TAU;
                    points.push((
                        self.position.0 + angle.cos() * self.radius,
                        self.position.1 + angle.sin() * self.radius,
                    ));
                }

                list.push(crate::scene::DrawCommand::Polygon {
                    points: Self::rotate_points(points, self.position, self.rotation),
                    color,
                    stroke: if self.filled {
                        0.0
                    } else {
                        self.thickness.max(1.0)
                    },
                });
            }
            DrawingType::Arc => {
                let sides = self.num_sides.max(3);
                let sweep = (self.angle.clamp(0.0, 360.0)).to_radians();
                let start = -sweep * 0.5;
                let mut points = Vec::with_capacity(sides as usize + 1);

                for step in 0..=sides {
                    let angle = start + step as f32 / sides as f32 * sweep;
                    points.push((
                        self.position.0 + angle.cos() * self.radius,
                        self.position.1 + angle.sin() * self.radius,
                    ));
                }

                list.push(crate::scene::DrawCommand::Line {
                    points: Self::rotate_points(points, self.position, self.rotation),
                    color,
                    thickness: self.thickness.max(1.0),
                });
            }
            DrawingType::Text => {
                let align = if self.center {
                    TextAlign::Center
                } else {
                    TextAlign::Left
                };

                let position = if self.center {
                    (self.position.0 + self.size.0 / 2.0, self.position.1)
                } else {
                    self.position
                };

                if self.outline {
                    let outline = self.outline_color.with_alpha(color.a);

                    for (dx, dy) in [(-1.0, 0.0), (1.0, 0.0), (0.0, -1.0), (0.0, 1.0)] {
                        list.text(crate::scene::TextRun {
                            text: self.text.clone(),
                            position: (position.0 + dx, position.1 + dy),
                            size: self.text_size,
                            color: outline,
                            align,
                            clip: None,
                            font: None,
                        });
                    }
                }

                list.text(crate::scene::TextRun {
                    text: self.text.clone(),
                    position,
                    size: self.text_size,
                    color,
                    align,
                    clip: None,
                    font: None,
                });
            }
            DrawingType::Image => {
                // Images need a decoded texture; the placeholder keeps the layout
                // visible so scripts can be debugged.
                list.push(crate::scene::DrawCommand::Rect {
                    rect: Rect::new(self.position.0, self.position.1, self.size.0, self.size.1),
                    color: color.scale_alpha(0.35),
                    corners: crate::math::Corners::default(),
                    stroke: 0.0,
                });
            }
        }
    }
}

#[derive(Default)]
pub struct DrawingStore {
    objects: HashMap<u32, DrawingObject>,
    next_id: u32,
    /// Draw order keys, so removed objects stop taking slots.
    order: Vec<u32>,
}

impl DrawingStore {
    pub fn new() -> Self {
        Self {
            objects: HashMap::new(),
            next_id: 1,
            order: Vec::new(),
        }
    }

    pub fn create(&mut self, kind: DrawingType) -> u32 {
        let id = self.next_id;
        self.next_id += 1;

        self.objects.insert(id, DrawingObject::new(kind, id));
        self.order.push(id);
        id
    }

    pub fn get(&self, id: u32) -> Option<&DrawingObject> {
        self.objects.get(&id)
    }

    pub fn get_mut(&mut self, id: u32) -> Option<&mut DrawingObject> {
        self.objects.get_mut(&id)
    }

    pub fn remove(&mut self, id: u32) {
        self.objects.remove(&id);
        self.order.retain(|existing| *existing != id);
    }

    pub fn clear(&mut self) {
        self.objects.clear();
        self.order.clear();
    }

    pub fn len(&self) -> usize {
        self.objects.len()
    }

    pub fn is_empty(&self) -> bool {
        self.objects.is_empty()
    }

    /// Emits every live object ordered by `ZIndex` then creation order.
    pub fn emit_all(&self, list: &mut DrawList) {
        let mut ordered: Vec<&DrawingObject> = self
            .order
            .iter()
            .filter_map(|id| self.objects.get(id))
            .filter(|object| object.visible && !object.removed)
            .collect();

        ordered.sort_by_key(|object| object.z_index);

        for object in ordered {
            object.emit(list);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{DrawingObject, DrawingType};
    use crate::scene::{DrawCommand, DrawList};

    #[test]
    fn arc_and_rotated_polygon_emit_geometry() {
        let mut arc = DrawingObject::new(DrawingType::Arc, 1);
        arc.position = (10.0, 20.0);
        arc.radius = 5.0;
        arc.angle = 90.0;
        arc.num_sides = 4;
        arc.rotation = 90.0;

        let mut list = DrawList::new();
        arc.emit(&mut list);
        assert!(matches!(
            &list.commands()[0],
            DrawCommand::Line { points, .. }
                if points.len() == 5 && (points[0].0 - 13.535534).abs() < 0.001
        ));

        list.clear();
        let mut polygon = DrawingObject::new(DrawingType::Polygon, 2);
        polygon.position = (10.0, 20.0);
        polygon.radius = 5.0;
        polygon.num_sides = 4;
        polygon.rotation = 45.0;
        polygon.filled = true;
        polygon.emit(&mut list);

        assert!(matches!(
            &list.commands()[0],
            DrawCommand::Polygon { points, stroke: 0.0, .. }
                if points.len() == 4 && (points[0].0 - 13.535534).abs() < 0.001
        ));
    }
}
