// pulse — concentric rings driven by bass, swirl by mid, soft Gaussian
// sparks gated by treble, central glow that pumps on beat. Reinhard-
// tonemapped inline so peaks saturate gracefully instead of clipping to white.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  // Beat-driven zoom: image kicks in on every beat, eased back over the
  // beat phase so it pumps rather than jitters.
  let zoom = 1.0 - beat() * 0.18 + sin(TAU * beat_phase()) * 0.02;
  let p = aspect_uv(in.uv) * zoom;
  let rt = polar(p);
  let r = rt.x;
  let theta = rt.y;
  let t = preset_time();

  // Rings. Cap ring_freq to stay below Nyquist for typical resolutions.
  let ring_freq = 18.0 + bass() * 42.0;
  let ring_amp = 0.25 + bass() * 1.0 + bass_attack() * 0.6;
  let rings = sin(r * ring_freq - t * 4.0 - beat() * 8.0) * ring_amp;

  // Swirl: amplitude scaled by mid for visible angular motion.
  let swirl = sin(theta * 6.0 + t * 2.0 + mid() * 12.0) * (0.15 + mid() * 1.3);

  // Continuous treble shimmer (angular+radial) gated by treble. Avoids the
  // screen-aligned grid look that fixed sparks would produce on a rotational
  // preset.
  let shimmer = sin(theta * 40.0 + r * 30.0 - t * 6.0) * treble() * 0.7;

  // Glow: hot center that pumps with bass and flares on beat.
  let glow = exp(-r * (3.0 - bass_attack() * 2.5)) * (0.4 + bass() * 2.2 + beat() * 1.8);

  let v = rings + swirl + shimmer + glow;
  let hue = fract(t * 0.05 + theta / TAU + bass() * 0.5 + beat() * 0.25);
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
}
