// pulse — concentric rings driven by bass, swirl by mid, soft Gaussian
// sparks by treble, central glow that pumps on beat. Reinhard-tonemapped
// inline so peaks saturate gracefully instead of clipping to white.

fn palette(t: f32, v: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.33, 0.67);
  let base = a + b * cos(6.2831 * (c * t + d));
  return base * (0.4 + v * 0.8);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  // Beat-driven zoom: image kicks in on every beat.
  let zoom = 1.0 - beat() * 0.18;
  let p = (in.uv - vec2<f32>(0.5, 0.5)) * vec2<f32>(aspect, 1.0) * zoom;
  let r = length(p);
  let theta = atan2(p.y, p.x);
  let t = g.time;

  // Rings. Cap ring_freq to stay below Nyquist for typical resolutions.
  let ring_freq = 18.0 + bass() * 42.0;
  let ring_amp = 0.25 + bass() * 1.0 + bass_attack() * 0.6;
  let rings = sin(r * ring_freq - t * 4.0 - beat() * 8.0) * ring_amp;

  // Swirl: amplitude scaled by mid for visible angular motion.
  let swirl = sin(theta * 6.0 + t * 2.0 + mid() * 12.0) * (0.15 + mid() * 1.3);

  // Treble shimmer: continuous high-frequency angular+radial oscillation,
  // gated by treble. Replaces the discrete Gaussian sparks (which were stuck
  // on a screen-aligned grid and read as floating fixed dots in this
  // otherwise rotational preset).
  let shimmer = sin(theta * 40.0 + r * 30.0 - t * 6.0) * treble() * 0.7;

  // Glow: hot center that pumps with bass and flares on beat.
  let glow = exp(-r * (3.0 - bass_attack() * 2.5)) * (0.4 + bass() * 2.2 + beat() * 1.8);

  let v = rings + swirl + shimmer + glow;
  let hue = fract(t * 0.05 + theta / 6.2831 + bass() * 0.5 + beat() * 0.25);
  // Reinhard tonemap so peaks roll off instead of clipping to white.
  let raw = palette(hue, v);
  let mapped = raw / (vec3<f32>(1.0) + raw);
  return vec4<f32>(mapped, 1.0);
}
