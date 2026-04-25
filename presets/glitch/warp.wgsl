// glitch — warp pass. Three independent samples of the previous frame
// (one per channel) at slightly different horizontal offsets, plus a
// blocky scanline tear that snaps to a beat-derived seed. Hard, harsh,
// audio-reactive. Bass holds the image still; treble_attack tears it.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  // Beat-locked seed — every detected onset re-rolls which scanlines
  // tear and how far. Between beats, the pattern is stable so it reads
  // as discrete glitch events rather than continuous noise.
  let beat_seed = floor(preset_time() * bpm() / 60.0);

  // Quantize y to row bands; each row gets its own horizontal offset.
  let rows = max(p_rows(), 4.0);
  let row = floor(in.uv.y * rows);
  let row_jitter = (hash21(vec2<f32>(row, beat_seed)) - 0.5) * 0.10
                 * (treble_attack() * 1.2 + beat() * 0.4);

  // Per-channel offsets — RGB-shift amplitude scales with treble_attack
  // and bass_attack so quiet sections look clean and loud ones get torn.
  let amp = max(p_shift_amp(), 0.0) * (1.0 + treble_attack() * 6.0 + bass_attack() * 1.5);
  let off_r = vec2<f32>(row_jitter + amp,        0.0);
  let off_g = vec2<f32>(row_jitter,              0.0);
  let off_b = vec2<f32>(row_jitter - amp,        0.0);

  let prev_r = textureSample(input_main, input_sampler, in.uv + off_r).r;
  let prev_g = textureSample(input_main, input_sampler, in.uv + off_g).g;
  let prev_b = textureSample(input_main, input_sampler, in.uv + off_b).b;
  // Bass holds: less decay during sustained bass, more between hits.
  let decay = clamp(p_decay() + bass() * 0.06, 0.6, 0.99);
  let prev = vec3<f32>(prev_r, prev_g, prev_b) * decay;

  // Inject a fresh layer of color so the image isn't only feedback —
  // a moving vertical band whose hue is driven by centroid.
  let band_x = fract(0.3 + preset_time() * 0.07 + beat() * 0.4);
  let band = exp(-pow((in.uv.x - band_x) * 18.0, 2.0))
           * (0.4 + level() * 1.2);
  let hue = fract(centroid() * 0.7 + preset_time() * 0.04);
  let inject = band * palette(hue);

  // Blocky cuts: 1-row-tall horizontal slices that flicker on treble.
  let cut = step(0.85, hash21(vec2<f32>(row, beat_seed * 3.0)))
          * step(fract(in.uv.y * rows), 0.5)
          * treble_attack() * 0.7;
  let cut_color = vec3<f32>(1.0, 1.0, 1.0) * cut;

  return vec4<f32>(prev + inject + cut_color, 1.0);
}
