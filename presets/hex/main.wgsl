// hex — pointy-top hexagonal lattice. Each cell radially maps to a
// spectrum bin (center=bass, rim=treble) and lights with that bin's
// energy. Hue is a smooth radial gradient so the screen reads as one
// coherent figure rather than a confetti of per-cell colors. Edges
// glow white on treble + beat. Direct-to-screen, Reinhard-tonemapped.

// Pointy-top hex lattice via two interleaved rectangular grids of size
// (1, sqrt(3)). Centers form a regular hex lattice with horizontal
// spacing 1 and apothem 0.5. See https://iquilezles.org/articles/hexcoords/
// Returns (local_xy, cell_id_xy): local is the position relative to the
// nearest cell center, cell is the stable per-cell identifier (in q-space).
fn hex_coord(p: vec2<f32>) -> vec4<f32> {
  let r = vec2<f32>(1.0, 1.7320508);
  let h = r * 0.5;
  let a_id = floor(p / r) * r + h;
  let a_local = p - a_id;
  let b_id = floor((p - h) / r) * r + r;
  let b_local = p - b_id;
  if (dot(a_local, a_local) < dot(b_local, b_local)) {
    return vec4<f32>(a_local, a_id);
  }
  return vec4<f32>(b_local, b_id);
}

// Signed distance to the boundary of a pointy-top hex with apothem 0.5.
// Edges: vertical sides (normal (±1, 0)) and four angled sides with
// normals (±0.5, ±sqrt(3)/2). By symmetry on q = abs(local), the relevant
// constraints are q.x and 0.5*q.x + (sqrt(3)/2)*q.y; max of those gives
// the worst-case (closest-to-outside) distance.
fn hex_sdf(p: vec2<f32>) -> f32 {
  let q = abs(p);
  return max(q.x, q.x * 0.5 + q.y * 0.8660254) - 0.5;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let p = aspect_uv(in.uv);
  let density = max(p_density(), 3.0);
  let q = p * density;

  let hc = hex_coord(q);
  let local = hc.xy;
  let cell = hc.zw;

  // Map cell position to a spectrum band. r_max chosen so most of the
  // screen fits inside the spectrum's [0,1] range — corners clamp.
  // Using spec_band() with a window of ±band_w around cell_r averages
  // ~8 bins per cell, so adjacent cells share parts of their bands
  // and a peak in one bin lights several neighboring cells smoothly
  // instead of one isolated bright dot.
  let r_max = density * 0.6;
  let cell_r = clamp(length(cell) / r_max, 0.0, 1.0);
  let band_w = 0.10;
  let band_e = spec_band(max(cell_r - band_w, 0.0),
                         min(cell_r + band_w, 1.0));

  // Distance from inside the cell toward the boundary. A 1-ramp gives a
  // thin bright band right at the edge (ed=0) that fades to dark at ed=ew.
  let edge_in = -hex_sdf(local);
  let ew = max(p_edge_width(), 0.02);
  let edge = 1.0 - ramp(edge_in, 0.0, ew);

  // Body brightness: low floor preserves the darker base look. Band gain
  // bumped to compensate for the spec_band averaging (which always reads
  // smaller than spec() peaks).
  let body = 0.08 + band_e * 2.4;
  // Smooth hue: radial gradient + slow time/centroid drift. No per-cell
  // hash term, so neighboring cells have similar (but not identical)
  // colors and the figure reads as one image.
  let hue = fract(cell_r * 0.6 + preset_time() * p_hue_rate() + centroid() * 0.4);

  let body_col = palette(hue) * body * (0.85 + level() * 0.4);
  let edge_col = vec3<f32>(0.95, 0.97, 1.0) * edge * (0.4 + treble() * 0.7 + beat() * 0.9);

  return vec4<f32>(reinhard(body_col + edge_col), 1.0);
}
