// warp — feedback pass. Sample previous frame at a slightly zoomed-in/rotated
// position, decay, then add new audio-reactive color injection.

fn cell_hash(c: vec2<f32>) -> f32 {
  return fract(sin(dot(c, vec2<f32>(127.1, 311.7))) * 43758.5453);
}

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

  // Soft sparkles gated by treble. Coarse 18x18 grid + Gaussian blob; replaces
  // the older sin(uv*65)*sin(uv*65) checkerboard which moired at small scales.
  let grid_n = 18.0;
  let base = floor(in.uv * grid_n);
  var sp = 0.0;
  for (var dy = -1; dy <= 1; dy = dy + 1) {
    for (var dx = -1; dx <= 1; dx = dx + 1) {
      let cv = base + vec2<f32>(f32(dx), f32(dy));
      let cuv = (cv + vec2<f32>(0.5)) / grid_n;
      let h = cell_hash(cv);
      let gate = step(0.86, h);
      let twinkle = 0.5 + 0.5 * sin(g.time * (5.0 + h * 9.0) + h * 17.3);
      let d = (in.uv - cuv) * grid_n;
      let blob = exp(-dot(d, d) * 7.0);
      sp = sp + blob * gate * twinkle;
    }
  }
  let sparkle = sp * treble() * 1.6 * vec3<f32>(1.0, 0.4, 0.9);

  return vec4<f32>(prev + beat_glow + stream + sparkle, 1.0);
}
