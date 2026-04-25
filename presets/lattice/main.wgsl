// lattice — slowly-rotating SDF line network on a tiled grid. Bass widens
// the lines, treble injects per-cell jitter, beat_phase rotates the whole
// figure. Direct-to-screen, Reinhard-tonemapped.
//
// All cell-internal geometry runs in cell-local coords q ∈ [-0.5, 0.5].
// Line width is converted from screen-units to cell-local by dividing by
// `period` so strokes look the same width regardless of tiling density.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p_in = aspect_uv(in.uv);
  let rot = rot2(beat_phase() * 0.05 + preset_time() * 0.07);
  let p = rot * p_in;

  // Tile the plane. `period` is in aspect_uv units (so squares stay square).
  let period = max(p_period(), 0.04);
  let cell = floor(p / period);
  // Cell-local coordinates ∈ [-0.5, 0.5].
  let local = (p / period - cell) - vec2<f32>(0.5);

  // Per-cell rotation: hash spreads orientation; treble lifts jitter amplitude.
  let h = hash22(cell);
  let jitter_amp = 0.08 + treble() * 0.4;
  let cell_rot = rot2((h.x - 0.5) * TAU * jitter_amp);
  let q = cell_rot * local;

  // Line width in cell-local units (constant screen thickness across periods).
  let lw_screen = max(p_line_width(), 0.002) * (1.0 + bass() * 1.2);
  let lw = lw_screen / period;

  // `+` shape: two thin boxes spanning the cell.
  let plus_h = sdf_box(q, vec2<f32>(0.5, lw));
  let plus_v = sdf_box(q, vec2<f32>(lw, 0.5));
  let plus = min(plus_h, plus_v);

  // `x` shape: two corner-to-corner segments, thickened by lw.
  let diag_a = sdf_segment(q, vec2<f32>(-0.5, -0.5), vec2<f32>(0.5, 0.5)) - lw;
  let diag_b = sdf_segment(q, vec2<f32>(-0.5, 0.5), vec2<f32>(0.5, -0.5)) - lw;
  let diag = min(diag_a, diag_b);

  // Soft edges in cell-local units; aa width ≈ 1/period * pixel size, but
  // a fixed 0.01 reads cleanly at typical resolutions.
  let plus_mask = 1.0 - ramp(plus, -0.005, 0.01);
  let diag_mask = (1.0 - ramp(diag, -0.005, 0.01)) * p_diagonals();
  let cell_lit = ramp(h.y, 0.25, 0.55);

  let line_v = (plus_mask + diag_mask) * (0.4 + cell_lit * 0.8);

  // Subtle vignette so edges don't overwhelm.
  let r = length(p_in);
  let vign = 1.0 - ramp(r, 0.45, 0.85) * 0.6;

  let hue = fract(0.05 + (cell.x + cell.y) * 0.03 + preset_time() * 0.04);
  let base = palette_v(hue, line_v) * vign;
  let shifted = hue_shift(base, beat() * 0.08 + bass() * 0.04);

  return vec4<f32>(reinhard(shifted), 1.0);
}
