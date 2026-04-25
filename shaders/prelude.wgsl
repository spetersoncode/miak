// miak prelude — auto-prepended to every preset shader.
// This struct is the audio→shader contract. Do not change layout without
// bumping a version; new fields go at the end of `bands`/`attacks` or as
// new vec4s. Rust side: src/uniforms.rs#Globals.

struct Globals {
  resolution: vec2<f32>,
  time: f32,
  dt: f32,
  // x=bass, y=mid, z=treble, w=level — slow-smoothed (~180ms release)
  bands: vec4<f32>,
  // x=bass_attack, y=mid_attack, z=treble_attack, w=beat — fast-smoothed + beat pulse
  attacks: vec4<f32>,
};

@group(0) @binding(0) var<uniform> g: Globals;

// Ergonomic accessors. Authors write `bass()` / `beat()` etc.
fn bass() -> f32 { return g.bands.x; }
fn mid() -> f32 { return g.bands.y; }
fn treble() -> f32 { return g.bands.z; }
fn level() -> f32 { return g.bands.w; }
fn bass_attack() -> f32 { return g.attacks.x; }
fn mid_attack() -> f32 { return g.attacks.y; }
fn treble_attack() -> f32 { return g.attacks.z; }
fn beat() -> f32 { return g.attacks.w; }

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

// Fullscreen triangle. Presets get full-screen UV in `in.uv`.
@vertex
fn vs_main(@builtin(vertex_index) idx: u32) -> VsOut {
  var p = array<vec2<f32>, 3>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>( 3.0, -1.0),
    vec2<f32>(-1.0,  3.0),
  );
  let xy = p[idx];
  var out: VsOut;
  out.pos = vec4<f32>(xy, 0.0, 1.0);
  var uv = (xy + vec2<f32>(1.0, 1.0)) * 0.5;
  uv.y = 1.0 - uv.y;
  out.uv = uv;
  return out;
}
