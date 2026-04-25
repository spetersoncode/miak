// fluid — warp pass. Sample previous frame at p - flow*dt, decay, then add
// color from a few orbiting Gaussian "ink" sources whose hue and
// brightness ride the audio. Differs from `flow` (which spawns dots on a
// hash gate) by painting smooth continuous color blobs that get smeared
// by the flow into ribbons and eddies.

// Smooth analytic flow: sums of out-of-phase trig (the recommended
// pattern in presets/README.md). Cheap, divergence-free-ish, no quantized
// cell artifacts. Returns an unnormalized direction.
fn flow_at(p: vec2<f32>, t: f32) -> vec2<f32> {
  let a = sin(p.y * 2.1 + t * 0.23) + 0.5 * sin(p.y * 5.3 - t * 0.19);
  let b = cos(p.x * 2.4 - t * 0.21) + 0.5 * cos(p.x * 4.7 + t * 0.17);
  return vec2<f32>(a, b);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let t = preset_time();

  // Advect previous frame. `level` modulates speed so quiet sections
  // settle into still pools and louder sections accelerate.
  let v = flow_at(p, t);
  let speed = max(p_flow_speed(), 0.0005) * (0.4 + level() * 1.6);
  let prev_uv = in.uv - v * speed;
  var prev = textureSample(input_main, input_sampler, prev_uv).rgb * p_decay();

  // Orbiting ink sources: each on a different slow orbit, with hue from
  // its index plus centroid drift. Bass_attack pulses their brightness.
  var src = vec3<f32>(0.0);
  let count = i32(clamp(p_sources(), 1.0, 6.0));
  for (var i = 0; i < 6; i = i + 1) {
    if (i >= count) { break; }  // unrolled-friendly; loop bound is constant
    let fi = f32(i);
    let phase = fi * (TAU / 6.0) + t * (0.32 + fi * 0.07);
    let r = 0.26 + 0.10 * sin(t * 0.27 + fi * 1.3);
    let pos = vec2<f32>(cos(phase) * r, sin(phase) * r * 0.78);
    let d = p - pos;
    let strength = exp(-dot(d, d) * 22.0);
    let hue = fract(fi * 0.31 + t * 0.04 + centroid() * 0.45);
    src = src + palette(hue) * strength * (0.35 + bass_attack() * 1.5);
  }

  // Beat splash at the origin — radial dye injection on every onset.
  let cd = p;
  let splash = exp(-dot(cd, cd) * 26.0) * beat() * 0.9;
  let splash_col = palette(fract(centroid() * 0.6 + t * 0.03));
  src = src + splash_col * splash;

  return vec4<f32>(prev + src, 1.0);
}
