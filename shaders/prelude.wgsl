// miak prelude — auto-prepended to every preset shader.
// Audio→shader contract. Do not change layout without bumping a version;
// new fields go at the end of `bands`/`attacks` or as new vec4s.
// Rust side: src/uniforms.rs#Globals, src/features.rs#SPECTRUM_BINS.
//
// Bindings on @group(0):
//   0: Globals uniform
//   1: spectrum (texture_1d<f32>, 256 log-spaced bins, 20 Hz → Nyquist)
//   2: UserParams uniform (per-preset float knobs from preset.toml [params])

struct Globals {
  resolution: vec2<f32>,
  time: f32,
  dt: f32,
  // x=bass, y=mid, z=treble, w=level — slow-smoothed (~180ms release)
  bands: vec4<f32>,
  // x=bass_attack, y=mid_attack, z=treble_attack, w=beat — fast-smoothed + beat pulse
  attacks: vec4<f32>,
};

struct UserParams {
  values: array<vec4<f32>, 4>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(1) var spectrum: texture_1d<f32>;
@group(0) @binding(2) var<uniform> user_params: UserParams;

// Ergonomic accessors. Authors write `bass()` / `beat()` etc.
fn bass() -> f32 { return g.bands.x; }
fn mid() -> f32 { return g.bands.y; }
fn treble() -> f32 { return g.bands.z; }
fn level() -> f32 { return g.bands.w; }
fn bass_attack() -> f32 { return g.attacks.x; }
fn mid_attack() -> f32 { return g.attacks.y; }
fn treble_attack() -> f32 { return g.attacks.z; }
fn beat() -> f32 { return g.attacks.w; }

// spec(t) samples the log-spaced spectrum at t in [0,1] with manual linear
// interpolation between bins. t=0 ≈ 20 Hz, t=1 ≈ Nyquist.
// Return is clamped to [0,1]: shader authors can rely on this contract
// (e.g. `0.6 + spec(r) * 2.5` has a known upper bound). Raw values can run
// >1 on dense or peak-heavy material — saturating is the desired behavior.
fn spec(t: f32) -> f32 {
  let n = 256.0;
  let scaled = clamp(t, 0.0, 1.0) * (n - 1.0);
  let i0 = i32(floor(scaled));
  let i1 = min(i0 + 1, i32(n) - 1);
  let frac = scaled - f32(i0);
  let a = textureLoad(spectrum, i0, 0).r;
  let b = textureLoad(spectrum, i1, 0).r;
  return clamp(mix(a, b, frac), 0.0, 1.0);
}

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
