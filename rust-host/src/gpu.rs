//! wgpu backend: uploads a `DrawList` and renders it.
//!
//! Two pipelines are used:
//!   * `shape`  — triangles with per-vertex color, for rects/lines/circles/polygons
//!     and for glyph quads
//!   * `image`  — textured quads, used for `Image` Drawing objects
//!
//! Geometry is rebuilt each frame into one vertex/index buffer. For the shapes
//! the executor produces this is far cheaper than maintaining caches, and it
//! keeps the code small.

use bytemuck::{Pod, Zeroable};
use wgpu::util::DeviceExt;

use crate::image_atlas::ImageAtlas;
use crate::math::{Color, Corners, Rect};
use crate::scene::{DrawCommand, DrawList, TextAlign};
use crate::text::{GlyphAtlas, GlyphQuad};

#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct ShapeVertex {
    position: [f32; 2],
    color: [f32; 4],
    /// Clip-space clip rectangle: (min_x, min_y, max_x, max_y).
    clip: [f32; 4],
}

#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct ImageVertex {
    position: [f32; 2],
    uv: [f32; 2],
    color: [f32; 4],
    clip: [f32; 4],
}

/// One draw command's ranges into the shape and image geometry buffers.
///
/// Batches are replayed in order so paint order matches the source `DrawList`.
#[derive(Clone, Copy, Debug, Default)]
struct Batch {
    shape_v: (usize, usize),
    shape_i: (usize, usize),
    image_v: (usize, usize),
    image_i: (usize, usize),
    image_bind: ImageBind,
}

/// Which texture the image geometry of a batch samples from.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
enum ImageBind {
    #[default]
    Glyph,
    Gui,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum BoundPipeline {
    Shape,
    Image,
}

#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct Globals {
    viewport: [f32; 2],
    _padding: [f32; 2],
}

pub struct Renderer {
    device: wgpu::Device,
    queue: wgpu::Queue,
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,

    shape_pipeline: wgpu::RenderPipeline,
    image_pipeline: wgpu::RenderPipeline,
    globals: wgpu::Buffer,
    globals_bind_group: wgpu::BindGroup,

    atlas_layout: wgpu::BindGroupLayout,
    atlas_sampler: wgpu::Sampler,
    atlas: GlyphAtlas,
    atlas_texture: wgpu::Texture,
    atlas_bind_group: wgpu::BindGroup,
    atlas_size: (u32, u32),

    image_atlas: ImageAtlas,
    image_texture: wgpu::Texture,
    image_texture_size: u32,
    image_bind_group: wgpu::BindGroup,

    shape_vertex_buffer: wgpu::Buffer,
    shape_index_buffer: wgpu::Buffer,
    image_vertex_buffer: wgpu::Buffer,
    image_index_buffer: wgpu::Buffer,
    shape_vertices: Vec<ShapeVertex>,
    shape_indices: Vec<u32>,
    image_vertices: Vec<ImageVertex>,
    image_indices: Vec<u32>,
    frame_batches: Vec<Batch>,
}

const SHAPE_SHADER: &str = r#"
struct Globals {
    viewport: vec2<f32>,
    padding: vec2<f32>,
};

@group(0) @binding(0) var<uniform> globals: Globals;

struct VertexIn {
    @location(0) position: vec2<f32>,
    @location(1) color: vec4<f32>,
    @location(2) clip: vec4<f32>,
};

struct VertexOut {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
    @location(1) clip: vec4<f32>,
    @location(2) screen: vec2<f32>,
};

@vertex
fn vs_main(input: VertexIn) -> VertexOut {
    var out: VertexOut;
    // Pixel coordinates -> clip space, origin top-left.
    let normalized = input.position / globals.viewport;
    let clip_space = vec2<f32>(normalized.x * 2.0 - 1.0, 1.0 - normalized.y * 2.0);
    out.position = vec4<f32>(clip_space, 0.0, 1.0);
    out.color = input.color;
    out.clip = input.clip;
    out.screen = input.position;
    return out;
}

// The executor's colors are authored in sRGB (0-255 from Color3.fromRGB), and
// the swapchain is an sRGB target, which applies the transfer function on store.
// Convert here so the stored bytes match the authored color instead of being
// encoded twice (240,40,40 must read back as 240,40,40).
fn srgb_to_linear(channel: f32) -> f32 {
    if (channel <= 0.04045) {
        return channel / 12.92;
    }
    return pow((channel + 0.055) / 1.055, 2.4);
}

@fragment
fn fs_main(input: VertexOut) -> @location(0) vec4<f32> {
    // Discard outside the current clip rectangle: keeps nested GUI clipping
    // working without extra render passes.
    if (input.screen.x < input.clip.x || input.screen.y < input.clip.y) {
        discard;
    }
    if (input.screen.x > input.clip.z || input.screen.y > input.clip.w) {
        discard;
    }
    return vec4<f32>(
        srgb_to_linear(input.color.r),
        srgb_to_linear(input.color.g),
        srgb_to_linear(input.color.b),
        input.color.a
    );
}
"#;

const IMAGE_SHADER: &str = r#"
struct Globals {
    viewport: vec2<f32>,
    padding: vec2<f32>,
};

@group(0) @binding(0) var<uniform> globals: Globals;
@group(1) @binding(0) var atlas_sampler: sampler;
@group(1) @binding(1) var atlas_texture: texture_2d<f32>;

struct VertexIn {
    @location(0) position: vec2<f32>,
    @location(1) uv: vec2<f32>,
    @location(2) color: vec4<f32>,
    @location(3) clip: vec4<f32>,
};

struct VertexOut {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
    @location(1) color: vec4<f32>,
    @location(2) clip: vec4<f32>,
    @location(3) screen: vec2<f32>,
};

@vertex
fn vs_main(input: VertexIn) -> VertexOut {
    var out: VertexOut;
    let normalized = input.position / globals.viewport;
    let clip_space = vec2<f32>(normalized.x * 2.0 - 1.0, 1.0 - normalized.y * 2.0);
    out.position = vec4<f32>(clip_space, 0.0, 1.0);
    out.uv = input.uv;
    out.color = input.color;
    out.clip = input.clip;
    out.screen = input.position;
    return out;
}

@fragment
fn fs_main(input: VertexOut) -> @location(0) vec4<f32> {
    if (input.screen.x < input.clip.x || input.screen.y < input.clip.y) {
        discard;
    }
    if (input.screen.x > input.clip.z || input.screen.y > input.clip.w) {
        discard;
    }
    let sampled = textureSample(atlas_texture, atlas_sampler, input.uv);
    return sampled * input.color;
}
"#;

impl Renderer {
    pub fn new(window: std::sync::Arc<winit::window::Window>) -> Result<Self, String> {
        // Prefer Vulkan / Metal / DX12 and fall back to GL only if needed.
        // The GL path goes through EGL, which is broken under XWayland on the
        // NVIDIA driver (EGL_SYNC_NATIVE_FENCE_FD_ANDROID errors) and corrupts
        // the swapchain, so it must not be the default.
        let backends = match std::env::var("INHALER_BACKEND") {
            Ok(value) => match value.to_ascii_lowercase().as_str() {
                "gl" => wgpu::Backends::GL,
                "vulkan" => wgpu::Backends::VULKAN,
                "all" => wgpu::Backends::all(),
                other => {
                    log::warn!("unknown INHALER_BACKEND={other}, using defaults");
                    wgpu::Backends::VULKAN | wgpu::Backends::METAL | wgpu::Backends::DX12
                }
            },
            Err(_) => wgpu::Backends::VULKAN | wgpu::Backends::METAL | wgpu::Backends::DX12,
        };

        let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
            backends,
            ..Default::default()
        });

        let surface = instance
            .create_surface(window.clone())
            .map_err(|error| format!("failed to create surface: {error}"))?;

        let adapter = pollster::block_on(instance.request_adapter(&wgpu::RequestAdapterOptions {
            power_preference: wgpu::PowerPreference::HighPerformance,
            compatible_surface: Some(&surface),
            force_fallback_adapter: false,
        }))
        .map_err(|error| format!("no suitable GPU adapter: {error}"))?;

        let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
            label: Some("inhaler_host"),
            required_features: wgpu::Features::empty(),
            required_limits: wgpu::Limits::default(),
            memory_hints: wgpu::MemoryHints::default(),
            trace: wgpu::Trace::Off,
            experimental_features: wgpu::ExperimentalFeatures::disabled(),
        }))
        .map_err(|error| format!("failed to create device: {error}"))?;

        let size = window.inner_size();
        let width = size.width.max(1);
        let height = size.height.max(1);

        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format: surface
                .get_capabilities(&adapter)
                .formats
                .iter()
                .copied()
                .find(|format| format.is_srgb())
                .unwrap_or(wgpu::TextureFormat::Bgra8Unorm),
            width,
            height,
            present_mode: wgpu::PresentMode::AutoVsync,
            alpha_mode: wgpu::CompositeAlphaMode::Auto,
            // The shader writes sRGB values directly (the executor's colors are
            // sRGB already), so keep a non-sRGB view around for screenshots.
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
        };

        surface.configure(&device, &config);

        let globals = device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("globals"),
            contents: bytemuck::bytes_of(&Globals {
                viewport: [width as f32, height as f32],
                _padding: [0.0, 0.0],
            }),
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
        });

        let globals_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("globals layout"),
            entries: &[wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::VERTEX,
                ty: wgpu::BindingType::Buffer {
                    ty: wgpu::BufferBindingType::Uniform,
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            }],
        });

        let globals_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("globals bind group"),
            layout: &globals_layout,
            entries: &[wgpu::BindGroupEntry {
                binding: 0,
                resource: globals.as_entire_binding(),
            }],
        });

        let shape_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("shape shader"),
            source: wgpu::ShaderSource::Wgsl(SHAPE_SHADER.into()),
        });

        let shape_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("shape pipeline layout"),
                bind_group_layouts: &[&globals_layout],
                push_constant_ranges: &[],
            });

        let shape_pipeline = create_pipeline(
            &device,
            &shape_pipeline_layout,
            &shape_shader,
            &[wgpu::VertexBufferLayout {
                array_stride: std::mem::size_of::<ShapeVertex>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &[
                    wgpu::VertexAttribute {
                        offset: 0,
                        shader_location: 0,
                        format: wgpu::VertexFormat::Float32x2,
                    },
                    wgpu::VertexAttribute {
                        offset: 8,
                        shader_location: 1,
                        format: wgpu::VertexFormat::Float32x4,
                    },
                    wgpu::VertexAttribute {
                        offset: 24,
                        shader_location: 2,
                        format: wgpu::VertexFormat::Float32x4,
                    },
                ],
            }],
            config.format,
            "shape pipeline",
        );

        let max_texture_dimension = device.limits().max_texture_dimension_2d;
        let atlas = GlyphAtlas::with_max_size(1024, max_texture_dimension.min(4096));
        let atlas_size = (atlas.width(), atlas.height());
        let atlas_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("glyph atlas"),
            size: wgpu::Extent3d {
                width: atlas_size.0,
                height: atlas_size.1,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });

        queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &atlas_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            atlas.pixels(),
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(atlas_size.0 * 4),
                rows_per_image: Some(atlas_size.1),
            },
            wgpu::Extent3d {
                width: atlas_size.0,
                height: atlas_size.1,
                depth_or_array_layers: 1,
            },
        );

        let atlas_view = atlas_texture.create_view(&wgpu::TextureViewDescriptor::default());

        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("atlas sampler"),
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });

        let atlas_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("atlas layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
            ],
        });

        let atlas_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("atlas bind group"),
            layout: &atlas_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Sampler(&sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(&atlas_view),
                },
            ],
        });

        // GUI images live in their own atlas so glyph and image texture growth
        // cannot invalidate the other pipeline's coordinates.
        let image_atlas = ImageAtlas::new(max_texture_dimension);
        let image_size = image_atlas.size();
        let image_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("image atlas"),
            size: wgpu::Extent3d {
                width: image_size,
                height: image_size,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });

        let image_view = image_texture.create_view(&wgpu::TextureViewDescriptor::default());

        let image_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("image atlas bind group"),
            layout: &atlas_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::Sampler(&sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(&image_view),
                },
            ],
        });

        let image_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("image shader"),
            source: wgpu::ShaderSource::Wgsl(IMAGE_SHADER.into()),
        });

        let image_pipeline_layout =
            device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("image pipeline layout"),
                bind_group_layouts: &[&globals_layout, &atlas_layout],
                push_constant_ranges: &[],
            });

        let image_pipeline = create_pipeline(
            &device,
            &image_pipeline_layout,
            &image_shader,
            &[wgpu::VertexBufferLayout {
                array_stride: std::mem::size_of::<ImageVertex>() as u64,
                step_mode: wgpu::VertexStepMode::Vertex,
                attributes: &[
                    wgpu::VertexAttribute {
                        offset: 0,
                        shader_location: 0,
                        format: wgpu::VertexFormat::Float32x2,
                    },
                    wgpu::VertexAttribute {
                        offset: 8,
                        shader_location: 1,
                        format: wgpu::VertexFormat::Float32x2,
                    },
                    wgpu::VertexAttribute {
                        offset: 16,
                        shader_location: 2,
                        format: wgpu::VertexFormat::Float32x4,
                    },
                    wgpu::VertexAttribute {
                        offset: 32,
                        shader_location: 3,
                        format: wgpu::VertexFormat::Float32x4,
                    },
                ],
            }],
            config.format,
            "image pipeline",
        );

        let shape_vertex_buffer =
            empty_frame_buffer(&device, "shape vertices", wgpu::BufferUsages::VERTEX);
        let shape_index_buffer =
            empty_frame_buffer(&device, "shape indices", wgpu::BufferUsages::INDEX);
        let image_vertex_buffer =
            empty_frame_buffer(&device, "image vertices", wgpu::BufferUsages::VERTEX);
        let image_index_buffer =
            empty_frame_buffer(&device, "image indices", wgpu::BufferUsages::INDEX);

        Ok(Self {
            device,
            queue,
            surface,
            config,
            shape_pipeline: shape_pipeline.0,
            image_pipeline: image_pipeline.0,
            globals,
            globals_bind_group,
            atlas_layout,
            atlas_sampler: sampler,
            atlas,
            atlas_texture,
            atlas_bind_group,
            atlas_size,
            image_atlas,
            image_texture,
            image_texture_size: image_size,
            image_bind_group,
            shape_vertex_buffer,
            shape_index_buffer,
            image_vertex_buffer,
            image_index_buffer,
            shape_vertices: Vec::new(),
            shape_indices: Vec::new(),
            image_vertices: Vec::new(),
            image_indices: Vec::new(),
            frame_batches: Vec::new(),
        })
    }

    pub fn resize(&mut self, width: u32, height: u32) {
        if width == 0 || height == 0 {
            return;
        }

        self.config.width = width;
        self.config.height = height;
        self.surface.configure(&self.device, &self.config);

        self.queue.write_buffer(
            &self.globals,
            0,
            bytemuck::bytes_of(&Globals {
                viewport: [width as f32, height as f32],
                _padding: [0.0, 0.0],
            }),
        );
    }

    pub fn size(&self) -> (u32, u32) {
        (self.config.width, self.config.height)
    }

    pub fn atlas_mut(&mut self) -> &mut GlyphAtlas {
        &mut self.atlas
    }

    pub fn texture_size(&self) -> (u32, u32) {
        self.atlas_size
    }

    /// Renders one frame. Returns `false` when the surface needs reconfiguring.
    pub fn render(&mut self, list: &DrawList, clear: Color) -> bool {
        self.shape_vertices.clear();
        self.shape_indices.clear();
        self.image_vertices.clear();
        self.image_indices.clear();

        // Resolve every asset before emitting UVs. If either atlas grows, its
        // normalized coordinates are finalized before any frame vertices use
        // them.
        for command in list.commands() {
            match command {
                DrawCommand::Text(run) => self.atlas.prepare_text(&run.text, run.size),
                DrawCommand::Image { source, .. } => {
                    self.image_atlas.region(source);
                }
                _ => {}
            }
        }

        let mut clip = Rect::new(
            0.0,
            0.0,
            self.config.width as f32,
            self.config.height as f32,
        );
        let mut clip_stack: Vec<Rect> = Vec::new();

        // Preserve paint order: each command becomes one batch recording what it
        // fed to the shape and textured pipelines. Batches replay in order, so a
        // background rect can never cover text drawn after it.
        let mut batches: Vec<Batch> = Vec::new();
        let mut atlas_dirty = false;

        for command in list.commands() {
            let shape_v = (self.shape_vertices.len(), 0usize);
            let shape_i = (self.shape_indices.len(), 0usize);
            let image_v = (self.image_vertices.len(), 0usize);
            let image_i = (self.image_indices.len(), 0usize);
            let mut image_bind = ImageBind::Glyph;

            match command {
                DrawCommand::PushClip(rect) => {
                    clip_stack.push(clip);
                    clip = intersect(clip, *rect);
                }
                DrawCommand::PopClip => {
                    if let Some(previous) = clip_stack.pop() {
                        clip = previous;
                    }
                }
                DrawCommand::Rect {
                    rect,
                    color,
                    corners,
                    stroke,
                } => {
                    self.push_rect(*rect, *color, *corners, *stroke, clip);
                }
                DrawCommand::Line {
                    points,
                    color,
                    thickness,
                } => {
                    self.push_polyline(points, *color, *thickness, clip);
                }
                DrawCommand::Circle {
                    center,
                    radius,
                    color,
                    stroke,
                } => {
                    self.push_circle(*center, *radius, *color, *stroke, clip);
                }
                DrawCommand::Polygon {
                    points,
                    color,
                    stroke,
                } => {
                    self.push_polygon(points, *color, *stroke, clip);
                }
                DrawCommand::Image {
                    source,
                    rect,
                    color,
                    corners,
                    clip: image_clip,
                } => {
                    let effective = match image_clip {
                        Some(extra) => intersect(clip, *extra),
                        None => clip,
                    };

                    if let Some(region) = self.image_atlas.region(source) {
                        image_bind = ImageBind::Gui;
                        self.push_image(region, *rect, *color, *corners, effective);
                    }
                }
                DrawCommand::Text(run) => {
                    let align = match run.align {
                        TextAlign::Left => crate::text::Align::Left,
                        TextAlign::Center => crate::text::Align::Center,
                        TextAlign::Right => crate::text::Align::Right,
                    };
                    let text_clip = run.clip.map_or(clip, |extra| intersect(clip, extra));

                    let quads = self.atlas.layout(
                        &run.text,
                        run.position.0,
                        run.position.1,
                        run.size,
                        run.color,
                        align,
                        text_clip,
                        run.font.as_deref(),
                    );
                    atlas_dirty |= self.atlas.take_dirty();

                    if !quads.is_empty() {
                        for quad in &quads {
                            self.push_textured_quad(quad, text_clip);
                        }
                    }
                }
            }

            batches.push(Batch {
                shape_v: (shape_v.0, self.shape_vertices.len()),
                shape_i: (shape_i.0, self.shape_indices.len()),
                image_v: (image_v.0, self.image_vertices.len()),
                image_i: (image_i.0, self.image_indices.len()),
                image_bind,
            });
        }

        if atlas_dirty {
            self.upload_atlas();
        }

        if self.image_atlas.take_dirty() {
            self.upload_images();
        }

        self.frame_batches = batches;

        let frame = match self.surface.get_current_texture() {
            Ok(frame) => frame,
            Err(wgpu::SurfaceError::Outdated) | Err(wgpu::SurfaceError::Lost) => return false,
            Err(wgpu::SurfaceError::Timeout) => return true,
            Err(error) => {
                log::error!("surface error: {error}");
                return false;
            }
        };

        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());

        write_frame_buffer(
            &self.device,
            &self.queue,
            &mut self.shape_vertex_buffer,
            bytemuck::cast_slice(&self.shape_vertices),
            "shape vertices",
            wgpu::BufferUsages::VERTEX,
        );
        write_frame_buffer(
            &self.device,
            &self.queue,
            &mut self.shape_index_buffer,
            bytemuck::cast_slice(&self.shape_indices),
            "shape indices",
            wgpu::BufferUsages::INDEX,
        );
        write_frame_buffer(
            &self.device,
            &self.queue,
            &mut self.image_vertex_buffer,
            bytemuck::cast_slice(&self.image_vertices),
            "image vertices",
            wgpu::BufferUsages::VERTEX,
        );
        write_frame_buffer(
            &self.device,
            &self.queue,
            &mut self.image_index_buffer,
            bytemuck::cast_slice(&self.image_indices),
            "image indices",
            wgpu::BufferUsages::INDEX,
        );

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("frame encoder"),
            });

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("main pass"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color {
                            r: linearize(clear.r),
                            g: linearize(clear.g),
                            b: linearize(clear.b),
                            a: clear.a as f64,
                        }),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
            });

            pass.set_bind_group(0, &self.globals_bind_group, &[]);

            let mut bound_pipeline = None;
            let mut bound_image_group = None;

            for batch in &self.frame_batches {
                let (sv_start, sv_end) = batch.shape_v;
                let (si_start, si_end) = batch.shape_i;
                let (iv_start, iv_end) = batch.image_v;
                let (ii_start, ii_end) = batch.image_i;

                if sv_end > sv_start && si_end > si_start {
                    if bound_pipeline != Some(BoundPipeline::Shape) {
                        pass.set_pipeline(&self.shape_pipeline);
                        pass.set_vertex_buffer(0, self.shape_vertex_buffer.slice(..));
                        pass.set_index_buffer(
                            self.shape_index_buffer.slice(..),
                            wgpu::IndexFormat::Uint32,
                        );
                        bound_pipeline = Some(BoundPipeline::Shape);
                        bound_image_group = None;
                    }

                    pass.draw_indexed(si_start as u32..si_end as u32, 0, 0..1);
                }

                if iv_end > iv_start && ii_end > ii_start {
                    if bound_pipeline != Some(BoundPipeline::Image) {
                        pass.set_pipeline(&self.image_pipeline);
                        pass.set_vertex_buffer(0, self.image_vertex_buffer.slice(..));
                        pass.set_index_buffer(
                            self.image_index_buffer.slice(..),
                            wgpu::IndexFormat::Uint32,
                        );
                        bound_pipeline = Some(BoundPipeline::Image);
                        bound_image_group = None;
                    }

                    if bound_image_group != Some(batch.image_bind) {
                        let group = match batch.image_bind {
                            ImageBind::Glyph => &self.atlas_bind_group,
                            ImageBind::Gui => &self.image_bind_group,
                        };

                        pass.set_bind_group(1, group, &[]);
                        bound_image_group = Some(batch.image_bind);
                    }

                    pass.draw_indexed(ii_start as u32..ii_end as u32, 0, 0..1);
                }
            }
        }

        self.queue.submit(Some(encoder.finish()));
        frame.present();
        true
    }

    /// Renders offscreen into an RGBA buffer and writes it as a PNG.
    ///
    /// Used by `inhaler_host shot` so rendering can be verified without a
    /// visible desktop (CI, headless sessions).
    pub fn capture_png(&self, path: &str) -> Result<(), String> {
        let width = self.config.width;
        let height = self.config.height;

        let texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("capture"),
            size: wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.config.format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });

        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("capture encoder"),
            });

        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("capture pass"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color {
                            r: linearize(0.09),
                            g: linearize(0.10),
                            b: linearize(0.13),
                            a: 1.0,
                        }),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
            });

            pass.set_bind_group(0, &self.globals_bind_group, &[]);

            let mut bound_pipeline = None;
            let mut bound_image_group = None;

            for batch in &self.frame_batches {
                let (sv_start, sv_end) = batch.shape_v;
                let (si_start, si_end) = batch.shape_i;
                let (iv_start, iv_end) = batch.image_v;
                let (ii_start, ii_end) = batch.image_i;

                if sv_end > sv_start && si_end > si_start {
                    if bound_pipeline != Some(BoundPipeline::Shape) {
                        pass.set_pipeline(&self.shape_pipeline);
                        pass.set_vertex_buffer(0, self.shape_vertex_buffer.slice(..));
                        pass.set_index_buffer(
                            self.shape_index_buffer.slice(..),
                            wgpu::IndexFormat::Uint32,
                        );
                        bound_pipeline = Some(BoundPipeline::Shape);
                        bound_image_group = None;
                    }

                    pass.draw_indexed(si_start as u32..si_end as u32, 0, 0..1);
                }

                if iv_end > iv_start && ii_end > ii_start {
                    if bound_pipeline != Some(BoundPipeline::Image) {
                        pass.set_pipeline(&self.image_pipeline);
                        pass.set_vertex_buffer(0, self.image_vertex_buffer.slice(..));
                        pass.set_index_buffer(
                            self.image_index_buffer.slice(..),
                            wgpu::IndexFormat::Uint32,
                        );
                        bound_pipeline = Some(BoundPipeline::Image);
                        bound_image_group = None;
                    }

                    if bound_image_group != Some(batch.image_bind) {
                        let group = match batch.image_bind {
                            ImageBind::Glyph => &self.atlas_bind_group,
                            ImageBind::Gui => &self.image_bind_group,
                        };

                        pass.set_bind_group(1, group, &[]);
                        bound_image_group = Some(batch.image_bind);
                    }

                    pass.draw_indexed(ii_start as u32..ii_end as u32, 0, 0..1);
                }
            }
        }

        let bytes_per_pixel = 4u32;
        let unpadded = width * bytes_per_pixel;
        let padded = ((unpadded + 255) / 256) * 256;

        let readback = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("capture readback"),
            size: (padded * height) as u64,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });

        encoder.copy_texture_to_buffer(
            wgpu::TexelCopyTextureInfo {
                texture: &texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyBufferInfo {
                buffer: &readback,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded),
                    rows_per_image: Some(height),
                },
            },
            wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
        );

        self.queue.submit(Some(encoder.finish()));

        let slice = readback.slice(..);
        slice.map_async(wgpu::MapMode::Read, |_| {});
        let _ = self.device.poll(wgpu::PollType::wait_indefinitely());

        let mut pixels = vec![0u8; (width * height * bytes_per_pixel) as usize];

        let is_bgra = matches!(
            self.config.format,
            wgpu::TextureFormat::Bgra8Unorm | wgpu::TextureFormat::Bgra8UnormSrgb
        );

        {
            let view = slice.get_mapped_range();

            for row in 0..height {
                let source_start = (row * padded) as usize;
                let source_end = source_start + unpadded as usize;
                let target_start = (row * unpadded) as usize;
                let source = &view[source_start..source_end];
                let target = &mut pixels[target_start..target_start + unpadded as usize];

                if is_bgra {
                    for (dst, src) in target.chunks_exact_mut(4).zip(source.chunks_exact(4)) {
                        dst[0] = src[2];
                        dst[1] = src[1];
                        dst[2] = src[0];
                        dst[3] = src[3];
                    }
                } else {
                    target.copy_from_slice(source);
                }
            }
        }

        readback.unmap();

        let image = image::RgbaImage::from_raw(width, height, pixels)
            .ok_or_else(|| "failed to build image buffer".to_string())?;

        image
            .save(path)
            .map_err(|error| format!("failed to save {path}: {error}"))
    }

    fn upload_atlas(&mut self) {
        let size = (self.atlas.width(), self.atlas.height());

        if size != self.atlas_size {
            let texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("glyph atlas"),
                size: wgpu::Extent3d {
                    width: size.0,
                    height: size.1,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
                view_formats: &[],
            });
            let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
            self.atlas_bind_group = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("atlas bind group"),
                layout: &self.atlas_layout,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: wgpu::BindingResource::Sampler(&self.atlas_sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: wgpu::BindingResource::TextureView(&view),
                    },
                ],
            });
            self.atlas_texture = texture;
            self.atlas_size = size;
        }

        self.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &self.atlas_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            self.atlas.pixels(),
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(size.0 * 4),
                rows_per_image: Some(size.1),
            },
            wgpu::Extent3d {
                width: size.0,
                height: size.1,
                depth_or_array_layers: 1,
            },
        );
    }

    fn upload_images(&mut self) {
        let size = self.image_atlas.size();

        if size != self.image_texture_size {
            let texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("image atlas"),
                size: wgpu::Extent3d {
                    width: size,
                    height: size,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
                view_formats: &[],
            });
            let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
            self.image_bind_group = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("image atlas bind group"),
                layout: &self.atlas_layout,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: wgpu::BindingResource::Sampler(&self.atlas_sampler),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: wgpu::BindingResource::TextureView(&view),
                    },
                ],
            });
            self.image_texture = texture;
            self.image_texture_size = size;
        }

        self.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &self.image_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            self.image_atlas.pixels(),
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(size * 4),
                rows_per_image: Some(size),
            },
            wgpu::Extent3d {
                width: size,
                height: size,
                depth_or_array_layers: 1,
            },
        );
    }

    fn clip_bounds(&self, clip: Rect) -> [f32; 4] {
        [clip.x, clip.y, clip.right(), clip.bottom()]
    }

    fn push_quad_shadowed(&mut self, rect: Rect, color: Color, clip: Rect) {
        let base = self.shape_vertices.len() as u32;
        let clip = self.clip_bounds(clip);
        let corners = [
            (rect.x, rect.y),
            (rect.right(), rect.y),
            (rect.right(), rect.bottom()),
            (rect.x, rect.bottom()),
        ];

        for (x, y) in corners {
            self.shape_vertices.push(ShapeVertex {
                position: [x, y],
                color: color.to_rgba8(),
                clip,
            });
        }

        self.shape_indices
            .extend_from_slice(&[base, base + 1, base + 2, base, base + 2, base + 3]);
    }

    fn push_triangle(&mut self, points: [(f32, f32); 3], color: Color, clip: Rect) {
        let base = self.shape_vertices.len() as u32;
        let clip = self.clip_bounds(clip);

        for (x, y) in points {
            self.shape_vertices.push(ShapeVertex {
                position: [x, y],
                color: color.to_rgba8(),
                clip,
            });
        }

        self.shape_indices
            .extend_from_slice(&[base, base + 1, base + 2]);
    }

    fn push_polygon(&mut self, points: &[(f32, f32)], color: Color, stroke: f32, clip: Rect) {
        if points.len() < 3 {
            return;
        }

        if stroke > 0.0 {
            let mut closed = points.to_vec();
            closed.push(points[0]);
            self.push_polyline(&closed, color, stroke, clip);
            return;
        }

        // Fan triangulation: every shape the executor emits is convex.
        for index in 1..points.len() - 1 {
            self.push_triangle([points[0], points[index], points[index + 1]], color, clip);
        }
    }

    fn push_rect(&mut self, rect: Rect, color: Color, corners: Corners, stroke: f32, clip: Rect) {
        if rect.width <= 0.0 || rect.height <= 0.0 {
            return;
        }

        if stroke > 0.0 {
            let half = stroke / 2.0;
            let outer = rect;
            let inner = Rect::new(
                rect.x + stroke,
                rect.y + stroke,
                (rect.width - stroke * 2.0).max(0.0),
                (rect.height - stroke * 2.0).max(0.0),
            );

            self.push_polyline(
                &[
                    (outer.x, outer.y + half),
                    (outer.right(), outer.y + half),
                    (outer.right(), outer.bottom() - half),
                    (outer.x, outer.bottom() - half),
                    (outer.x, outer.y + half),
                ],
                color,
                stroke,
                clip,
            );

            let _ = inner;
            return;
        }

        if corners.is_zero() {
            self.push_quad_shadowed(rect, color, clip);
            return;
        }

        self.push_rounded_rect(rect, corners, color, clip);
    }

    /// Approximates rounded corners with a fan per corner.
    fn push_rounded_rect(&mut self, rect: Rect, corners: Corners, color: Color, clip: Rect) {
        let max_radius = rect.width.min(rect.height) / 2.0;
        let radius = |value: f32| value.clamp(0.0, max_radius);

        let segments = 8u32;

        // Center quad to fill the middle.
        self.push_quad_shadowed(
            Rect::new(
                rect.x,
                rect.y + radius(corners.top_left).max(radius(corners.top_right)),
                rect.width,
                rect.height
                    - radius(corners.top_left).max(radius(corners.top_right))
                    - radius(corners.bottom_left).max(radius(corners.bottom_right)),
            ),
            color,
            clip,
        );

        let corners_of = [
            (
                rect.x,
                rect.y,
                radius(corners.top_left),
                std::f32::consts::PI,
            ),
            (
                rect.right(),
                rect.y,
                radius(corners.top_right),
                1.5 * std::f32::consts::PI,
            ),
            (
                rect.right(),
                rect.bottom(),
                radius(corners.bottom_right),
                0.0,
            ),
            (
                rect.x,
                rect.bottom(),
                radius(corners.bottom_left),
                0.5 * std::f32::consts::PI,
            ),
        ];

        for (cx, cy, corner_radius, start) in corners_of {
            if corner_radius <= 0.5 {
                continue;
            }

            let center = match (cx == rect.x, cy == rect.y) {
                (true, true) => (cx + corner_radius, cy + corner_radius),
                (false, true) => (cx - corner_radius, cy + corner_radius),
                (false, false) => (cx - corner_radius, cy - corner_radius),
                (true, false) => (cx + corner_radius, cy - corner_radius),
            };

            let mut previous = None;

            for step in 0..=segments {
                let angle = start + (step as f32 / segments as f32) * (std::f32::consts::PI / 2.0);
                let point = (
                    center.0 + angle.cos() * corner_radius,
                    center.1 + angle.sin() * corner_radius,
                );

                if let Some(prev) = previous {
                    self.push_triangle([center, prev, point], color, clip);
                }

                previous = Some(point);
            }
        }
    }

    fn push_polyline(&mut self, points: &[(f32, f32)], color: Color, thickness: f32, clip: Rect) {
        if points.len() < 2 {
            return;
        }

        let half = (thickness / 2.0).max(0.5);

        for window in points.windows(2) {
            let (x1, y1) = window[0];
            let (x2, y2) = window[1];

            let dx = x2 - x1;
            let dy = y2 - y1;
            let length = (dx * dx + dy * dy).sqrt();

            if length <= f32::EPSILON {
                continue;
            }

            let nx = -dy / length * half;
            let ny = dx / length * half;

            let quad = [
                (x1 + nx, y1 + ny),
                (x2 + nx, y2 + ny),
                (x2 - nx, y2 - ny),
                (x1 - nx, y1 - ny),
            ];

            let base = self.shape_vertices.len() as u32;
            let clip_bounds = self.clip_bounds(clip);

            for (x, y) in quad {
                self.shape_vertices.push(ShapeVertex {
                    position: [x, y],
                    color: color.to_rgba8(),
                    clip: clip_bounds,
                });
            }

            self.shape_indices.extend_from_slice(&[
                base,
                base + 1,
                base + 2,
                base,
                base + 2,
                base + 3,
            ]);
        }
    }

    fn push_circle(
        &mut self,
        center: (f32, f32),
        radius: f32,
        color: Color,
        stroke: f32,
        clip: Rect,
    ) {
        if radius <= 0.0 {
            return;
        }

        let segments = ((radius * 1.5).clamp(12.0, 128.0)) as u32;

        if stroke > 0.0 {
            let mut ring = Vec::with_capacity(segments as usize + 1);

            for step in 0..=segments {
                let angle = step as f32 / segments as f32 * std::f32::consts::TAU;
                ring.push((
                    center.0 + angle.cos() * radius,
                    center.1 + angle.sin() * radius,
                ));
            }

            self.push_polyline(&ring, color, stroke, clip);
            return;
        }

        for step in 0..segments {
            let a0 = step as f32 / segments as f32 * std::f32::consts::TAU;
            let a1 = (step + 1) as f32 / segments as f32 * std::f32::consts::TAU;

            self.push_triangle(
                [
                    center,
                    (center.0 + a0.cos() * radius, center.1 + a0.sin() * radius),
                    (center.0 + a1.cos() * radius, center.1 + a1.sin() * radius),
                ],
                color,
                clip,
            );
        }
    }

    fn push_image(
        &mut self,
        region: crate::image_atlas::ImageRegion,
        rect: Rect,
        color: Color,
        _corners: Corners,
        clip: Rect,
    ) {
        let base = self.image_vertices.len() as u32;
        let clip_bounds = self.clip_bounds(clip);

        let corners = [
            (rect.x, rect.y, region.u0, region.v0),
            (rect.right(), rect.y, region.u1, region.v0),
            (rect.right(), rect.bottom(), region.u1, region.v1),
            (rect.x, rect.bottom(), region.u0, region.v1),
        ];

        for (x, y, u, v) in corners {
            self.image_vertices.push(ImageVertex {
                position: [x, y],
                uv: [u, v],
                color: color.to_rgba8(),
                clip: clip_bounds,
            });
        }

        self.image_indices
            .extend_from_slice(&[base, base + 1, base + 2, base, base + 2, base + 3]);
    }

    fn push_textured_quad(&mut self, quad: &GlyphQuad, clip: Rect) {
        let base = self.image_vertices.len() as u32;
        let clip_bounds = self.clip_bounds(clip);

        let corners = [
            (quad.x, quad.y, quad.u0, quad.v0),
            (quad.x + quad.width, quad.y, quad.u1, quad.v0),
            (quad.x + quad.width, quad.y + quad.height, quad.u1, quad.v1),
            (quad.x, quad.y + quad.height, quad.u0, quad.v1),
        ];

        for (x, y, u, v) in corners {
            self.image_vertices.push(ImageVertex {
                position: [x, y],
                uv: [u, v],
                color: quad.color.to_rgba8(),
                clip: clip_bounds,
            });
        }

        self.image_indices
            .extend_from_slice(&[base, base + 1, base + 2, base, base + 2, base + 3]);
    }
}

fn create_pipeline(
    device: &wgpu::Device,
    layout: &wgpu::PipelineLayout,
    shader: &wgpu::ShaderModule,
    buffers: &[wgpu::VertexBufferLayout<'_>],
    format: wgpu::TextureFormat,
    label: &str,
) -> (wgpu::RenderPipeline, ()) {
    let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
        label: Some(label),
        layout: Some(layout),
        vertex: wgpu::VertexState {
            module: shader,
            entry_point: Some("vs_main"),
            buffers,
            compilation_options: Default::default(),
        },
        fragment: Some(wgpu::FragmentState {
            module: shader,
            entry_point: Some("fs_main"),
            targets: &[Some(wgpu::ColorTargetState {
                format,
                blend: Some(wgpu::BlendState::ALPHA_BLENDING),
                write_mask: wgpu::ColorWrites::ALL,
            })],
            compilation_options: Default::default(),
        }),
        primitive: wgpu::PrimitiveState {
            topology: wgpu::PrimitiveTopology::TriangleList,
            ..Default::default()
        },
        depth_stencil: None,
        multisample: wgpu::MultisampleState::default(),
        multiview: None,
        cache: None,
    });

    (pipeline, ())
}

fn empty_frame_buffer(
    device: &wgpu::Device,
    label: &str,
    usage: wgpu::BufferUsages,
) -> wgpu::Buffer {
    device.create_buffer(&wgpu::BufferDescriptor {
        label: Some(label),
        size: 4,
        usage: usage | wgpu::BufferUsages::COPY_DST,
        mapped_at_creation: false,
    })
}

fn write_frame_buffer(
    device: &wgpu::Device,
    queue: &wgpu::Queue,
    buffer: &mut wgpu::Buffer,
    data: &[u8],
    label: &str,
    usage: wgpu::BufferUsages,
) {
    if data.is_empty() {
        return;
    }

    let required = data.len() as u64;
    if buffer.size() < required {
        *buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(label),
            size: required.next_power_of_two(),
            usage: usage | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
    }

    queue.write_buffer(buffer, 0, data);
}

/// Converts an sRGB channel (0-1) to linear, matching the shader's conversion so
/// the clear color lands in the framebuffer with the authored value.
fn linearize(channel: f32) -> f64 {
    let channel = channel.clamp(0.0, 1.0) as f64;

    if channel <= 0.04045 {
        channel / 12.92
    } else {
        ((channel + 0.055) / 1.055).powf(2.4)
    }
}

fn intersect(a: Rect, b: Rect) -> Rect {
    let x = a.x.max(b.x);
    let y = a.y.max(b.y);
    let right = a.right().min(b.right());
    let bottom = a.bottom().min(b.bottom());

    Rect::new(x, y, (right - x).max(0.0), (bottom - y).max(0.0))
}
