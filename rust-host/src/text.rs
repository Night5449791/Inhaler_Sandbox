//! Glyph atlas: rasterizes text with fontdue into one RGBA texture.
//!
//! Text is uploaded as quads referencing a region of this atlas, so a whole
//! frame's worth of different fonts and sizes still costs one texture bind.

use fontdue::{Font, FontSettings};

use crate::math::{Color, Rect};

const MAX_ATLAS_SIZE: u32 = 4096;
const GLYPH_PADDING: u32 = 1;

fn fallback_font() -> &'static Font {
    static FONT: std::sync::OnceLock<Font> = std::sync::OnceLock::new();
    FONT.get_or_init(|| {
        Font::from_bytes(FALLBACK_FONT, FontSettings::default())
            .expect("bundled font must be valid")
    })
}

pub fn measure_text_width(text: &str, size: f32, font_name: Option<&str>) -> f32 {
    let font = fallback_font();
    let px = size.max(4.0).round();
    let bold = font_name.is_some_and(|name| name.contains("Bold") || name.contains("Semibold"));

    text.chars()
        .map(|character| font.metrics(character, px).advance_width + if bold { 0.6 } else { 0.0 })
        .sum()
}

#[derive(Clone, Copy, Debug)]
pub enum Align {
    Left,
    Center,
    Right,
}

#[derive(Clone, Debug)]
pub struct GlyphQuad {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub u0: f32,
    pub v0: f32,
    pub u1: f32,
    pub v1: f32,
    pub color: Color,
}

struct CachedGlyph {
    uv: (f32, f32, f32, f32),
    width: f32,
    height: f32,
    left: f32,
    top: f32,
    advance: f32,
}

pub struct GlyphAtlas {
    font: Font,
    pixels: Vec<u8>,
    size: u32,
    max_size: u32,
    cursor: (u32, u32),
    row_height: u32,
    cache: std::collections::HashMap<(char, u32), CachedGlyph>,
    dirty: bool,
    capacity_warning_logged: bool,
}

/// Font compiled into the binary so text always renders, even on systems
/// without installed fonts. Source Sans 3 matches Roblox's SourceSansPro
/// metrics much more closely than DejaVuSans, which was ~15% wider.
const FALLBACK_FONT: &[u8] = include_bytes!("../assets/SourceSans3-Regular.ttf");

impl GlyphAtlas {
    pub fn new(size: u32) -> Self {
        Self::with_max_size(size, MAX_ATLAS_SIZE.max(size))
    }

    pub(crate) fn with_max_size(size: u32, max_size: u32) -> Self {
        let size = size.max(1);
        Self {
            font: fallback_font().clone(),
            pixels: vec![0; (size * size * 4) as usize],
            size,
            max_size: max_size.max(size),
            cursor: (0, 0),
            row_height: 0,
            cache: std::collections::HashMap::new(),
            dirty: false,
            capacity_warning_logged: false,
        }
    }

    pub fn width(&self) -> u32 {
        self.size
    }

    pub fn height(&self) -> u32 {
        self.size
    }

    pub fn pixels(&self) -> &[u8] {
        &self.pixels
    }

    pub fn take_dirty(&mut self) -> bool {
        let dirty = self.dirty;
        self.dirty = false;
        dirty
    }

    pub(crate) fn prepare_text(&mut self, text: &str, size: f32) {
        let px = size.max(4.0).round() as u32;
        for character in text.chars() {
            self.ensure_glyph(character, px);
        }
    }

    /// Lays out `text` and returns one quad per visible glyph.
    #[allow(clippy::too_many_arguments)]
    pub fn layout(
        &mut self,
        text: &str,
        x: f32,
        y: f32,
        size: f32,
        color: Color,
        align: Align,
        clip: Rect,
        font_name: Option<&str>,
    ) -> Vec<GlyphQuad> {
        let px = size.max(4.0).round() as u32;
        let mut quads = Vec::new();
        let italic = font_name.is_some_and(|name| name.contains("Italic"));
        let bold = font_name.is_some_and(|name| name.contains("Bold") || name.contains("Semibold"));

        // Measure first so alignment can shift the origin.
        let mut total_width = 0.0f32;

        for character in text.chars() {
            let glyph = self.ensure_glyph(character, px);
            let advance = glyph.advance + if bold { 0.6 } else { 0.0 };
            total_width += advance;
        }

        let start_x = match align {
            Align::Left => x,
            Align::Center => x - total_width / 2.0,
            Align::Right => x - total_width,
        };

        let mut pen_x = start_x;
        let mut pen_y = y;

        for character in text.chars() {
            if character == '\n' {
                pen_x = start_x;
                pen_y += px as f32 * 1.25;
                continue;
            }

            let glyph = self.ensure_glyph(character, px);
            let offset_x = if bold { 0.35 } else { 0.0 };
            let skew = if italic { (pen_y - y) * 0.18 } else { 0.0 };
            let quad_x = pen_x + glyph.left + offset_x + skew;
            let quad_y = pen_y + glyph.top;

            if glyph.width > 0.0 && glyph.height > 0.0 {
                // Skip glyphs entirely outside the clip rectangle.
                let glyph_rect = Rect::new(quad_x, quad_y, glyph.width, glyph.height);

                if glyph_rect.right() >= clip.x
                    && glyph_rect.x <= clip.right()
                    && glyph_rect.bottom() >= clip.y
                    && glyph_rect.y <= clip.bottom()
                {
                    quads.push(GlyphQuad {
                        x: quad_x,
                        y: quad_y,
                        width: glyph.width,
                        height: glyph.height,
                        u0: glyph.uv.0,
                        v0: glyph.uv.1,
                        u1: glyph.uv.2,
                        v1: glyph.uv.3,
                        color,
                    });
                }
            }

            pen_x += glyph.advance + if bold { 0.6 } else { 0.0 };
        }

        quads
    }

    fn ensure_glyph(&mut self, character: char, px: u32) -> CachedGlyph {
        if let Some(cached) = self.cache.get(&(character, px)) {
            return CachedGlyph {
                uv: cached.uv,
                width: cached.width,
                height: cached.height,
                left: cached.left,
                top: cached.top,
                advance: cached.advance,
            };
        }

        let (metrics, bitmap) = self.font.rasterize(character, px as f32);

        let glyph_width = metrics.width as u32;
        let glyph_height = metrics.height as u32;

        let allocation = if glyph_width == 0 || glyph_height == 0 {
            Some((self.cursor.0, self.cursor.1, self.cursor, self.row_height))
        } else {
            self.allocate_glyph(glyph_width, glyph_height)
        };
        let Some((origin_x, origin_y, next_cursor, next_row_height)) = allocation else {
            if !self.capacity_warning_logged {
                log::error!(
                    "glyph atlas reached its {}x{} capacity; additional glyphs will be omitted",
                    self.max_size,
                    self.max_size
                );
                self.capacity_warning_logged = true;
            }
            let missing = CachedGlyph {
                uv: (0.0, 0.0, 0.0, 0.0),
                width: 0.0,
                height: 0.0,
                left: metrics.xmin as f32,
                top: px as f32 - metrics.ymin as f32 - glyph_height as f32,
                advance: metrics.advance_width,
            };
            self.cache.insert(
                (character, px),
                CachedGlyph {
                    uv: missing.uv,
                    width: missing.width,
                    height: missing.height,
                    left: missing.left,
                    top: missing.top,
                    advance: missing.advance,
                },
            );
            return missing;
        };

        for row in 0..glyph_height {
            for column in 0..glyph_width {
                let coverage = bitmap[(row * glyph_width + column) as usize];

                if coverage == 0 {
                    continue;
                }

                let index = (((origin_y + row) * self.size) + (origin_x + column)) as usize * 4;

                if index + 3 < self.pixels.len() {
                    self.pixels[index] = 255;
                    self.pixels[index + 1] = 255;
                    self.pixels[index + 2] = 255;
                    self.pixels[index + 3] = coverage;
                }
            }
        }

        if glyph_width > 0 && glyph_height > 0 {
            self.cursor = next_cursor;
            self.row_height = next_row_height;
            self.dirty = true;
        }

        let atlas = self.size as f32;
        let uv = (
            origin_x as f32 / atlas,
            origin_y as f32 / atlas,
            (origin_x + glyph_width) as f32 / atlas,
            (origin_y + glyph_height) as f32 / atlas,
        );

        let cached = CachedGlyph {
            uv,
            width: glyph_width as f32,
            height: glyph_height as f32,
            left: metrics.xmin as f32,
            // fontdue reports bounds from the baseline; shift down by ascent.
            top: px as f32 - metrics.ymin as f32 - glyph_height as f32,
            advance: metrics.advance_width,
        };

        let snapshot = CachedGlyph {
            uv: cached.uv,
            width: cached.width,
            height: cached.height,
            left: cached.left,
            top: cached.top,
            advance: cached.advance,
        };

        self.cache.insert((character, px), cached);
        snapshot
    }

    fn allocate_glyph(&mut self, width: u32, height: u32) -> Option<(u32, u32, (u32, u32), u32)> {
        loop {
            if let Some(position) = self.glyph_position(width, height) {
                return Some(position);
            }
            if !self.grow() {
                return None;
            }
        }
    }

    fn glyph_position(&self, width: u32, height: u32) -> Option<(u32, u32, (u32, u32), u32)> {
        if width + GLYPH_PADDING > self.size || height + GLYPH_PADDING > self.size {
            return None;
        }

        let (mut x, mut y) = self.cursor;
        let mut row_height = self.row_height;
        if x + width + GLYPH_PADDING > self.size {
            x = 0;
            y += row_height + GLYPH_PADDING;
            row_height = 0;
        }
        if y + height + GLYPH_PADDING > self.size {
            return None;
        }

        Some((x, y, (x + width + GLYPH_PADDING, y), row_height.max(height)))
    }

    fn grow(&mut self) -> bool {
        let new_size = self.size.saturating_mul(2).min(self.max_size);
        if new_size <= self.size {
            return false;
        }

        let mut pixels = vec![0; (new_size * new_size * 4) as usize];
        for row in 0..self.size as usize {
            let old_start = row * self.size as usize * 4;
            let new_start = row * new_size as usize * 4;
            let row_len = self.size as usize * 4;
            pixels[new_start..new_start + row_len]
                .copy_from_slice(&self.pixels[old_start..old_start + row_len]);
        }
        let scale = self.size as f32 / new_size as f32;
        for glyph in self.cache.values_mut() {
            glyph.uv.0 *= scale;
            glyph.uv.1 *= scale;
            glyph.uv.2 *= scale;
            glyph.uv.3 *= scale;
        }

        self.pixels = pixels;
        self.size = new_size;
        self.dirty = true;
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn growth_preserves_cached_glyphs_and_updates_their_uvs() {
        let mut atlas = GlyphAtlas::with_max_size(8, 32);
        atlas.prepare_text("AB", 4.0);
        let before_size = atlas.size;
        let before_uv = atlas.cache[&('B', 4)].uv;
        let old_pixels = atlas.pixels.clone();

        atlas.prepare_text("W", 16.0);

        assert!(atlas.size > before_size);
        assert!(atlas.pixels.iter().any(|pixel| *pixel != 0));
        assert_eq!(
            atlas.cache[&('B', 4)].uv.0,
            before_uv.0 * before_size as f32 / atlas.size as f32
        );
        assert_eq!(
            atlas.pixels[0..8 * 4],
            old_pixels[0..8 * 4],
            "existing glyph texels survive atlas growth"
        );
    }

    #[test]
    fn full_atlas_keeps_existing_glyphs_and_omits_only_new_ones() {
        let mut atlas = GlyphAtlas::with_max_size(8, 8);
        atlas.prepare_text("A", 4.0);
        let cached = atlas.cache[&('A', 4)].uv;
        let pixels = atlas.pixels.clone();

        atlas.prepare_text("W", 32.0);

        assert_eq!(atlas.size, 8);
        assert_eq!(atlas.cache[&('A', 4)].uv, cached);
        assert_eq!(atlas.pixels, pixels);
        let omitted = &atlas.cache[&('W', 32)];
        assert_eq!((omitted.width, omitted.height), (0.0, 0.0));
        assert!(omitted.advance > 0.0);
    }
}
