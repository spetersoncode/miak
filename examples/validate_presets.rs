// Validate that every preset's WGSL parses cleanly with the prelude.
// Run with: `cargo run --example validate_presets`
//
// This duplicates a small slice of `src/preset.rs` (param/inputs header
// generation) on purpose — keeping the validator independent of the
// runtime crate means it stays usable even if the renderer is mid-refactor.

use std::collections::BTreeMap;
use std::path::Path;

const PRELUDE: &str = include_str!("../shaders/prelude.wgsl");

#[derive(serde::Deserialize)]
struct Manifest {
    name: String,
    #[serde(default)]
    params: BTreeMap<String, f32>,
    #[serde(default)]
    passes: Vec<PassDef>,
}

#[derive(serde::Deserialize)]
struct PassDef {
    shader: String,
    #[serde(default)]
    inputs: Vec<String>,
}

fn sanitize(name: &str) -> String {
    name.chars()
        .map(|c| if c.is_ascii_alphanumeric() || c == '_' { c } else { '_' })
        .collect()
}

fn build_source(manifest: &Manifest, dir: &Path, pass: &PassDef) -> std::io::Result<String> {
    let mut params_header = String::new();
    for (i, name) in manifest.params.keys().enumerate() {
        let slot = i / 4;
        let comp = ["x", "y", "z", "w"][i % 4];
        params_header.push_str(&format!(
            "fn p_{n}() -> f32 {{ return user_params.values[{slot}].{comp}; }}\n",
            n = sanitize(name),
        ));
    }
    let mut inputs_header = String::new();
    if !pass.inputs.is_empty() {
        inputs_header.push_str("@group(1) @binding(0) var input_sampler: sampler;\n");
        for (i, n) in pass.inputs.iter().enumerate() {
            inputs_header.push_str(&format!(
                "@group(1) @binding({}) var input_{}: texture_2d<f32>;\n",
                i + 1,
                sanitize(n),
            ));
        }
    }
    let user = std::fs::read_to_string(dir.join(&pass.shader))?;
    Ok(format!("{PRELUDE}\n{inputs_header}\n{params_header}\n{user}"))
}

fn main() -> std::io::Result<()> {
    let presets_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("presets");
    let shaders_dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("shaders");
    let mut total = 0usize;
    let mut failed = 0usize;

    // Standalone shaders (overlay) — these aren't part of any preset but ship
    // with the binary, so a regression here breaks every run.
    for name in ["overlay.wgsl"] {
        let path = shaders_dir.join(name);
        let src = std::fs::read_to_string(&path)?;
        total += 1;
        match naga::front::wgsl::parse_str(&src) {
            Ok(_) => println!("OK  {name}"),
            Err(e) => {
                failed += 1;
                println!("ERR {name}:\n{}", e.emit_to_string(&src));
            }
        }
    }

    let mut entries: Vec<_> = std::fs::read_dir(&presets_dir)?
        .filter_map(|e| e.ok())
        .filter(|e| e.path().is_dir())
        .collect();
    entries.sort_by_key(|e| e.file_name());

    for entry in entries {
        let dir = entry.path();
        let manifest_path = dir.join("preset.toml");
        if !manifest_path.exists() {
            continue;
        }
        let txt = std::fs::read_to_string(&manifest_path)?;
        let manifest: Manifest = match toml::from_str(&txt) {
            Ok(m) => m,
            Err(e) => {
                println!("ERR {}: parse preset.toml: {e}", dir.display());
                failed += 1;
                continue;
            }
        };
        for (pi, pass) in manifest.passes.iter().enumerate() {
            total += 1;
            let source = match build_source(&manifest, &dir, pass) {
                Ok(s) => s,
                Err(e) => {
                    println!("ERR {} pass {pi}: read shader: {e}", manifest.name);
                    failed += 1;
                    continue;
                }
            };
            match naga::front::wgsl::parse_str(&source) {
                Ok(_) => println!("OK  {} pass {pi} ({})", manifest.name, pass.shader),
                Err(e) => {
                    failed += 1;
                    println!(
                        "ERR {} pass {pi} ({}):\n{}",
                        manifest.name,
                        pass.shader,
                        e.emit_to_string(&source),
                    );
                }
            }
        }
    }
    println!("---\n{} / {} passes parsed cleanly", total - failed, total);
    if failed > 0 {
        std::process::exit(1);
    }
    Ok(())
}
