// truchet — square Truchet tiling: each tile contains two quarter-circle
// arcs, oriented one of two ways depending on a per-cell hash. Each beat
// re-rolls a fraction of the tiles; bass widens the arcs; mid_attack
// flips occasional tiles for a cascading feel. Direct-to-screen.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let period = max(p_period(), 0.04);
  let cell = floor(p / period);
  // Local coordinate inside the cell, in [0, period].
  let local = p / period - cell;

  // Per-cell orientation: hash + a beat-locked re-roll mixed in so each
  // beat changes the tiling pattern incrementally rather than all at once.
  let beat_seed = floor(preset_time() * bpm() / 60.0);
  let h_static = hash21(cell);
  let h_beat = hash21(cell + vec2<f32>(beat_seed * 0.31, 11.0));
  let mixin = mid_attack() * 0.5 + 0.05;
  let h = mix(h_static, h_beat, mixin);
  let flip = step(0.5, h);

  // Arc centers depend on flip: either the (0,0)+(1,1) corners, or the
  // (1,0)+(0,1) corners. Distance to each arc.
  let r_arc = 0.5;  // quarter-circle radius in tile-local units
  var d1 = 0.0;
  var d2 = 0.0;
  if (flip > 0.5) {
    d1 = length(local - vec2<f32>(0.0, 0.0)) - r_arc;
    d2 = length(local - vec2<f32>(1.0, 1.0)) - r_arc;
  } else {
    d1 = length(local - vec2<f32>(1.0, 0.0)) - r_arc;
    d2 = length(local - vec2<f32>(0.0, 1.0)) - r_arc;
  }
  // Distance to either arc — whichever is closer.
  let d = min(abs(d1), abs(d2));

  // Thickness: bass widens the arcs.
  let w = max(p_thickness(), 0.04) * (0.7 + bass() * 0.9);
  // Convert SDF distance to brightness via a soft band centered on the arc.
  let arc = 1.0 - ramp(d, w * 0.4, w);

  // Per-cell hue scrolls with preset_time and centroid; the hash spreads
  // it across the wheel so adjacent cells are visibly different colors.
  let hue = fract(h_static * 0.4 + preset_time() * p_hue_rate() + centroid() * 0.3);
  let v = arc * (0.6 + beat() * 0.7 + treble() * 0.4);
  let col = palette_v(hue, v);

  // Bright corner dots where 4 arcs meet — only visible on beat.
  let corner = step(length(local - vec2<f32>(0.5)), 0.05) * beat() * 1.2;
  return vec4<f32>(reinhard(col + vec3<f32>(corner)), 1.0);
}
