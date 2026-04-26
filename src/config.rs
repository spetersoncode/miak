// User-facing configuration. Lives at $XDG_CONFIG_HOME/miak/miak.toml
// (resolved via the `directories` crate so it picks the right OS path).
//
// Precedence at runtime: env vars > miak.toml > built-in defaults. main.rs
// applies env overrides after `Config::load_or_seed` returns.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use directories::ProjectDirs;
use include_dir::{Dir, include_dir};
use serde::{Deserialize, Serialize};

static EMBEDDED_PRESETS: Dir<'_> = include_dir!("$CARGO_MANIFEST_DIR/presets");

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
#[serde(default)]
pub struct Config {
    pub audio: AudioConfig,
    pub playback: PlaybackConfig,
    pub overlay: OverlayConfig,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(default)]
pub struct AudioConfig {
    /// "auto" (Linux: try PipeWire then fall back to cpal) or "cpal".
    pub backend: String,
    /// Substring matched against input device names. Empty = system default.
    pub device: String,
}

impl Default for AudioConfig {
    fn default() -> Self {
        Self {
            backend: "auto".into(),
            device: String::new(),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(default)]
pub struct PlaybackConfig {
    pub auto_advance_secs: f32,
    /// Preset directory name to start with. Empty = the first preset
    /// (alphabetical) and an immediate random shuffle once auto-advance fires.
    pub start_preset: String,
}

impl Default for PlaybackConfig {
    fn default() -> Self {
        Self {
            auto_advance_secs: 15.0,
            start_preset: String::new(),
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(default)]
pub struct OverlayConfig {
    pub show_name: bool,
    pub show_spectrum: bool,
}

impl Default for OverlayConfig {
    fn default() -> Self {
        Self {
            show_name: false,
            show_spectrum: false,
        }
    }
}

pub struct Paths {
    pub config_file: PathBuf,
    pub presets_dir: PathBuf,
}

pub fn paths() -> Result<Paths> {
    // Qualifier+org are deliberately empty — on Linux this gives ~/.config/miak,
    // which is what users expect for a single-author project.
    let dirs = ProjectDirs::from("", "", "miak")
        .context("could not determine config directory (no $HOME?)")?;
    let config_dir = dirs.config_dir().to_path_buf();
    Ok(Paths {
        config_file: config_dir.join("miak.toml"),
        presets_dir: config_dir.join("presets"),
    })
}

pub fn load_or_seed(path: &Path) -> Result<Config> {
    if !path.exists() {
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("create {}", parent.display()))?;
        }
        let cfg = Config::default();
        let toml = toml::to_string_pretty(&cfg).context("serialize default config")?;
        std::fs::write(path, toml).with_context(|| format!("write {}", path.display()))?;
        log::info!("wrote default config to {}", path.display());
        return Ok(cfg);
    }
    let txt =
        std::fs::read_to_string(path).with_context(|| format!("read {}", path.display()))?;
    let cfg: Config = toml::from_str(&txt).context("parse miak.toml")?;
    Ok(cfg)
}

/// Copy embedded presets into `target` if the directory does not already
/// exist. Users can blow away the directory to re-seed, or edit individual
/// presets (the file watcher hot-reloads them).
pub fn seed_presets_if_missing(target: &Path) -> Result<()> {
    if target.exists() {
        return Ok(());
    }
    std::fs::create_dir_all(target).with_context(|| format!("create {}", target.display()))?;
    EMBEDDED_PRESETS
        .extract(target)
        .with_context(|| format!("extract embedded presets to {}", target.display()))?;
    log::info!("seeded {} presets to {}", EMBEDDED_PRESETS.dirs().count(), target.display());
    Ok(())
}
