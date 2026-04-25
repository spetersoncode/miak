// strobe — high-contrast beat-locked wedge flashes. Party-mode preset:
// minimal smooth motion, harsh transitions on every detected beat. Each
// wedge lights independently, so we deliberately do NOT use kaleido() (which
// would force every wedge to look identical); we compute a stable wedge id
// from the unfolded angle instead.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p_in = aspect_uv(in.uv);
  // Each beat snaps the wedge orientation by a quantized amount → reads as a
  // discrete jump rather than a slow drift.
  let beat_seed = floor(preset_time() * bpm() / 60.0);
  let snap = hash21(vec2<f32>(beat_seed, 3.7)) * TAU;
  let p = rot2(snap) * p_in;
  let rt = polar(p);
  let r = rt.x;

  let segs = max(p_segments(), 3.0);
  let wedge = TAU / segs;
  // Wedge id ∈ [0, segs).
  let wedge_id = floor((rt.y + PI) / wedge);
  // Local angle within the wedge ∈ [0, wedge].
  let theta_local = (rt.y + PI) - wedge_id * wedge;

  // Fast-attack flash that decays inside each beat. beat() is the impulse;
  // exp(-beat_phase * k) gives the per-beat envelope so each wedge fades
  // out before the next beat lands.
  let env = exp(-beat_phase() * 4.5);
  let flash = beat() * 0.6 + env * 0.4;

  // Per-beat random per-wedge gate: each beat lights a different subset.
  let wedge_lit = step(0.5, hash21(vec2<f32>(wedge_id, beat_seed)));

  // Inner spoke at each wedge boundary — narrow bright line, treble flickers.
  // Distance to nearest wedge edge is small at boundaries, large at center.
  let edge_dist = min(theta_local, wedge - theta_local);
  let edge = (1.0 - ramp(edge_dist, 0.005, 0.04)) * treble_attack() * 1.4;

  // Center pop: a bright disk on every beat.
  let pop_r = 0.10 + beat() * 0.18;
  let pop = (1.0 - ramp(r, pop_r - 0.01, pop_r + 0.01)) * (0.4 + beat() * 1.2);

  // Outer ring fade so distant pixels don't stay bright forever.
  let radial_envelope = 1.0 - ramp(r, 0.45, 0.85);

  let body = (wedge_lit * flash * p_intensity() + edge) * radial_envelope
           + pop
           + p_floor();

  // Two-tone palette per beat — alternates warm/cool for visual punch.
  let alt = fract(beat_seed * 0.5);
  let hue = fract(0.05 + alt * 0.5 + centroid() * 0.2);
  let col = palette_v(hue, body);

  return vec4<f32>(reinhard(col), 1.0);
}
