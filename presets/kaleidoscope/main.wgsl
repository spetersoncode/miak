// kaleidoscope — N-fold rotational symmetry sampling the spectrum along radius.
// Rings drift outward over time and pulse with the spectrum; alternate wedges
// mirror so seams line up. Reinhard-tonemapped inline.

const PI: f32 = 3.141592653589793;
const TAU: f32 = 6.283185307179586;

fn palette(t: f32, v: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.33, 0.67);
  let base = a + b * cos(TAU * (c * t + d));
  return base * (0.4 + v * 0.8);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  let p = (in.uv - vec2<f32>(0.5, 0.5)) * vec2<f32>(aspect, 1.0);
  let r = length(p);
  var theta = atan2(p.y, p.x);

  // Fold into one wedge of width TAU/N, mirroring alternate wedges so the
  // boundary lines up seamlessly. All per-fragment quantities downstream
  // must be functions of (r, folded theta) only — anything that depends on
  // k (the wedge index) shows up as a hard line at the wedge boundary.
  let n = max(p_segments(), 2.0);
  let wedge = TAU / n;
  let k = floor((theta + PI) / wedge);
  theta = (theta + PI) - k * wedge;
  if ((u32(k) & 1u) == 1u) {
    theta = wedge - theta;
  }

  // Sample spectrum at radius. Beat punches the radial scale outward so
  // peaks "explode" briefly.
  let radial_scale = 1.0 + beat() * p_spectrum_kick();
  let s = spec(clamp(r * radial_scale, 0.0, 1.0));

  // Two soft rings, drifting outward with time and pulsing on beat.
  let r0_a = 0.18 + 0.06 * sin(g.time * 0.4 + bass() * 1.2);
  let r0_b = 0.40 + 0.08 * sin(g.time * 0.27 - 1.0 + mid() * 1.5);
  let arc_a = exp(-(r - r0_a) * (r - r0_a) * 64.0) * (0.6 + s * 2.5);
  let arc_b = exp(-(r - r0_b) * (r - r0_b) * 36.0) * (0.4 + s * 2.0);

  // Angular shimmer inside the wedge — narrow stripes that move with mid energy.
  let shimmer = sin(theta * 16.0 + g.time * 1.3 + mid_attack() * 6.0) * 0.5 + 0.5;
  let body = (arc_a + arc_b) * (0.4 + shimmer * 0.8);

  // Bright center glow that pulses with bass.
  let glow = exp(-r * 7.0) * (0.6 + bass() * 2.4 + beat() * 1.4);

  let v = body + glow;
  let hue = fract(g.time * p_hue_speed() + theta / TAU + bass() * 0.3 + s * 0.4);
  let raw = palette(hue, v);
  let mapped = raw / (vec3<f32>(1.0) + raw);
  return vec4<f32>(mapped, 1.0);
}
