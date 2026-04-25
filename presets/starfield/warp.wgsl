// starfield — warp pass. Sample previous frame at a zoomed-IN uv (closer
// to center than the current pixel) so its content stretches outward over
// frames. Inject new tiny stars each frame; bass kicks the zoom factor for
// "warp speed" surges, beat punches a centerward bloom.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let center = vec2<f32>(0.5, 0.5);

  // Per-frame zoom away from center; bass and beat amplify.
  let zoom = max(p_zoom(), 1.001) + bass_attack() * 0.04 + beat() * 0.06;
  let prev_uv = (in.uv - center) / zoom + center;
  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * p_decay();

  // Star injection. We use a hash22-jittered grid (not pixel-quantized
  // sparkles so it still works as the zoom expands), smaller and sharper
  // than the prelude `sparks()` so each star reads as a point.
  let n = max(p_density(), 16.0);
  let cell = floor(in.uv * n);
  let h = hash22(cell);
  let cell_uv = (cell + h) / n;
  let d = (in.uv - cell_uv) * n;
  // ~5% spawn rate. Per-frame injection × steady-state-multiplier
  // (≈ 1/(1-decay)) is what drives saturation, so this stays low.
  let lit = step(0.95, h.x);
  let dot_strength = exp(-dot(d, d) * 32.0);
  // Per-star color: hue from cell hash; bright cool-white core, slightly
  // tinted edges so they don't look monochrome.
  let hue = fract(h.y * 0.3 + 0.55 + centroid() * 0.3);
  let star = dot_strength * lit * (0.45 + treble() * 0.55) * mix(
    vec3<f32>(1.0, 1.0, 1.05),
    palette(hue),
    0.4,
  );

  // Center burst on beat — a soft warm core to anchor the eye.
  let p = aspect_uv(in.uv);
  let r = length(p);
  let burst = exp(-r * r * 80.0) * beat() * 0.6 * vec3<f32>(1.0, 0.7, 0.4);

  return vec4<f32>(prev + star + burst, 1.0);
}
