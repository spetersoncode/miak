# Authoring presets

This is the canonical reference for writing a miak preset. Read it
top-to-bottom once; after that the **Primitive library** and **Design
lessons** sections are the parts you'll keep coming back to.

> **Where presets live.** During development (`cargo run`) miak reads
> from this `presets/` directory in the source tree and hot-reloads
> on save. After `cargo install --path .`, presets live at
> `~/.config/miak/presets/` (or your platform's equivalent) and are
> seeded from this directory on first run. See the top-level
> [`README.md`](../README.md#install) for the full install story.

- [Quickstart](#quickstart)
- [Preset format reference](#preset-format-reference)
- [Primitive library](#primitive-library)
- [Walkthrough — `plasma`](#walkthrough--plasma)
- [Design lessons](#design-lessons)
- [Calibration changelog](#calibration-changelog)

## Quickstart

A preset is a directory under `presets/` containing one `preset.toml` and
one or more WGSL shader files. The minimum that compiles and renders:

`presets/hello/preset.toml`:
```toml
name = "hello"

[[passes]]
shader = "main.wgsl"
```

`presets/hello/main.wgsl`:
```wgsl
@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let hue = fract(preset_time() * 0.1 + length(p));
  return vec4<f32>(palette_v(hue, 0.6 + bass()), 1.0);
}
```

Run with `MIAK_PRESET=hello cargo run` to skip straight to it (or set
`playback.start_preset = "hello"` in `miak.toml` for an installed
build). The file watcher reloads the shader on save; shader compile
errors are logged to the terminal and the previous preset stays on
screen.

To check every preset's WGSL parses without launching the app, run
`cargo run --example validate_presets`. It prints `OK` / `ERR` lines per
pass and exits non-zero if anything failed — useful as a pre-commit
sanity check.

`Globals`, `g`, the spectrum binding, `UserParams`, every primitive
listed below, and the `vs_main` vertex shader are all auto-prepended via
`shaders/prelude.wgsl`. Don't redeclare them — just call them.

## Preset format reference

### `preset.toml` schema

```toml
name = "string"               # required; displayed in the HUD

[params]                       # optional; max 16 float knobs
some_knob   = 1.5
another     = 0.3              # alphabetical order = packed slot order

[[passes]]                     # one or more passes, executed in order
shader  = "main.wgsl"          # path relative to the preset directory
entry   = "fs_main"            # optional; default "fs_main"
output  = "screen"             # optional; default "screen"
inputs  = []                   # optional; default []
```

### `output`

- `"screen"` — the pass's color goes into the compositor; the compositor
  crossfades from the previous preset's last frame on switch (~400 ms by
  default). You don't manage the fade; it's automatic.
- Any other name (e.g. `"main"`) — the pass writes to a named persistent
  feedback buffer (`Rgba16Float`, ping-ponged). Reading the same name
  via `inputs` returns *last frame's* contents — that's the feedback
  primitive. See `tunnel/`, `flow/`, `rings_pop/`, `starfield/`,
  `glitch/` for the canonical pattern: a `warp` pass that writes to
  `"main"` plus a `blit` pass that reads `"main"` and tonemaps to
  `"screen"`.

### `inputs`

When `inputs` is non-empty, the loader injects:

```wgsl
@group(1) @binding(0) var input_sampler: sampler;
@group(1) @binding(1) var input_<name1>: texture_2d<f32>;
@group(1) @binding(2) var input_<name2>: texture_2d<f32>;
// ...
```

Sample with `textureSample(input_<name>, input_sampler, uv)`.

### `[params]`

For each entry `foo = 0.5` the loader generates:
```wgsl
fn p_foo() -> f32 { return user_params.values[<slot>].<comp>; }
```

Constraints: param names are sanitized to `[a-z0-9_]`; max 16 params per
preset (packed into 4 vec4s, alphabetical-order = slot-order). Pick
short names — `density` not `wave_density_factor`.

### Bindings the prelude already owns

`@group(0)` is reserved by the prelude:

| binding | resource | accessor |
|---|---|---|
| 0 | `Globals` uniform | `g.time`, `bass()`, `mid()`, `treble()`, `level()`, `bass_attack()`, `mid_attack()`, `treble_attack()`, `beat()`, `preset_time()`, `beat_phase()`, `bpm()`, `centroid()`, `g.resolution`, `g.dt` |
| 1 | spectrum (`texture_1d<f32>`) | `spec(t)`, `spec_band(lo, hi)` |
| 2 | `UserParams` uniform | `p_<name>()` for each declared knob |

Don't bind anything to `@group(0)` yourself.

## Primitive library

Everything in this section is in `shaders/prelude.wgsl` and available in
every preset shader.

### Audio

| Function | Returns | Notes |
|---|---|---|
| `bass()` | `f32` | Slow-smoothed (~180 ms release). Sustained low energy. |
| `mid()` | `f32` | Slow-smoothed. Sustained mid energy. |
| `treble()` | `f32` | Slow-smoothed. Sustained high energy. |
| `level()` | `f32` | Slow-smoothed overall RMS. |
| `bass_attack()` | `f32` | Fast (~50 ms). Use for transients/punch. |
| `mid_attack()` | `f32` | Fast. |
| `treble_attack()` | `f32` | Fast. Hi-hats / cymbals / consonants. |
| `beat()` | `f32` | Impulse — 1.0 on each detected onset, decays ~150 ms. |
| `beat_phase()` | `f32` | Monotonic 0→1 between onsets; `sin(TAU*beat_phase())` is the canonical 1-bar oscillator. |
| `bpm()` | `f32` | Smoothed tempo, default 120, clamped 50..200. |
| `centroid()` | `f32` | "Audio brightness" ∈ [0,1]; 0=bass-heavy, 1=treble-heavy. Best stable hue/tint driver. |
| `spec(t)` | `f32` | Spectrum at `t ∈ [0,1]` (log-spaced, 20 Hz → Nyquist), clamped to [0,1]. |
| `spec_band(lo, hi)` | `f32` | Mean of `spec()` across `[lo, hi]`. Use for "kick band" / "hat band" energies. |

### Time

| Function | Notes |
|---|---|
| `preset_time()` | Seconds since the current preset loaded. **Use for any animation phase.** Resets to 0 on every preset switch so `sin(preset_time()*…)` lands at a clean phase under auto-advance. |
| `g.time` | Wall-clock — keeps running across preset switches. Use for cross-preset effects like the `sparks` twinkle, where you don't want phase to reset. |
| `g.dt` | Delta-time since last frame, seconds. |

### Coordinates

| Function | Returns | Notes |
|---|---|---|
| `aspect_uv(in.uv)` | `vec2<f32>` | Centered, aspect-corrected. (0,0) at center, x ∈ ±aspect/2, y ∈ ±0.5. Use for any radial work. |
| `polar(p)` | `vec2<f32>` | (r, theta), theta ∈ (-π, π]. |
| `rot2(theta)` | `mat2x2<f32>` | 2D rotation matrix. |
| `kaleido(p, segments)` | `vec2<f32>` | Folds (x,y) into one wedge of `TAU/N`, mirroring odd wedges. The returned position is a function of `(r, folded_theta)` only, so any downstream computation is wedge-safe (no boundary lines). |
| `ramp(x, lo, hi)` | `f32` | `smoothstep(lo, hi, x)` with the argument order people actually want. **Always pass `lo < hi`.** For "value high when x is small," write `1.0 - ramp(x, lo, hi)`. |

### Color

| Function | Returns | Notes |
|---|---|---|
| `palette(t)` | `vec3<f32>` | IQ cosine palette with the safe `d=(0, 0.33, 0.67)` defaults. Three channels 120° out of phase → wide saturated hue sweep. |
| `palette_v(t, v)` | `vec3<f32>` | `palette(t) * (0.4 + v * 0.8)` — brightness modulation. |
| `hsv2rgb(h, s, v)` | `vec3<f32>` | Direct hue control. `h` in turns ([0,1) wraps the wheel). |
| `hue_shift(rgb, h)` | `vec3<f32>` | Rotate an existing color's hue by `h` turns around the gray axis (Rodrigues, no HSV round-trip). |
| `reinhard(c)` | `vec3<f32>` | `c / (1 + c)`. **Wrap your final color in this on direct-to-screen presets** so peaks roll off instead of clipping. |

### Noise / hash

| Function | Returns | Notes |
|---|---|---|
| `hash21(p)` | `f32` | 2D → 1D hash. ∈ [0,1). |
| `hash22(p)` | `vec2<f32>` | 2D → 2D hash. Two uncorrelated values per cell. |
| `value_noise2(p)` | `f32` | Smooth value noise on a unit grid. ≈ [0,1]. |
| `fbm2(p)` | `f32` | 4-octave FBM (lacunarity=2, gain=0.5). |
| `fbm_warp(p, amp)` | `vec2<f32>` | IQ "fbm of fbm" domain warp. Cost = 2× `fbm2`. |

### Patterns / SDFs

| Function | Returns | Notes |
|---|---|---|
| `sparks(uv, n, gate)` | `f32` | Coarse-grid Gaussian sparkles. `n` ≈ # blobs across screen, `gate ∈ [0,1]` thresholds density. Multiply by an audio band to gate visibility. |
| `sdf_circle(p, r)` | `f32` | <0 inside. |
| `sdf_ring(p, r, w)` | `f32` | Ring of radius `r`, thickness `w`. |
| `sdf_segment(p, a, b)` | `f32` | Distance to line segment. For thick lines: `sdf_segment(p, a, b) - w * 0.5`. |
| `sdf_box(p, b)` | `f32` | Axis-aligned box, `b` is the half-extent. |
| `smooth_min(a, b, k)` | `f32` | Exponential smooth-min. Merges two SDFs into one blob with transition width `~k`. `k=0` → plain `min`. |

### Constants

`PI`, `TAU` (= 2π).

## Walkthrough — `plasma`

```wgsl
@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);                    // 1
  let t = preset_time();                       // 2

  let d = p_density() * (1.0 + bass() * 0.3);  // 3

  let phase_lock = sin(TAU * beat_phase()) * 0.6;  // 4
  let v1 = sin(p.x * d + t * 1.1 + phase_lock);
  let v2 = sin(p.y * d * 0.9 - t * 0.8 + mid() * 3.0);
  let v3 = sin((p.x + p.y) * d * 0.7 + t * 1.4);
  let v4 = sin((p.x - p.y) * d * 1.3 + t * 2.0 + treble() * 5.0);
  let plasma = (v1 + v2 + v3 + v4) * 0.25;

  let brightness = 0.55 + beat() * 0.35 + level() * 0.25;  // 5
  let hue = fract(plasma * 0.5 + t * 0.07
                  + bass() * p_hue_drive()
                  + centroid() * 0.5);                     // 6
  return vec4<f32>(palette(hue) * brightness, 1.0);        // 7
}
```

1. `aspect_uv` centers the coordinate system and corrects for aspect so
   that radii are in the same units regardless of window shape.
2. `preset_time()` not `g.time`: the animation lands at a clean phase
   on every preset switch.
3. A user-tunable `density` knob (declared in `preset.toml`), modulated
   by `bass()` so the whole field breathes — *whole-frame* modulation,
   not radial.
4. `beat_phase()` returns 0→1 between onsets, so `sin(TAU * beat_phase())`
   is one full oscillation per beat. Adding it as a phase term makes the
   slowest wave layer pulse with the music instead of free-running.
5. Four interfering sin waves at different angles → smooth plasma. The
   `0.25` keeps the sum normalized.
6. `centroid()` shifts the hue by "what color the music sounds like" —
   bass-heavy passages get cool colors, treble-heavy get warm. Stabler
   than driving hue from `treble()` alone.
7. No `reinhard()` here because the brightness is bounded (max ≈ 1.15)
   and `palette()` returns ≤ 1 per channel. If you add a glow term that
   can exceed 1, wrap the final color in `reinhard()`.

## Design lessons

Lessons from auditing the starter presets. Each one came from fixing a
visible artifact.

### Avoid quantized / pixel-grid patterns

- **Don't** use `hash21(floor(uv * N))` for flow fields. The `floor`
  quantizes into visible 1/N-screen cells with hard boundaries.
- **Don't** use `sin(uv.x * N) * sin(uv.y * N)` as a sparkle/grid pattern
  at high N. Once `N` approaches the fragment frequency it moirés.
- **Do** use sums of out-of-phase trig for smooth flow fields:
  ```wgsl
  let a = sin(p.y + t * 0.13) + 0.5 * sin(p.y * 2.3 - t * 0.21);
  let b = cos(p.x + t * 0.17) + 0.5 * cos(p.x * 2.7 + t * 0.11);
  let dir = normalize(vec2<f32>(a, b));
  ```
  Every frequency is an aesthetic choice; this isn't promoted to a
  prelude function on purpose.
- **Do** use `sparks(uv, n, gate)` for dotted/sparkle effects.

### Mind the dynamic range

- Direct-to-`screen` presets write into an sRGB framebuffer that clips
  at 1.0. If your `v = body + glow + ...` peaks above 1, wrap your final
  color in `reinhard(...)`:
  ```wgsl
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
  ```
- Multi-pass presets with an HDR feedback buffer (`Rgba16Float`) and a
  Reinhard blit pass already get this for free — see `tunnel/blit.wgsl`.

### Folded / symmetric coordinates

- Use `kaleido(p, segments)` for any rotational-symmetry preset. It
  returns a position that's purely a function of `(r, folded_theta)`,
  so anything you compute from it is automatically wedge-safe. **Don't
  fold by hand** — it's a footgun.
- After folding, every per-fragment quantity must depend only on the
  folded position. **Anything that depends on the wedge index `k`** (or
  the unfolded theta) — even an innocent `+ k * 0.137` added to a hue
  — produces a visible hard line at the wedge boundary.
- Test at `segments = 2` or `4`: discontinuities are obvious.
- The exception is when you *want* per-wedge variation (e.g. `strobe`
  lighting different wedges on different beats). For that, don't use
  `kaleido()`; compute the wedge id from the *unfolded* angle and embrace
  the discontinuities.

### Where you put audio drives shapes the look

- **Whole-frame** modulation (density, brightness floor, hue offset,
  layer phase) reads as motion/breath/color shift across the entire
  image. Right for plasma/ambient/liquid-style smooth-wave presets.
- **Radial** modulation (`spec(r)`, `exp(-r * k) * bass()`, ring radii
  driven by audio) creates a centerpiece — peaks pulse outward from the
  middle. Right for kaleidoscope/tunnel/pulse, anything with a focal
  point.
- Mixing the two unintentionally makes a plasma feel like a kaleidoscope.
  Pick one mode per preset and commit.

### Picking the right audio driver

- `bass()` / `mid()` / `treble()` for sustained energy (slow, smooth).
- `*_attack()` / `beat()` for transients and punches (fast, peaky).
- `spec(r)` only when you want frequency content varying *across the
  image* (radial spectrum bars, wedge banding) — not as a generic
  loudness driver.
- `spec_band(lo, hi)` for "the energy of a frequency range" without
  committing to a specific bin index.
- `centroid()` for "what color does the music sound like" — perfect
  hue/tint driver, far more stable than `treble()` alone.
- `beat_phase()` for sustained beat-synced motion: rotation that
  completes one cycle per beat, hue cycles locked to bars, etc. **Never
  add `beat_phase()` to a position phase** — it snaps to 0 on each
  onset, so a blob whose angle is `t * a + beat_phase() * b` jumps
  backwards on every beat. Wrap it in `sin(TAU * beat_phase())` instead;
  the snap is invisible at the boundary because `sin(0) == sin(TAU)`.
- `preset_time()` for any animation phase. Using `g.time` makes the
  first second of every preset land at a random phase under auto-advance.

### Drifting feature radii

Lock features like rings to slowly-moving radii rather than fixed
constants — pure constants make the eye notice the static structure.

```wgsl
let r0 = 0.20 + 0.06 * sin(preset_time() * 0.4 + bass() * 1.2);
let arc = exp(-(r - r0) * (r - r0) * 64.0);
```

### `ramp` argument order

`ramp(x, lo, hi)` requires `lo <= hi`. The compiler won't catch
`ramp(x, 0.04, 0.005)` — the result is undefined behavior in the WGSL
spec. For "high when x is small," write `1.0 - ramp(x, small, big)`.

## Calibration changelog

Audio gains are tuned for the PipeWire `STREAM_CAPTURE_SINK` monitor
signal (full digital amplitude). cpal mic fallback is quieter — peaks
feel weaker on that path. Validate every gain change against the
standard test trio (hip-hop / funk / prog) — a gain that looks great on
one song often saturates another genre.

| Date | Change | Triggering material |
|---|---|---|
| 2026-04-24 | Initial bands: `bass*6, mid*10, treble*20, level*2.5`. | Hip-hop / funk / prog test trio. |
| 2026-04-25 | Clamped `spec(t)` to [0,1] at the prelude boundary. | Dense/peak-heavy material was running above 1.0 and breaking shaders that did `0.6 + spec(r) * 2.5`. |

When you change a band gain or envelope time-constant, add a row.
Calibration drift is the only kind of change that silently breaks every
preset at once.
