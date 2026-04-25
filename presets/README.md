# Preset design tips

Practical lessons from auditing the starter presets. Read this before writing
a new one — most of these came from fixing visible artifacts.

## What the prelude gives you

`shaders/prelude.wgsl` is auto-prepended to every preset shader. Don't
redeclare `Globals`, `g`, `spectrum`, the vertex shader, or any of the
primitives below — just call them.

**Audio:** `bass()` / `mid()` / `treble()` / `level()` (slow, ~180 ms release),
`bass_attack()` / `mid_attack()` / `treble_attack()` / `beat()` (fast, ~50 ms),
`spec(t)` (256-bin log spectrum sample, t in [0,1], clamped to [0,1]),
`centroid()` ("audio brightness", 0=bass-heavy, 1=treble-heavy),
`beat_phase()` (0→1 between detected beats, snaps to 0 on each onset),
`bpm()` (smoothed tempo estimate, defaults 120).

**Time:** `g.time` is wall-clock — keeps running across preset switches.
`preset_time()` resets to 0 on every load — use it for any animation that
should start at a clean phase, especially under auto-advance.

**Coords:** `aspect_uv(in.uv)` for centered, aspect-corrected (use this for
anything radial). `polar(p) → (r, theta)`. `rot2(theta)` for a rotation
matrix.

**Color:** `palette(t)` is the IQ cosine palette with the safe d=(0, 0.33,
0.67) default. `palette_v(t, v)` modulates by brightness. `reinhard(c)` rolls
peaks off so a peaky `body + glow` doesn't clip to white on the sRGB
framebuffer. Constants `PI` and `TAU` are predefined.

**Patterns:** `sparks(uv, n, gate)` is the coarse-grid Gaussian sparkle (3×3
neighborhood — no square clipping). `value_noise2(p)` and `fbm2(p)` for
smooth procedural noise. `hash21(p)` for raw 2D→1D hashes.

**SDFs:** `sdf_circle`, `sdf_ring`, `sdf_segment`. Combine with `smoothstep`
for soft edges.

## Avoid quantized / pixel-grid patterns

- **Don't** use `hash21(floor(uv * N))` for flow fields. The `floor` quantizes
  into visible 1/N-screen cells with hard boundaries.
- **Don't** use `sin(uv.x * N) * sin(uv.y * N)` as a sparkle/grid pattern at
  high N. Once `N` approaches the fragment frequency it moirés.
- **Do** use sums of out-of-phase trig for smooth flow fields:
  ```wgsl
  let a = sin(p.y + t * 0.13) + 0.5 * sin(p.y * 2.3 - t * 0.21);
  let b = cos(p.x + t * 0.17) + 0.5 * cos(p.x * 2.7 + t * 0.11);
  let dir = normalize(vec2<f32>(a, b));
  ```
- **Do** use `sparks(uv, n, gate)` for dotted/sparkle effects.

## Mind the dynamic range

- Direct-to-`screen` presets write into an sRGB framebuffer that clips at 1.0.
  If your `v = body + glow + ...` peaks above 1, wrap your final color in
  `reinhard(...)` so peaks roll off instead of going white:
  ```wgsl
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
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

## Picking the right audio driver

- `bass()` / `mid()` / `treble()` for sustained energy (slow, smooth).
- `*_attack()` / `beat()` for transients and punches (fast, peaky).
- `spec(r)` only when you want frequency content varying *across the image*
  (radial spectrum bars, wedge banding) — not as a generic loudness driver.
- `centroid()` for "what color does the music sound like" — perfect hue/tint
  driver, far more stable than `treble()` alone.
- `beat_phase()` for sustained beat-synced motion: rotation that completes
  one cycle per beat, hue cycles locked to bars, etc. `sin(TAU *
  beat_phase())` is the canonical one-bar oscillator.
- `preset_time()` for any animation phase. Using `g.time` makes the first
  second of every preset land at a random phase under auto-advance.

## Drifting feature radii

Lock a feature like a ring to a slowly-moving radius rather than a fixed
constant — pure constants make the eye notice the static structure.

```wgsl
let r0 = 0.20 + 0.06 * sin(preset_time() * 0.4 + bass() * 1.2);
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
- "screen" is a logical output — every preset's screen pass is routed
  through the compositor, which crossfades from the previous preset's last
  frame on switch. You don't need to do anything; the fade is automatic.
