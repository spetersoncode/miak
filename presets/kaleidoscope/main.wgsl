// kaleidoscope — N-fold rotational symmetry sampling the spectrum along radius.
// Each wedge mirrors the others; spectrum bins paint colored arcs that pump
// outward as energy in that frequency rises.

const PI: f32 = 3.141592653589793;
const TAU: f32 = 6.283185307179586;

fn palette(t: f32, v: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.20, 0.55);
  let base = a + b * cos(TAU * (c * t + d));
  return clamp(base * (0.4 + v * 0.9), vec3<f32>(0.0), vec3<f32>(1.4));
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  let p = (in.uv - vec2<f32>(0.5, 0.5)) * vec2<f32>(aspect, 1.0);
  let r = length(p);
  var theta = atan2(p.y, p.x);

  // Fold into one wedge of width TAU/N, mirroring alternate wedges
  // so the boundary lines up seamlessly.
  let n = max(p_segments(), 2.0);
  let wedge = TAU / n;
  let k = floor((theta + PI) / wedge);
  theta = (theta + PI) - k * wedge;
  if ((u32(k) & 1u) == 1u) {
    theta = wedge - theta;
  }

  // Sample spectrum at radius (low frequencies near center, highs near edge).
  // Beat punches the radial scale outward so peaks "explode" briefly.
  let radial_scale = 1.0 + beat() * p_spectrum_kick();
  let s = spec(clamp(r * radial_scale, 0.0, 1.0));

  // Two soft rings per wedge, modulated by spectrum and time.
  let arc_a = exp(-pow((r - 0.18) * 8.0, 2.0)) * (0.6 + s * 2.5);
  let arc_b = exp(-pow((r - 0.38) * 6.0, 2.0)) * (0.4 + s * 2.0);

  // Angular shimmer inside the wedge — narrow stripes that move with mid energy.
  let shimmer = sin(theta * 16.0 + g.time * 1.3 + mid_attack() * 6.0) * 0.5 + 0.5;
  let body = (arc_a + arc_b) * (0.4 + shimmer * 0.8);

  // Bright center glow that pulses with bass.
  let glow = exp(-r * 7.0) * (0.6 + bass() * 2.4 + beat() * 1.4);

  let v = body + glow;
  let hue = fract(g.time * p_hue_speed() + theta / TAU + bass() * 0.3 + s * 0.4);
  return vec4<f32>(palette(hue, v), 1.0);
}
