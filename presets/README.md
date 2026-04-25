# Preset design tips

Practical lessons from auditing the starter presets. Read this before writing
a new one — most of these came from fixing visible artifacts.

## Avoid quantized / pixel-grid patterns

- **Don't** use `hash2(floor(uv * N))` for flow fields. The `floor` quantizes
  the noise into visible 1/N-screen cells with hard boundaries.
- **Don't** use `sin(uv.x * N) * sin(uv.y * N)` as a sparkle/grid pattern at
  high N. Once `N` approaches the fragment frequency it moirés.
- **Do** use sums of out-of-phase trig for smooth flow fields:
  ```wgsl
  let a = sin(p.y + t * 0.13) + 0.5 * sin(p.y * 2.3 - t * 0.21);
  let b = cos(p.x + t * 0.17) + 0.5 * cos(p.x * 2.7 + t * 0.11);
  let dir = normalize(vec2<f32>(a, b));
  ```
- **Do** use the soft-Gaussian sparks pattern for dotted/sparkle effects (see
  Reusable primitives below).

## Mind the dynamic range

- Direct-to-`screen` presets write into an sRGB framebuffer that clips at 1.0.
  If your `v = body + glow + ...` peaks above 1, use an inline Reinhard
  tonemap so peaks roll off instead of going white:
  ```wgsl
  let raw = palette(hue, v);
  let mapped = raw / (vec3<f32>(1.0) + raw);
  ```
- Two-pass presets with an HDR feedback buffer (`Rgba16Float`) and a Reinhard
  blit pass already get this for free — see `tunnel/blit.wgsl`.

## Folded / symmetric coordinates

- After folding `theta` into a wedge (`k = floor(...)`, mirror odd wedges),
  every per-fragment quantity downstream must be a function of
  `(r, folded_theta)` only. **Anything that depends on `k`** (or the unfolded
  theta) produces a visible hard line at the wedge boundary — including
  innocent-looking terms like `+ k * 0.137` added to a hue.
- Test by setting `segments = 2` or `4`: discontinuities are obvious.

## Where you put audio drives shapes the look

- **Whole-frame** modulation (density, brightness floor, hue offset, layer
  phase) reads as motion/breath/color shift across the entire image. This is
  the right place for plasma-style smooth-wave presets.
- **Radial** modulation (`spec(r)`, `exp(-r * k) * bass()`, ring radii driven
  by audio) creates a centerpiece — peaks pulse outward from the middle.
  Right for kaleidoscope, tunnel, anything with a focal point.
- Mixing the two unintentionally makes a plasma feel like a kaleidoscope.
  Pick one mode per preset and commit.

## Color palettes (Iñigo Quílez cosine palette)

```wgsl
fn palette(t: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.33, 0.67);  // <-- the important knob
  return a + b * cos(6.2831 * (c * t + d));
}
```

- `d = (0.0, 0.33, 0.67)` — three channels 120° out of phase. Vivid hue
  sweep, the safe default.
- `d = (0.0, 0.10, 0.20)` — channels nearly in phase. Sweeps brightness more
  than hue; result looks washed out. Avoid unless you specifically want a
  monochrome breathing palette.
- See https://iquilezles.org/articles/palettes/ for tuning intuition.

## Reusable primitives

### Soft Gaussian sparks

Coarse grid with per-cell hashed gating; sums a 3×3 neighborhood so blobs
cross cell edges cleanly (no square clipping). Drop-in for any "sparkle"
that used to be a pixel-grid checkerboard.

```wgsl
fn cell_hash(c: vec2<f32>) -> f32 {
  return fract(sin(dot(c, vec2<f32>(127.1, 311.7))) * 43758.5453);
}

let grid_n = 24.0;            // coarser = bigger, sparser dots
let base = floor(uv * grid_n);
var spark = 0.0;
for (var dy = -1; dy <= 1; dy = dy + 1) {
  for (var dx = -1; dx <= 1; dx = dx + 1) {
    let cv  = base + vec2<f32>(f32(dx), f32(dy));
    let cuv = (cv + vec2<f32>(0.5)) / grid_n;
    let h   = cell_hash(cv);
    let gate    = step(0.82, h);                                 // ~18% of cells light
    let twinkle = 0.5 + 0.5 * sin(t * (4.0 + h * 7.0) + h * 31.4);
    let d    = (uv - cuv) * grid_n;
    let blob = exp(-dot(d, d) * 6.0);                            // Gaussian falloff
    spark = spark + blob * gate * twinkle;
  }
}
```

### Drifting feature radii

Lock a feature like a ring to a slowly-moving radius rather than a fixed
constant — pure constants make the eye notice the static structure.

```wgsl
let r0 = 0.20 + 0.06 * sin(g.time * 0.4 + bass() * 1.2);
let arc = exp(-(r - r0) * (r - r0) * 64.0);
```

## Calibration

- Audio-driven gains and thresholds are tuned for the PipeWire
  `STREAM_CAPTURE_SINK` monitor signal (full digital amplitude). cpal mic
  fallback is quieter — expect peaks to feel weaker on that path.
- Validate any new gain across **at least 2–3 musically diverse tracks**
  before committing. A gain that looks great on one song often saturates
  another genre. Hip-hop/funk/prog is the standard test trio used to
  calibrate the bands at `bass*6, mid*10, treble*20, level*2.5`.

## Pass / preset.toml mechanics

- Reading a buffer that the same pass writes returns *last frame's* value —
  that's the feedback primitive. Use it for trails, tunnels, accumulation.
- Per-preset float knobs go under `[params]` in `preset.toml` (max 16) and
  are surfaced as `p_<name>()` accessors. Keep names short; they're
  sanitized to `[a-z0-9_]`.
- The shader prelude (`shaders/prelude.wgsl`) is auto-prepended; don't
  redeclare `Globals`, `g`, `spectrum`, or the vertex shader.
