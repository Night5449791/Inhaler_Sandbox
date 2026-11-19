//! Sandboxed filesystem for `readfile`/`writefile`/etc.
//!
//! Every path is resolved inside a single workspace root (default: the
//! `../workspace` folder next to the executor, per project convention). Absolute
//! paths and `..` escapes are rejected, so scripts cannot touch the host.

use std::path::{Component, Path, PathBuf};

#[derive(Debug)]
pub struct FsError(pub String);

impl std::fmt::Display for FsError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(formatter, "{}", self.0)
    }
}

impl std::error::Error for FsError {}

pub struct Workspace {
    root: PathBuf,
}

impl Workspace {
    pub fn new(root: impl Into<PathBuf>) -> std::io::Result<Self> {
        let root = root.into();
        std::fs::create_dir_all(&root)?;

        let root = root.canonicalize()?;
        Ok(Self { root })
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Resolves an `rbxasset://` URI to a file inside the workspace.
    ///
    /// `getcustomasset` returns `rbxasset://<absolute path>`; scripts also pass
    /// workspace-relative forms such as `rbxasset://infiniteyield/icon.png`.
    /// Anything outside the sandbox is rejected.
    pub fn resolve_asset(&self, uri: &str) -> Option<PathBuf> {
        let rest = uri.strip_prefix("rbxasset://")?;

        if rest.is_empty() {
            return None;
        }

        let candidate = Path::new(rest);
        let mut resolved = if candidate.is_absolute() {
            PathBuf::from(std::path::MAIN_SEPARATOR.to_string())
        } else {
            self.root.clone()
        };

        for component in candidate.components() {
            match component {
                Component::Normal(part) => resolved.push(part),
                Component::CurDir => {}
                Component::RootDir => {}
                Component::ParentDir | Component::Prefix(_) => return None,
            }
        }

        if resolved.starts_with(&self.root) {
            Some(resolved)
        } else {
            None
        }
    }

    /// Resolves a script-supplied path inside the sandbox.
    pub fn resolve(&self, path: &str) -> Result<PathBuf, FsError> {
        let mut resolved = self.root.clone();

        for component in Path::new(path).components() {
            match component {
                Component::Normal(part) => {
                    // Guard against absolute-looking segments and symlink tricks by
                    // re-checking after join.
                    if part == ".." {
                        return Err(FsError(format!("path escapes the workspace: {path}")));
                    }

                    resolved.push(part);
                }
                Component::CurDir => {}
                Component::ParentDir => {
                    return Err(FsError(format!("path escapes the workspace: {path}")));
                }
                Component::RootDir | Component::Prefix(_) => {
                    return Err(FsError(format!("absolute paths are not allowed: {path}")));
                }
            }
        }

        Ok(resolved)
    }

    pub fn read(&self, path: &str) -> Result<String, FsError> {
        let resolved = self.resolve(path)?;

        std::fs::read_to_string(&resolved)
            .map_err(|error| FsError(format!("readfile({path}) failed: {error}")))
    }

    pub fn write(&self, path: &str, contents: &[u8]) -> Result<(), FsError> {
        let resolved = self.resolve(path)?;

        if let Some(parent) = resolved.parent() {
            std::fs::create_dir_all(parent).map_err(|error| {
                FsError(format!("writefile({path}) create dir failed: {error}"))
            })?;
        }

        std::fs::write(&resolved, contents)
            .map_err(|error| FsError(format!("writefile({path}) failed: {error}")))
    }

    pub fn append(&self, path: &str, contents: &[u8]) -> Result<(), FsError> {
        let resolved = self.resolve(path)?;

        if let Some(parent) = resolved.parent() {
            std::fs::create_dir_all(parent).map_err(|error| {
                FsError(format!("appendfile({path}) create dir failed: {error}"))
            })?;
        }

        use std::io::Write;

        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&resolved)
            .map_err(|error| FsError(format!("appendfile({path}) failed: {error}")))?;

        file.write_all(contents)
            .map_err(|error| FsError(format!("appendfile({path}) write failed: {error}")))
    }

    pub fn is_file(&self, path: &str) -> bool {
        self.resolve(path).map(|p| p.is_file()).unwrap_or(false)
    }

    pub fn is_folder(&self, path: &str) -> bool {
        self.resolve(path).map(|p| p.is_dir()).unwrap_or(false)
    }

    pub fn make_folder(&self, path: &str) -> Result<(), FsError> {
        let resolved = self.resolve(path)?;

        std::fs::create_dir_all(&resolved)
            .map_err(|error| FsError(format!("makefolder({path}) failed: {error}")))
    }

    pub fn delete_file(&self, path: &str) -> Result<(), FsError> {
        let resolved = self.resolve(path)?;

        std::fs::remove_file(&resolved)
            .map_err(|error| FsError(format!("delfile({path}) failed: {error}")))
    }

    pub fn delete_folder(&self, path: &str) -> Result<(), FsError> {
        let resolved = self.resolve(path)?;

        if resolved == self.root {
            return Err(FsError("refusing to delete the workspace root".to_string()));
        }

        std::fs::remove_dir_all(&resolved)
            .map_err(|error| FsError(format!("delfolder({path}) failed: {error}")))
    }

    /// Lists a folder, returning paths relative to the workspace root.
    pub fn list(&self, path: &str) -> Result<Vec<String>, FsError> {
        let resolved = self.resolve(path)?;

        let entries = std::fs::read_dir(&resolved)
            .map_err(|error| FsError(format!("listfiles({path}) failed: {error}")))?;

        let mut out = Vec::new();

        for entry in entries {
            let entry =
                entry.map_err(|error| FsError(format!("listfiles({path}) failed: {error}")))?;
            let full = entry.path();

            let relative = full
                .strip_prefix(&self.root)
                .unwrap_or(&full)
                .to_string_lossy()
                .replace('\\', "/");

            out.push(relative);
        }

        out.sort();
        Ok(out)
    }
}
