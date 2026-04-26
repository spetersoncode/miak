use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, anyhow};
use serde::Deserialize;

use crate::uniforms::MAX_USER_PARAMS;

#[derive(Debug, Deserialize)]
pub struct PresetManifest {
    pub name: String,
    #[serde(default)]
    pub passes: Vec<PassDef>,
    /// Named float knobs, alphabetical order = packed slot order.
    /// Surfaced as `p_<name>()` accessors in WGSL when non-empty.
    #[serde(default)]
    pub params: BTreeMap<String, f32>,
}

#[derive(Debug, Deserialize)]
pub struct PassDef {
    pub shader: String,
    #[serde(default)]
    pub entry: Option<String>,
    #[serde(default = "default_output")]
    pub output: String,
    #[serde(default)]
    pub inputs: Vec<String>,
}

fn default_output() -> String {
    "screen".into()
}

pub struct LoadedPreset {
    pub name: String,
    pub passes: Vec<LoadedPass>,
    pub params: [f32; MAX_USER_PARAMS],
}

pub struct LoadedPass {
    pub source: String,
    pub entry: String,
    pub output: String,
    pub inputs: Vec<String>,
}

const PRELUDE: &str = include_str!("../shaders/prelude.wgsl");

pub fn load_preset(dir: &Path) -> Result<LoadedPreset> {
    let manifest_path = dir.join("preset.toml");
    let txt = std::fs::read_to_string(&manifest_path)
        .with_context(|| format!("read {}", manifest_path.display()))?;
    let manifest: PresetManifest = toml::from_str(&txt).context("parse preset.toml")?;

    if manifest.params.len() > MAX_USER_PARAMS {
        return Err(anyhow!(
            "preset {} has {} params, max is {}",
            manifest.name,
            manifest.params.len(),
            MAX_USER_PARAMS
        ));
    }

    let mut params = [0.0_f32; MAX_USER_PARAMS];
    let mut params_header = String::new();
    if !manifest.params.is_empty() {
        for (i, (name, val)) in manifest.params.iter().enumerate() {
            params[i] = *val;
            let slot = i / 4;
            let comp = ["x", "y", "z", "w"][i % 4];
            params_header.push_str(&format!(
                "fn p_{ident}() -> f32 {{ return user_params.values[{slot}].{comp}; }}\n",
                ident = sanitize(name),
            ));
        }
    }

    let mut passes = Vec::new();
    for p in &manifest.passes {
        let shader_path = dir.join(&p.shader);
        let user = std::fs::read_to_string(&shader_path)
            .with_context(|| format!("read {}", shader_path.display()))?;
        let inputs_header = generate_inputs_header(&p.inputs);
        let source = format!("{PRELUDE}\n{inputs_header}\n{params_header}\n{user}");
        let entry = p.entry.clone().unwrap_or_else(|| "fs_main".into());
        passes.push(LoadedPass {
            source,
            entry,
            output: p.output.clone(),
            inputs: p.inputs.clone(),
        });
    }
    Ok(LoadedPreset {
        name: manifest.name,
        passes,
        params,
    })
}

fn generate_inputs_header(inputs: &[String]) -> String {
    if inputs.is_empty() {
        return String::new();
    }
    let mut s = String::from("@group(1) @binding(0) var input_sampler: sampler;\n");
    for (i, name) in inputs.iter().enumerate() {
        let ident = sanitize(name);
        s.push_str(&format!(
            "@group(1) @binding({}) var input_{ident}: texture_2d<f32>;\n",
            i + 1
        ));
    }
    s
}

fn sanitize(name: &str) -> String {
    name.chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect()
}

pub fn list_preset_dirs(root: &Path) -> Result<Vec<PathBuf>> {
    let mut entries: Vec<_> = std::fs::read_dir(root)
        .with_context(|| format!("read {}", root.display()))?
        .filter_map(|e| e.ok())
        .filter(|e| e.path().is_dir())
        .collect();
    entries.sort_by_key(|e| e.file_name());
    Ok(entries.into_iter().map(|e| e.path()).collect())
}

pub fn pick_initial_idx(paths: &[PathBuf], requested: Option<&str>) -> usize {
    if let Some(name) = requested.filter(|s| !s.is_empty()) {
        if let Some(i) = paths
            .iter()
            .position(|p| p.file_name().map(|n| n == name).unwrap_or(false))
        {
            return i;
        }
        log::warn!("preset \"{name}\" not found, defaulting to first");
    }
    0
}
