// warp — feedback pass. Sample previous frame at a slightly zoomed-in/rotated
// position, decay, then add new audio-reactive color injection.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let center = vec2<f32>(0.5, 0.5);

  // Zoom inward (content flows toward center → forward-tunnel feel).
  // Bass amplifies the zoom; beat punches it harder.
  let zoom = 1.015 + bass_attack() * 0.05 + beat() * 0.07;
  // Mild constant rotation that speeds up with mid energy.
  let theta = 0.004 + mid_attack() * 0.03;
  let cs = cos(theta);
  let sn = sin(theta);

  let p = (in.uv - center) * zoom;
  let prev_uv = vec2<f32>(cs * p.x - sn * p.y, sn * p.x + cs * p.y) + center;

  // Decay: shorter = punchier; longer = ghostier trails.
  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * 0.95;

  // Audio-reactive color injection.
  let r = length(in.uv - center);
  let beat_glow = exp(-r * 9.0) * beat() * vec3<f32>(1.0, 0.7, 0.35);

  // Vertical-ish streams: a moving x-band modulated by sin(y).
  let stream_x = 0.5 + 0.4 * sin(g.time * 0.6);
  let band = exp(-pow((in.uv.x - stream_x) * 22.0, 2.0));
  let stream = band * (0.5 + 0.5 * sin(in.uv.y * 6.0 - g.time * 3.0))
             * mid() * vec3<f32>(0.25, 0.6, 1.0);

  // Sparse sparkles gated by treble.
  let dot_grid = sin(in.uv.x * 65.0) * sin(in.uv.y * 65.0);
  let sparkle = max(0.0, dot_grid - 0.94) * treble() * 5.0 * vec3<f32>(1.0, 0.4, 0.9);

  return vec4<f32>(prev + beat_glow + stream + sparkle, 1.0);
}
