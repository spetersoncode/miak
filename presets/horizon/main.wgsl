// horizon — synthwave perspective grid. Ground plane below the horizon
// line carries a neon grid that scrolls forward; bass widens the grid
// strokes, beat kicks the scroll forward. A half-disc sun above the
// horizon with horizontal stripe cuts. Stars in the upper sky.
// Direct-to-screen, Reinhard-tonemapped.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  // Coordinate convention: y in [-1, 1], horizon at y=0. x scaled by aspect
  // so circles stay round.
  let uv = vec2<f32>((in.uv.x - 0.5) * 2.0 * aspect, (in.uv.y - 0.5) * 2.0);
  // Flip y so positive = up (screen y is top-down in the source uv).
  let p = vec2<f32>(uv.x, -uv.y);
  let t = preset_time();
  let horizon_y = 0.0;

  var col: vec3<f32>;

  if (p.y > horizon_y) {
    // ---- Sky ----
    // Vertical gradient from horizon (warm) to zenith (deep purple).
    let s = clamp(p.y / 1.0, 0.0, 1.0);
    let sky_lo = vec3<f32>(0.45, 0.08, 0.40);
    let sky_hi = vec3<f32>(0.05, 0.02, 0.12);
    col = mix(sky_lo, sky_hi, s);

    // Sun: half-disc whose top is at sun_y. Below sun_y the sun is cut by
    // horizontal stripes that widen toward the horizon, the synthwave
    // signature. Color graduates yellow → magenta down the disc.
    let sun_y = 0.45;
    let sun_r = max(p_sun_r(), 0.10);
    let sd = length(p - vec2<f32>(0.0, sun_y)) - sun_r;
    if (sd < 0.0) {
      let grad = clamp((sun_y + sun_r - p.y) / (2.0 * sun_r), 0.0, 1.0);
      var sun = mix(vec3<f32>(1.0, 0.85, 0.30), vec3<f32>(1.0, 0.20, 0.50), grad);
      // Stripe cuts in the lower half: density grows toward the horizon.
      let dy = sun_y - p.y;  // 0 at top of sun, +sun_r at bottom
      if (dy > 0.0) {
        let stripe_freq = mix(8.0, 36.0, clamp(dy / sun_r, 0.0, 1.0));
        let stripe = step(0.55, fract(dy * stripe_freq - t * 0.2));
        if (stripe > 0.5) {
          sun = sky_lo;  // cut color matches sky directly behind so it reads as bands
        }
      }
      col = sun * (1.0 + beat() * 0.25);
    }

    // Stars: only in the upper third of the sky, gated bright so they read
    // as pinpoints. `sparks` uses g.time so they keep twinkling across
    // preset cycles instead of resetting.
    let star_mask = ramp(p.y, 0.20, 0.80);
    let star = sparks(in.uv * vec2<f32>(2.0, 1.2), 90.0, 0.94);
    col = col + vec3<f32>(0.85, 0.92, 1.0) * star * 0.45 * star_mask;
  } else {
    // ---- Ground ----
    // Perspective: a ground point at world depth z projects to screen
    // y = -horizon_height / z (where horizon_height = 1). Inverting gives
    // depth = -horizon_height / p.y for p.y < 0. Larger |p.y| = closer.
    let depth = 1.0 / max(-p.y, 1e-3);
    // Scroll the world z forward over time so the grid lines slide toward us.
    let scroll = preset_time() * (max(p_scroll(), 0.0) + beat() * p_beat_kick());
    let world_z = depth + scroll;
    let world_x = p.x * depth;

    // Grid lines at integer world_x and world_z. Convert to a band thickness
    // that's constant on screen: lines should look the same width near and
    // far, so we divide the line-width threshold by depth.
    let dz = abs(fract(world_z) - 0.5);
    let dx = abs(fract(world_x) - 0.5);
    let lw = (0.04 + bass() * 0.06) / depth;
    let line_z = 1.0 - ramp(dz, 0.0, lw);
    let line_x = 1.0 - ramp(dx, 0.0, lw * 1.2);
    let line = max(line_z, line_x);

    // Two-color neon: cyan/magenta toggle slowly.
    let c1 = vec3<f32>(0.20, 0.95, 0.95);
    let c2 = vec3<f32>(0.95, 0.20, 0.95);
    let neon = mix(c1, c2, 0.5 + 0.5 * sin(preset_time() * 0.4 + centroid() * TAU));

    // Ground base: dark purple. Fades toward the horizon so distant grid
    // doesn't visibly tile to infinity.
    let fade = ramp(-p.y, 0.0, 0.7);
    let base = vec3<f32>(0.06, 0.02, 0.10);
    col = base + neon * line * (0.6 + treble() * 0.6);
    col = col * fade;
  }

  // Horizon glow: a thin emissive band right at the horizon line.
  let horizon_glow = exp(-pow(p.y * 38.0, 2.0)) * (0.45 + level() * 0.5);
  col = col + vec3<f32>(1.0, 0.55, 0.35) * horizon_glow;

  return vec4<f32>(reinhard(col), 1.0);
}
