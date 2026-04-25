// plasma — classic sin-wave plasma. Whole-frame modulation only: density,
// brightness floor, hue offset, layer phase. Anything radial would make this
// feel like kaleidoscope (see presets/README.md).

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let t = preset_time();

  // Bass dilates the wave density slightly so the whole pattern breathes.
  let d = p_density() * (1.0 + bass() * 0.3);

  // Layered sin waves at different angles → smooth interference plasma.
  // beat_phase locks the slowest layer to the perceived bar so the field
  // pulses with the music rather than free-running.
  let phase_lock = sin(TAU * beat_phase()) * 0.6;
  let v1 = sin(p.x * d + t * 1.1 + phase_lock);
  let v2 = sin(p.y * d * 0.9 - t * 0.8 + mid() * 3.0);
  let v3 = sin((p.x + p.y) * d * 0.7 + t * 1.4);
  let v4 = sin((p.x - p.y) * d * 1.3 + t * 2.0 + treble() * 5.0);
  let plasma = (v1 + v2 + v3 + v4) * 0.25;

  // Beat lifts the brightness floor briefly; centroid pushes the hue toward
  // the bright end of the palette during treble-heavy passages — gives bass
  // and treble visibly different colors instead of just different motion.
  let brightness = 0.55 + beat() * 0.35 + level() * 0.25;
  let hue = fract(plasma * 0.5 + t * 0.07
                  + bass() * p_hue_drive()
                  + centroid() * 0.5);
  return vec4<f32>(palette(hue) * brightness, 1.0);
}
