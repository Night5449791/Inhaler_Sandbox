//! Inhaler host: embeds Luau and renders `Drawing` objects plus script-created
//! GUIs with wgpu.

pub mod bindings;
pub mod drawing;
pub mod fs;
pub mod gpu;
pub mod gui;
pub mod image_atlas;
pub mod instance;
pub mod math;
pub mod net;
pub mod roblox_api;
pub mod scene;
pub mod text;
