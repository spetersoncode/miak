// trails.accum — feedback pass. Read last frame, advect via curl-noise-ish
// flow, decay, then add sparks where the spectrum is hot.

const TAU: f32 = 6.283185307179586;

// Cheap value-noise gradient. Good enough for an organic flow direction.
fn hash2(p: vec2<f32>) -> vec2<f32> {
  let q = vec2<f32>(
    dot(p, vec2<f32>(127.1, 311.7)),
    dot(p, vec2<f32>(269.5, 183.3)),
  );
  return fract(sin(q) * 43758.5453) * 2.0 - 1.0;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let t = g.time;

  // Flow field: two octaves of swirling sine — direction wobbles slowly,
  // amplitude scales with mid_attack (pulses on percussion).
  let phase = vec2<f32>(t * 0.13, t * 0.17);
  let dir1 = vec2<f32>(sin(in.uv.y * 8.0 + phase.x), cos(in.uv.x * 8.0 + phase.y));
  let dir2 = hash2(floor(in.uv * 6.0 + phase));
  let flow = normalize(dir1 + 0.5 * dir2 + vec2<f32>(0.0001));
  let push = flow * p_flow_strength() * (0.4 + mid_attack() * 1.6 + beat() * 0.8);
  let prev_uv = in.uv - push;

  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * p_decay();

  // Spectrum-driven sparks. Map x-axis to log-spectrum, scatter sparks where
  // the spectrum exceeds a threshold AND a per-pixel hash gates them sparsely.
  let s = spec(in.uv.x);
  let gate = fract(sin(dot(floor(in.uv * 220.0), vec2<f32>(12.99, 78.23))) * 43758.5453);
  let spark_mass = max(0.0, s - p_spark_threshold()) * step(0.985, gate) * 4.0;

  // Spark color depends on which band it sits in: low=red, mid=green, high=cyan.
  let spark_hue = mix(
    mix(vec3<f32>(1.0, 0.3, 0.2), vec3<f32>(0.4, 1.0, 0.3), smoothstep(0.0, 0.5, in.uv.x)),
    vec3<f32>(0.3, 0.8, 1.0),
    smoothstep(0.5, 1.0, in.uv.x),
  );
  let sparks = spark_mass * spark_hue;

  // Center bass-glow keeps the frame from going flat in low-energy passages.
  let r = length(in.uv - vec2<f32>(0.5, 0.5));
  let bass_glow = exp(-r * 5.0) * beat() * vec3<f32>(0.9, 0.5, 0.3);

  return vec4<f32>(prev + sparks + bass_glow, 1.0);
}
