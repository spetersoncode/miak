// flow — warp pass. Sample previous frame at p - flow(p,t)*dt, decay,
// then inject new audio-gated bright points. Mid drives flow speed,
// treble gates new particle spawns, beat punches a brief glow band.

// The flow field: sums of out-of-phase trig (the recommended pattern in
// presets/README.md) instead of `hash21(floor(...))` to avoid quantized
// pixel cells.
fn flow_at(p: vec2<f32>, t: f32) -> vec2<f32> {
  let a = sin(p.y * 2.6 + t * 0.31) + 0.5 * sin(p.y * 5.1 - t * 0.27);
  let b = cos(p.x * 2.3 - t * 0.19) + 0.5 * cos(p.x * 4.8 + t * 0.22);
  return vec2<f32>(a, b);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let t = preset_time();

  // Sample the flow at this point; advect the prev frame backward along it.
  let v = flow_at(p, t);
  let speed = max(p_flow_speed(), 0.0005) * (0.5 + mid() * 1.6);
  let prev_uv = in.uv - v * speed;

  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * p_decay();

  // Spawn new bright points: a coarse hash gate that opens when treble
  // is hot. Points get a hue from their cell hash so the cloud shows
  // structure instead of a uniform haze.
  let n = max(p_spawn_density(), 4.0);
  let cell = floor(in.uv * n);
  let h = hash22(cell);
  let cell_uv = (cell + h) / n;
  let d = (in.uv - cell_uv) * n;
  let dot_strength = exp(-dot(d, d) * 16.0);
  let lit = step(0.7, h.x) * (treble() * 1.6 + treble_attack() * 0.6);
  let hue = fract(h.y + preset_time() * 0.05 + centroid() * 0.4);
  let spawn = dot_strength * lit * palette(hue) * 0.9;

  // Beat band: a horizontal glow stripe whose y drifts with preset_time —
  // gives the field a periodic "breath" that's visibly synced.
  let band_y = 0.5 + 0.35 * sin(preset_time() * 0.5);
  let band = exp(-pow((in.uv.y - band_y) * 14.0, 2.0)) * beat() * 0.6
           * vec3<f32>(0.95, 0.55, 0.25);

  return vec4<f32>(prev + spawn + band, 1.0);
}
