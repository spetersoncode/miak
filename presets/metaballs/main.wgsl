// metaballs — N soft blobs orbiting and merging via smooth_min. Each blob
// has its own hue (per-ball hash); colors blend smoothly in the merger
// zones via a per-ball weighting pass that runs alongside the SDF.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let count = clamp(p_count(), 2.0, 7.0);
  let n = i32(count);
  let blend = max(p_blend(), 0.01);
  let r0 = max(p_radius(), 0.04) * (1.0 + bass() * 0.6);

  // Combined SDF of N blobs + per-ball color weighting in one loop.
  var d = 1e3;
  var col_sum = vec3<f32>(0.0);
  var weight_sum = 0.0;
  for (var i = 0; i < 7; i = i + 1) {
    if (i >= n) { break; }
    let h = hash22(vec2<f32>(f32(i) * 13.7, 91.3));
    let orbit_r = 0.22 + h.x * 0.18;
    let speed = 0.4 + h.y * 0.6;
    let phase = TAU * (h.x + speed * preset_time() * 0.18);
    let center = vec2<f32>(cos(phase), sin(phase * 1.13 + h.y * TAU)) * orbit_r;
    let di = sdf_circle(p - center, r0 * (0.7 + h.y * 0.6));
    d = smooth_min(d, di, blend);

    // Per-ball color: hash spreads hues across a slice of the wheel so
    // adjacent blobs are visibly distinct but not garish. Centroid biases
    // the slice toward warm/cool with the music.
    let ball_hue = fract(0.55 + h.y * 0.45 + centroid() * 0.2);
    let ball_col = hsv2rgb(ball_hue, 0.85, 1.0);

    // Weight by signed distance: high near and inside this ball, falls
    // off fast outside. Clamping di on the inside keeps a single ball
    // from completely dominating its interior — there's still some bleed
    // from neighbors when they're close.
    let weight = exp(-clamp(di, -0.05, 1.0) * 25.0);
    col_sum = col_sum + ball_col * weight;
    weight_sum = weight_sum + weight;
  }
  let ball_color = col_sum / max(weight_sum, 1e-4);

  // Soft inside/outside transition.
  let body = 1.0 - ramp(d, -0.02, 0.04);
  // Edge halo so the blobs glow against the background.
  let halo = exp(-pow(max(d, 0.0) * 12.0, 2.0)) * 0.6;
  // Treble paints a sparkly highlight on the leading edge.
  let edge_spark = ramp(-d, -0.005, 0.012) * (1.0 - body) * treble() * 1.2;

  let v = body * (0.7 + bass_attack() * 0.6) + halo + edge_spark;
  return vec4<f32>(reinhard(ball_color * v), 1.0);
}
