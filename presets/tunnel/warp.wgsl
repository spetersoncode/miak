// warp — feedback pass. Sample previous frame at a slightly zoomed-in/rotated
// position, decay, then add new audio-reactive color injection.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let center = vec2<f32>(0.5, 0.5);

  // Zoom inward (content flows toward center → forward-tunnel feel).
  // Bass amplifies the zoom; beat punches it harder.
  let zoom = 1.015 + bass_attack() * 0.05 + beat() * 0.07;
  // Rotation: a slow constant baseline + faster modulation tied to mid.
  let theta = 0.004 + mid_attack() * 0.03;
  let rot = rot2(theta);

  let p = (in.uv - center) * zoom;
  let prev_uv = rot * p + center;

  // Decay: shorter = punchier; longer = ghostier trails.
  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * 0.95;

  // Audio-reactive color injection.
  let r = length(in.uv - center);
  // Center beat flash; tint shifts with centroid so a bright snare and a
  // dull kick don't paint the tunnel the same color.
  let beat_tint = mix(
    vec3<f32>(1.0, 0.5, 0.25),
    vec3<f32>(0.6, 0.85, 1.0),
    centroid(),
  );
  let beat_glow = exp(-r * 9.0) * beat() * beat_tint;

  // Vertical-ish streams: a moving x-band modulated by sin(y).
  let stream_x = 0.5 + 0.4 * sin(preset_time() * 0.6);
  let band = exp(-pow((in.uv.x - stream_x) * 22.0, 2.0));
  let stream = band * (0.5 + 0.5 * sin(in.uv.y * 6.0 - preset_time() * 3.0))
             * mid() * vec3<f32>(0.25, 0.6, 1.0);

  // Treble sparkles via the shared prelude primitive. gate=0.86 keeps it
  // sparse (~14% of cells); palette tints the spark color with hue scrolled
  // by preset_time.
  let sp = sparks(in.uv, 18.0, 0.86) * treble() * 1.6;
  let sparkle = sp * palette(fract(preset_time() * 0.1));

  return vec4<f32>(prev + beat_glow + stream + sparkle, 1.0);
}
