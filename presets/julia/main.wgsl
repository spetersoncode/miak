// julia — animated Julia set. The c parameter wanders on a slow Lissajous
// path with bass on x and mid on y so the fractal morphs with the music.
// Smooth-iteration coloring (log2(log2|z|) correction) kills the banding
// you'd otherwise see at integer-iteration boundaries. Beat punches a
// brief zoom-in. Direct-to-screen, Reinhard-tonemapped.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  // Pull in slightly on each beat — multiplicative, eased back via attack envelope.
  let zoom = 1.4 - beat() * p_beat_zoom();
  var p = (in.uv - vec2<f32>(0.5)) * vec2<f32>(aspect, 1.0) * zoom * 2.4;
  // Slow rotation so even a static c shows motion.
  p = rot2(preset_time() * 0.05) * p;

  // c on a slow Lissajous + audio drift. The base offset sits in the spiral
  // arm of the Mandelbrot set, where Julia sets are visually rich.
  let drive = p_c_drive();
  let c = vec2<f32>(
    -0.74 + drive * sin(preset_time() * 0.13 + bass() * 1.6),
     0.13 + drive * cos(preset_time() * 0.17 + mid()  * 1.4),
  );

  var z = p;
  let max_iter = u32(clamp(p_iters(), 16.0, 128.0));
  var i: u32 = 0u;
  loop {
    if (i >= max_iter) { break; }
    let zx = z.x * z.x - z.y * z.y + c.x;
    let zy = 2.0 * z.x * z.y + c.y;
    z = vec2<f32>(zx, zy);
    if (dot(z, z) > 256.0) { break; }
    i = i + 1u;
  }

  // Inside the set: near-black with a subtle audio glow so it's not just dead.
  if (i >= max_iter) {
    let glow = vec3<f32>(0.05, 0.04, 0.08) * (1.0 + bass() * 0.7);
    return vec4<f32>(reinhard(glow), 1.0);
  }

  // Smooth iteration count: log(log(|z|)) correction. With escape radius 16
  // (|z|² > 256), this makes the iso-iteration bands disappear into a continuous gradient.
  let mag = max(length(z), 1.0001);
  let smooth_iter = f32(i) - log2(log2(mag));
  let t = smooth_iter / f32(max_iter);

  let hue = fract(t * 1.4 + preset_time() * 0.04 + centroid() * 0.5);
  // Bright near the boundary, attenuates deeper so the interior reads as foreground.
  let edge = 1.0 - ramp(t, 0.0, 0.85);
  let v = 0.5 + edge * 0.9 + treble() * 0.4 + beat() * 0.5;
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
}
