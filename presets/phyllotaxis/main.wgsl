// phyllotaxis — golden-angle spiral of N dots (Vogel's sunflower model).
// Each dot's radial position maps to a spectrum bin, so spectrum energy
// pulses outward through the spiral arms. Hue cycles around the wheel by
// dot index. The whole figure rotates slowly with a beat-locked twist.

const N: i32 = 220;
// Vogel's golden angle: pi * (3 - sqrt(5)). Adjacent dots in the index
// sequence land 137.5° apart, which is the one angle that doesn't cause
// any rational-fraction arm artifacts.
const GOLDEN_ANGLE: f32 = 2.39996323;

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);

  // Outer radius pumps on beat. Twist: a small rotation that grows with
  // beat_phase so the spiral "winds up" between beats.
  let outer = max(p_radius(), 0.10) * (1.0 + beat() * p_beat_kick());
  let twist = preset_time() * 0.10 + sin(TAU * beat_phase()) * 0.18;
  let dot_base = max(p_dot_size(), 0.005) * outer;

  var col = vec3<f32>(0.0);

  for (var i = 0; i < N; i = i + 1) {
    let fi = f32(i);
    let t = (fi + 0.5) / f32(N);  // ∈ (0, 1)
    // Vogel's spiral: r ∝ sqrt(i), theta = i * GOLDEN_ANGLE.
    let r = sqrt(t) * outer;
    let theta = fi * GOLDEN_ANGLE + twist;
    let pos = vec2<f32>(cos(theta), sin(theta)) * r;

    // Spectrum drives this dot's brightness; the radial mapping makes the
    // whole spiral act as a curled-up spectrum readout.
    let s = spec(t) * 1.4 + 0.06;
    // Larger dots toward the rim emphasize the edge motion; bass widens all.
    let dot_r = dot_base * (0.7 + t * 0.7) * (1.0 + bass() * 0.5);
    let d = p - pos;
    let g = exp(-dot(d, d) / max(dot_r * dot_r, 1e-5));

    let hue = fract(t * 0.85 + centroid() * 0.4 + preset_time() * 0.03);
    col = col + palette(hue) * g * s;
  }

  // Subtle central glow on bass; gives the spiral a heart instead of a hole.
  let core = exp(-dot(p, p) * 30.0) * (0.4 + bass() * 1.2);
  col = col + vec3<f32>(core);

  return vec4<f32>(reinhard(col), 1.0);
}
