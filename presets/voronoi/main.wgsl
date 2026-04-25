// voronoi — cellular grid with beat-lit cells and glowing edges. The
// per-cell helper is inline rather than promoted to the prelude (one
// consumer doesn't earn a slot, per the design guide).
//
// Returns vec3(d1, d2, cell_id_hash):
//   d1 = distance to nearest cell point
//   d2 = distance to second-nearest (d2 - d1 ≈ "edge-ness")
//   cell_id_hash ∈ [0,1) = stable identifier for the winning cell
fn voronoi_cells(p: vec2<f32>) -> vec3<f32> {
  let i = floor(p);
  let f = fract(p);
  var d1 = 8.0;
  var d2 = 8.0;
  var winner = vec2<f32>(0.0);
  for (var dy = -1; dy <= 1; dy = dy + 1) {
    for (var dx = -1; dx <= 1; dx = dx + 1) {
      let g = vec2<f32>(f32(dx), f32(dy));
      // Jitter each cell point inside its unit cell; oscillate slowly with
      // preset_time so cells breathe instead of standing still.
      let h = hash22(i + g);
      let jitter = vec2<f32>(
        0.5 + 0.45 * sin(preset_time() * 0.3 + h.x * TAU),
        0.5 + 0.45 * cos(preset_time() * 0.27 + h.y * TAU),
      );
      let r = g + jitter - f;
      let d = dot(r, r);
      if (d < d1) {
        d2 = d1;
        d1 = d;
        winner = i + g;
      } else if (d < d2) {
        d2 = d;
      }
    }
  }
  let id = hash21(winner);
  return vec3<f32>(sqrt(d1), sqrt(d2), id);
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let density = max(p_density(), 2.0);
  // Scale into Voronoi space so density cells fit across the wider axis.
  let q = p * density;

  let cell = voronoi_cells(q);
  let d1 = cell.x;
  let edge = cell.y - d1;
  let id = cell.z;

  // Cell body brightness: dark by default, lifts on beat for cells whose id
  // matches a beat-derived gate. Each beat re-rolls which cells light.
  let beat_seed = floor(preset_time() * bpm() / 60.0);
  let beat_gate = hash21(vec2<f32>(beat_seed, 17.0));
  let cell_lit = step(0.55, fract(id * 7.31 + beat_gate));
  let body = (0.18 + cell_lit * p_beat_lift() * (0.5 + beat() * 1.6))
           * (0.6 + bass() * 0.7);

  // Edge brightness: thin glow at the boundary between cells.
  // `edge` (= d2 - d1) is small near a boundary, large inside a cell.
  let ew = max(p_edge_width(), 0.005);
  let edge_v = (1.0 - ramp(edge, ew, ew + 0.04)) * (0.8 + treble() * 1.2);

  // Per-cell hue: stable identifier scrolls with preset_time + centroid.
  let hue = fract(id * 0.83 + centroid() * 0.4 + preset_time() * 0.05);
  let v = body + edge_v;
  let col = palette_v(hue, v);

  return vec4<f32>(reinhard(col), 1.0);
}
