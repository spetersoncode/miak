// spectrum_bars — radial EQ bars: log-spectrum sliced into N angular wedges
// using spec_band(). Hue runs around the wheel; brightness follows the bar
// height. The "data-vis" preset of the rotation, but tuned to feel musical
// rather than instrumented.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let rt = polar(p);
  let r = rt.x;
  // Map theta in (-PI, PI] to u in [0,1) running clockwise from +x.
  let u = fract((rt.y + PI) / TAU);

  let n_bars = max(p_bars(), 4.0);
  let bar_idx = floor(u * n_bars);
  let bar_u = (bar_idx + 0.5) / n_bars;        // center of this bar in [0,1]
  let bar_local = fract(u * n_bars);            // 0..1 across this bar's wedge

  // Each bar covers a band of the log spectrum [bar_u - half, bar_u + half].
  // Slight overlap between neighbors keeps motion continuous.
  let half_band = 1.0 / (n_bars * 1.6);
  let lo = max(bar_u - half_band, 0.0);
  let hi = min(bar_u + half_band, 1.0);
  let energy = spec_band(lo, hi);

  let r_in = p_inner_radius();
  let max_h = p_max_height();
  // Bar reaches from r_in to r_in + max_h * energy.
  let r_top = r_in + energy * max_h;

  // Soft inner/outer edges; soft side edges to break up the wedge feel.
  let radial_in = ramp(r, r_in - 0.012, r_in + 0.004);
  let radial_out = 1.0 - ramp(r, r_top - 0.012, r_top + 0.012);
  // Side fade — stronger at wedge boundaries so adjacent bars don't merge.
  let side = ramp(0.5 - abs(bar_local - 0.5), 0.04, 0.18);

  let bar_mask = radial_in * radial_out * side;

  // A subtle ambient tail behind the bars so dark areas aren't pure black —
  // breathes with level() and shows the empty space being part of the design.
  let tail = exp(-pow((r - r_in) * 4.0, 2.0)) * 0.18 * (0.6 + level() * 0.6);

  // Hue: position around the ring + slow scroll + centroid push toward
  // brighter end on treble-heavy passages.
  let hue = fract(bar_u + preset_time() * 0.04 + centroid() * 0.3);
  let v = bar_mask * (0.6 + energy * 1.8 + beat() * 0.6) + tail;

  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
}
