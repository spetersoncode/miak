// kaleidoscope — N-fold rotational symmetry sampling the spectrum along
// radius. After folding theta into a wedge, every per-fragment quantity
// downstream must be a function of (r, folded_theta) only — anything that
// depends on the wedge index k shows up as a hard line at the wedge
// boundary. Reinhard-tonemapped inline.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let rt = polar(p);
  let r = rt.x;
  // Slow drift between beats so the whole figure rotates with the music
  // instead of standing still.
  var theta = rt.y + beat_phase() * 0.4;

  // Fold into one wedge of width TAU/N, mirroring alternate wedges so the
  // boundary lines up seamlessly.
  let n = max(p_segments(), 2.0);
  let wedge = TAU / n;
  let k = floor((theta + PI) / wedge);
  theta = (theta + PI) - k * wedge;
  if ((u32(k) & 1u) == 1u) {
    theta = wedge - theta;
  }

  // Sample spectrum at radius. Beat punches the radial scale outward so
  // peaks "explode" briefly.
  let radial_scale = 1.0 + beat() * p_spectrum_kick();
  let s = spec(clamp(r * radial_scale, 0.0, 1.0));

  // Two soft rings, drifting outward with time and pulsing on beat.
  let r0_a = 0.18 + 0.06 * sin(preset_time() * 0.4 + bass() * 1.2);
  let r0_b = 0.40 + 0.08 * sin(preset_time() * 0.27 - 1.0 + mid() * 1.5);
  let arc_a = exp(-(r - r0_a) * (r - r0_a) * 64.0) * (0.6 + s * 2.5);
  let arc_b = exp(-(r - r0_b) * (r - r0_b) * 36.0) * (0.4 + s * 2.0);

  // Angular shimmer inside the wedge — narrow stripes that move with mid energy.
  let shimmer = sin(theta * 16.0 + preset_time() * 1.3 + mid_attack() * 6.0) * 0.5 + 0.5;
  let body = (arc_a + arc_b) * (0.4 + shimmer * 0.8);

  // Bright center glow that pulses with bass.
  let glow = exp(-r * 7.0) * (0.6 + bass() * 2.4 + beat() * 1.4);

  let v = body + glow;
  let hue = fract(preset_time() * p_hue_speed() + theta / TAU + bass() * 0.3 + s * 0.4);
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
}
