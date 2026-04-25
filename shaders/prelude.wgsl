// miak prelude — auto-prepended to every preset shader.
// Audio→shader contract. Do not change layout without bumping a version;
// new fields go at the end of `bands`/`attacks`/`extras` or as new vec4s.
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
  // x=preset_time (seconds since current preset loaded; resets on cycle so
  //                sin(preset_time()*…) lands at a clean phase every switch),
  // y=beat_phase ∈ [0,1) (fraction of current beat elapsed; snaps to 0 on each onset),
  // z=bpm (smoothed tempo estimate; defaults to 120 until detector locks),
  // w=centroid ∈ [0,1] (0=bass-heavy, 1=treble-heavy — quick "audio brightness" knob)
  extras: vec4<f32>,
};

struct UserParams {
  values: array<vec4<f32>, 4>,
};

@group(0) @binding(0) var<uniform> g: Globals;
@group(0) @binding(1) var spectrum: texture_1d<f32>;
@group(0) @binding(2) var<uniform> user_params: UserParams;

const PI: f32 = 3.141592653589793;
const TAU: f32 = 6.283185307179586;

// Audio band accessors. Slow-smoothed (~180ms release).
fn bass() -> f32 { return g.bands.x; }
fn mid() -> f32 { return g.bands.y; }
fn treble() -> f32 { return g.bands.z; }
fn level() -> f32 { return g.bands.w; }
// Fast-smoothed envelopes + beat pulse (~50ms release).
fn bass_attack() -> f32 { return g.attacks.x; }
fn mid_attack() -> f32 { return g.attacks.y; }
fn treble_attack() -> f32 { return g.attacks.z; }
fn beat() -> f32 { return g.attacks.w; }
// Per-preset local time. Use this instead of g.time for any animation that
// should start at a clean phase when the preset is first shown.
fn preset_time() -> f32 { return g.extras.x; }
// Beat phase: monotonic 0→1 between detected beats; snaps to 0 on each onset.
// `sin(TAU * beat_phase())` is the canonical 1-bar oscillator.
fn beat_phase() -> f32 { return g.extras.y; }
// Smoothed BPM. Defaults to 120 before the detector locks; clamped 50..200.
fn bpm() -> f32 { return g.extras.z; }
// Spectral centroid in [0,1]. 0 = bass-heavy, 1 = treble-heavy. Cheap, stable
// "brightness of the music" — good hue driver for whole-frame presets.
fn centroid() -> f32 { return g.extras.w; }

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

// ---- coordinate primitives ----------------------------------------------
// Centered, aspect-corrected UV: (0,0) at center; x ranges ±aspect/2, y ±0.5.
// Use this for any radial/distance work so circles stay round.
fn aspect_uv(uv: vec2<f32>) -> vec2<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  return (uv - vec2<f32>(0.5)) * vec2<f32>(aspect, 1.0);
}
// Polar: returns (r, theta). theta in (-PI, PI] from atan2.
fn polar(p: vec2<f32>) -> vec2<f32> {
  return vec2<f32>(length(p), atan2(p.y, p.x));
}
// 2D rotation matrix.
fn rot2(theta: f32) -> mat2x2<f32> {
  let s = sin(theta);
  let c = cos(theta);
  return mat2x2<f32>(c, -s, s, c);
}

// ---- color primitives ---------------------------------------------------
// Inigo Quilez cosine palette with the safe d=(0,0.33,0.67) defaults. The
// three channels are 120° out of phase, which gives a wide, saturated hue
// sweep across t — the d=(0, 0.10, 0.20) variant looks washed out, see
// presets/README.md.
fn palette(t: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5);
  let b = vec3<f32>(0.5);
  let c = vec3<f32>(1.0);
  let d = vec3<f32>(0.0, 0.33, 0.67);
  return a + b * cos(TAU * (c * t + d));
}
// Brightness-modulated convenience: palette(t) scaled by (0.4 + v*0.8).
fn palette_v(t: f32, v: f32) -> vec3<f32> {
  return palette(t) * (0.4 + v * 0.8);
}
// Inline Reinhard tonemap. Use on any peaky body (sum of glow+arcs+sparks)
// before writing to the sRGB framebuffer so peaks roll off instead of
// clipping to white.
fn reinhard(c: vec3<f32>) -> vec3<f32> {
  return c / (vec3<f32>(1.0) + c);
}

// ---- noise / hash primitives --------------------------------------------
fn hash21(p: vec2<f32>) -> f32 {
  return fract(sin(dot(p, vec2<f32>(127.1, 311.7))) * 43758.5453);
}
// Smooth value noise on a unit grid. Returns roughly [0,1].
fn value_noise2(p: vec2<f32>) -> f32 {
  let i = floor(p);
  let f = fract(p);
  let u = f * f * (vec2<f32>(3.0) - 2.0 * f);
  let a = hash21(i);
  let b = hash21(i + vec2<f32>(1.0, 0.0));
  let c = hash21(i + vec2<f32>(0.0, 1.0));
  let d = hash21(i + vec2<f32>(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
// 4-octave fbm. Tuned defaults (lacunarity=2, gain=0.5).
fn fbm2(p_in: vec2<f32>) -> f32 {
  var p = p_in;
  var amp = 0.5;
  var sum = 0.0;
  for (var i = 0; i < 4; i = i + 1) {
    sum = sum + amp * value_noise2(p);
    p = p * 2.0;
    amp = amp * 0.5;
  }
  return sum;
}

// ---- sparkles -----------------------------------------------------------
// Coarse-grid Gaussian sparks summed over a 3×3 neighborhood so blobs cross
// cell edges without square clipping. `n` ≈ # blobs across the screen.
// `gate` ∈ [0,1] is the threshold above which a cell lights — 0.82 ≈ 18%
// density. Multiply by an audio band to gate visibility; multiply by a
// palette color for tinted sparkles.
fn sparks(uv: vec2<f32>, n: f32, gate: f32) -> f32 {
  let base = floor(uv * n);
  var s = 0.0;
  for (var dy = -1; dy <= 1; dy = dy + 1) {
    for (var dx = -1; dx <= 1; dx = dx + 1) {
      let cv = base + vec2<f32>(f32(dx), f32(dy));
      let cuv = (cv + vec2<f32>(0.5)) / n;
      let h = hash21(cv);
      let lit = step(gate, h);
      let twinkle = 0.5 + 0.5 * sin(g.time * (4.0 + h * 7.0) + h * 31.4);
      let d = (uv - cuv) * n;
      s = s + exp(-dot(d, d) * 6.0) * lit * twinkle;
    }
  }
  return s;
}

// ---- 2D SDFs ------------------------------------------------------------
// Signed distance fields: <0 inside, >0 outside. Use with smoothstep for
// soft edges, e.g. `1.0 - smoothstep(0.0, 0.01, sdf_circle(p, 0.3))`.
fn sdf_circle(p: vec2<f32>, r: f32) -> f32 {
  return length(p) - r;
}
fn sdf_ring(p: vec2<f32>, r: f32, w: f32) -> f32 {
  return abs(length(p) - r) - w * 0.5;
}
fn sdf_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
  let pa = p - a;
  let ba = b - a;
  let h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
  return length(pa - ba * h);
}

// ---- Vertex shader (fullscreen triangle) --------------------------------
struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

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
