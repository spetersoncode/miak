// plasma — classic sin-wave plasma. Single pass, no feedback or spectrum.
// Demonstrates that params alone are enough for a clean, tunable preset.

const TAU: f32 = 6.283185307179586;

fn palette(t: f32) -> vec3<f32> {
  let a = vec3<f32>(0.5, 0.5, 0.5);
  let b = vec3<f32>(0.5, 0.5, 0.5);
  let c = vec3<f32>(1.0, 1.0, 1.0);
  let d = vec3<f32>(0.0, 0.10, 0.20);
  return a + b * cos(TAU * (c * t + d));
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  let p = (in.uv - vec2<f32>(0.5, 0.5)) * vec2<f32>(aspect, 1.0);
  let t = g.time;
  let d = p_density();

  // Layered sin waves at different angles → smooth interference plasma.
  // Treble nudges the speed of the fastest layer for a shimmer feel.
  let v1 = sin(p.x * d + t * 1.1);
  let v2 = sin(p.y * d * 0.9 - t * 0.8);
  let v3 = sin((p.x + p.y) * d * 0.7 + t * 1.4);
  let v4 = sin(length(p) * d * 1.3 + t * 2.0 + treble() * 5.0);
  let plasma = (v1 + v2 + v3 + v4) * 0.25;

  // Beat clamps the brightness floor up briefly; bass shifts hue phase.
  let brightness = 0.55 + beat() * 0.35 + level() * 0.25;
  let hue = fract(plasma * 0.5 + t * 0.07 + bass() * p_hue_drive());
  return vec4<f32>(palette(hue) * brightness, 1.0);
}
