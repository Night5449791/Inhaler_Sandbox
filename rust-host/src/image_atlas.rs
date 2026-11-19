//! GUI image atlas: decodes PNG/JPEG assets and packs them into one texture.
//!
//! Keeping every image in a single atlas means the image pipeline binds one
//! texture per frame even when a script draws many icons. Entries are cached by
//! filesystem path, so an icon is decoded once and reused afterwards.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

/// Initial and maximum square atlas dimensions, in pixels.
const INITIAL_ATLAS_SIZE: u32 = 2048;
const MAX_ATLAS_SIZE: u32 = 4096;
/// Transparent border around each entry so linear sampling cannot bleed
/// neighbouring images into each other.
const PADDING: u32 = 1;

#[derive(Clone, Copy, Debug)]
pub struct ImageRegion {
    pub u0: f32,
    pub v0: f32,
    pub u1: f32,
    pub v1: f32,
}

#[derive(Clone, Copy)]
struct PixelRegion {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
}

pub struct ImageAtlas {
    pixels: Vec<u8>,
    size: u32,
    max_size: u32,
    cursor: (u32, u32),
    row_height: u32,
    /// `None` marks a path that could not be loaded or allocated; it is not retried every frame.
    entries: HashMap<PathBuf, Option<PixelRegion>>,
    dirty: bool,
}

impl ImageAtlas {
    pub fn new(max_texture_dimension: u32) -> Self {
        let size = INITIAL_ATLAS_SIZE.min(max_texture_dimension.max(1));
        let max_size = MAX_ATLAS_SIZE
            .min(max_texture_dimension.max(size))
            .max(size);
        Self {
            pixels: vec![0; (size * size * 4) as usize],
            size,
            max_size,
            cursor: (0, 0),
            row_height: 0,
            entries: HashMap::new(),
            dirty: true,
        }
    }

    pub fn size(&self) -> u32 {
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

    /// Returns the atlas region for `path`, decoding the image on first use.
    pub fn region(&mut self, path: &Path) -> Option<ImageRegion> {
        if let Some(cached) = self.entries.get(path) {
            return cached.map(|region| self.uv_region(region));
        }

        let region = self.load(path);
        if let Some(region) = region {
            self.entries.insert(path.to_path_buf(), Some(region));
            Some(self.uv_region(region))
        } else {
            self.entries.insert(path.to_path_buf(), None);
            None
        }
    }

    fn load(&mut self, path: &Path) -> Option<PixelRegion> {
        let bytes = match std::fs::read(path) {
            Ok(bytes) if !bytes.is_empty() => bytes,
            Ok(_) => {
                log::debug!("image {} is empty", path.display());
                return None;
            }
            Err(error) => {
                log::debug!("cannot read image {}: {error}", path.display());
                return None;
            }
        };

        let decoded = match image::load_from_memory(&bytes) {
            Ok(decoded) => decoded.to_rgba8(),
            Err(error) => {
                log::debug!("cannot decode image {}: {error}", path.display());
                return None;
            }
        };

        // Keep individual images bounded while allowing the atlas to grow.
        let max_side = (self.max_size / 2).max(16);
        let (width, height) = (decoded.width(), decoded.height());

        if width == 0 || height == 0 {
            return None;
        }

        let rgba = if width > max_side || height > max_side {
            let scale = (max_side as f32 / width as f32).min(max_side as f32 / height as f32);
            let target_width = ((width as f32 * scale).round() as u32).max(1);
            let target_height = ((height as f32 * scale).round() as u32).max(1);
            image::imageops::resize(
                &decoded,
                target_width,
                target_height,
                image::imageops::FilterType::Lanczos3,
            )
        } else {
            decoded
        };

        self.insert_rgba(path, rgba)
    }

    fn insert_rgba(&mut self, path: &Path, rgba: image::RgbaImage) -> Option<PixelRegion> {
        let (width, height) = (rgba.width(), rgba.height());
        let allocation = self.allocate(width, height);
        let Some((origin_x, origin_y, next_cursor, next_row_height)) = allocation else {
            log::error!(
                "image atlas reached its {}x{} capacity; skipping {} ({}x{})",
                self.max_size,
                self.max_size,
                path.display(),
                width,
                height
            );
            return None;
        };
        let source = rgba.as_raw();

        for row in 0..height {
            let source_start = (row * width * 4) as usize;
            let source_end = source_start + (width * 4) as usize;
            let target_start = (((origin_y + row) * self.size + origin_x) * 4) as usize;
            self.pixels[target_start..target_start + (width * 4) as usize]
                .copy_from_slice(&source[source_start..source_end]);
        }

        self.cursor = next_cursor;
        self.row_height = next_row_height;
        self.dirty = true;

        Some(PixelRegion {
            x: origin_x,
            y: origin_y,
            width,
            height,
        })
    }

    fn allocate(&mut self, width: u32, height: u32) -> Option<(u32, u32, (u32, u32), u32)> {
        loop {
            if let Some(position) = self.position(width, height) {
                return Some(position);
            }
            if !self.grow() {
                return None;
            }
        }
    }

    fn position(&self, width: u32, height: u32) -> Option<(u32, u32, (u32, u32), u32)> {
        if width + PADDING > self.size || height + PADDING > self.size {
            return None;
        }

        let (mut x, mut y) = self.cursor;
        let mut row_height = self.row_height;
        if x + width + PADDING > self.size {
            x = 0;
            y += row_height + PADDING;
            row_height = 0;
        }
        if y + height + PADDING > self.size {
            return None;
        }

        Some((x, y, (x + width + PADDING, y), row_height.max(height)))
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
        self.pixels = pixels;
        self.size = new_size;
        self.dirty = true;
        true
    }

    fn uv_region(&self, region: PixelRegion) -> ImageRegion {
        let atlas = self.size as f32;
        ImageRegion {
            u0: (region.x as f32 + 0.5) / atlas,
            v0: (region.y as f32 + 0.5) / atlas,
            u1: (region.x + region.width) as f32 / atlas - 0.5 / atlas,
            v1: (region.y + region.height) as f32 / atlas - 0.5 / atlas,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rgba(width: u32, height: u32, value: u8) -> image::RgbaImage {
        image::RgbaImage::from_pixel(width, height, image::Rgba([value, 0, 0, 255]))
    }

    #[test]
    fn atlas_grows_without_moving_cached_image_texels() {
        let mut atlas = ImageAtlas::with_sizes(4, 8);
        let first = atlas
            .insert_rgba(Path::new("first.png"), rgba(3, 3, 17))
            .unwrap();
        let old_uv = atlas.uv_region(first);

        atlas
            .insert_rgba(Path::new("second.png"), rgba(3, 3, 29))
            .unwrap();

        assert_eq!(atlas.size, 8);
        assert_eq!(atlas.pixels[0], 17);
        let current_uv = atlas.uv_region(first);
        assert_eq!(current_uv.u0, old_uv.u0 / 2.0);
        assert_eq!(current_uv.v0, old_uv.v0 / 2.0);
        assert!(atlas.dirty);
    }

    #[test]
    fn atlas_reports_capacity_exhaustion_without_clearing_existing_pixels() {
        let mut atlas = ImageAtlas::with_sizes(4, 4);
        atlas
            .insert_rgba(Path::new("first.png"), rgba(3, 3, 17))
            .unwrap();
        let pixels = atlas.pixels.clone();

        let overflow = atlas.insert_rgba(Path::new("second.png"), rgba(3, 3, 29));

        assert!(overflow.is_none());
        assert_eq!(atlas.pixels, pixels);
        assert_eq!(atlas.size, 4);
    }
}

impl ImageAtlas {
    #[cfg(test)]
    fn with_sizes(size: u32, max_size: u32) -> Self {
        let size = size.max(1);
        Self {
            pixels: vec![0; (size * size * 4) as usize],
            size,
            max_size: max_size.max(size),
            cursor: (0, 0),
            row_height: 0,
            entries: HashMap::new(),
            dirty: true,
        }
    }
}
