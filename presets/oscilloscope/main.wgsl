// oscilloscope — three Lissajous curves drawn as glowing line bundles.
// Each curve has integer-ratio frequencies that drift on a slow morph,
// plus a phase that's pushed by audio. Drawn by sampling N points along
// the parametric curve and accumulating exp(-d²) glow per segment.
// Direct-to-screen, Reinhard-tonemapped.

const SEGMENTS: i32 = 96;
const CURVES: i32 = 3;

// Per-curve Lissajous parameters: freq pair (a,b), phase offset, hue.
// a and b morph slowly between integer ratios so the figure twists
// continuously instead of holding one shape.
fn lissajous(curve_idx: i32, s: f32) -> vec2<f32> {
  let fi = f32(curve_idx);
  // Three different base frequency pairs, each rotated by a slow morph
  // term. The morph mixes adjacent integer ratios so we pass through
  // visually-distinct shapes (3:2, 4:3, 5:4 etc.) over time.
  let morph = preset_time() * p_morph_rate() + fi * 0.41;
  let a = 3.0 + sin(morph) + bass() * 1.6;
  let b = 4.0 + cos(morph * 0.7) + mid() * 1.4;
  let phase_a = preset_time() * (0.6 + fi * 0.13) + treble_attack() * 1.2;
  let phase_b = preset_time() * (0.4 + fi * 0.11) + bass_attack() * 0.8;
  let scale = 0.42 - fi * 0.04;
  return vec2<f32>(
    sin(a * s * TAU + phase_a) * scale,
    sin(b * s * TAU + phase_b) * scale * 0.85,
  );
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let sharp = max(p_sharpness(), 200.0);
  let intensity = max(p_intensity(), 0.1);

  var col = vec3<f32>(0.0);

  for (var k = 0; k < CURVES; k = k + 1) {
    let fk = f32(k);
    let hue = fract(fk * 0.27 + preset_time() * 0.05 + centroid() * 0.4);
    let trace_color = palette(hue);
    var prev = lissajous(k, 0.0);
    // Sampling N small segments and using sdf_segment per pixel gives
    // continuous lines without aliasing. Cost: SEGMENTS * CURVES segment
    // distances per fragment; at 96 * 3 it's well under 1ms at 1080p.
    for (var i = 1; i <= SEGMENTS; i = i + 1) {
      let s = f32(i) / f32(SEGMENTS);
      let cur = lissajous(k, s);
      let d = sdf_segment(p, prev, cur);
      let glow = exp(-d * d * sharp);
      col = col + trace_color * glow * intensity;
      prev = cur;
    }
  }

  // Audio-reactive base wash so the screen isn't black when audio is loud
  // but the curves haven't moved into a given pixel.
  let bg = (0.06 + level() * 0.08 + beat() * 0.12)
         * palette(fract(centroid() * 0.7 + preset_time() * 0.02));

  return vec4<f32>(reinhard(col + bg), 1.0);
}
