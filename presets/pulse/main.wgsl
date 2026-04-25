// pulse — starter preset. Concentric rings driven by bass, swirl by mid,
// sparkle by treble, central glow that pumps on beat.

fn palette(t: f32, v: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.33, 0.67);
  let base = a + b * cos(6.2831 * (c * t + d));
  return clamp(base * (0.4 + v * 0.8), vec3<f32>(0.0), vec3<f32>(1.0));
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  // beat-driven zoom: image kicks in on every beat.
  let zoom = 1.0 - beat() * 0.18;
  let p = (in.uv - vec2<f32>(0.5, 0.5)) * vec2<f32>(aspect, 1.0) * zoom;
  let r = length(p);
  let theta = atan2(p.y, p.x);
  let t = g.time;

  // rings: amplitude AND frequency driven by bass — both density and brightness scale.
  let ring_freq = 18.0 + bass() * 90.0;
  let ring_amp = 0.25 + bass() * 1.0 + bass_attack() * 0.6;
  let rings = sin(r * ring_freq - t * 4.0 - beat() * 8.0) * ring_amp;

  // swirl: amplitude scaled by mid for visible angular motion.
  let swirl = sin(theta * 6.0 + t * 2.0 + mid() * 12.0) * (0.15 + mid() * 1.3);

  // sparkle: high-freq grid, gated entirely by treble.
  let sparkle = sin(in.uv.x * 100.0 + t * 12.0) * sin(in.uv.y * 100.0 - t * 9.0) * treble() * 1.6;

  // glow: hot center that pumps with bass and flares on beat.
  let glow = exp(-r * (3.0 - bass_attack() * 2.5)) * (0.4 + bass() * 2.2 + beat() * 1.8);

  let v = rings + swirl + sparkle + glow;

  let hue = fract(t * 0.05 + theta / 6.2831 + bass() * 0.5 + beat() * 0.25);
  return vec4<f32>(palette(hue, v), 1.0);
}
