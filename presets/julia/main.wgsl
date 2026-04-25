// julia — animated Julia set. Cycles through hand-picked c values that sit
// on or just past Mandelbrot bulb boundaries (dragon, rabbit, dendrite,
// Siegel disk, classic spirals…) so the topology actually shifts every few
// seconds instead of wobbling inside one stable bulb. Audio adds a small
// drift around the current anchor; beat punches a brief zoom-in. Smooth
// iteration coloring (log2(log2|z|)) kills boundary banding.

// Hand-picked c values where the Julia set is visually rich. Interior bulb
// points give boring filled blobs — every entry here lives on or fractionally
// past a bulb edge. Switch is used because WGSL won't accept dynamic indexing
// of a `let` array.
fn julia_anchor(idx: u32) -> vec2<f32> {
  switch (idx) {
    case 0u: { return vec2<f32>(-0.7269,  0.1889); }   // dragon
    case 1u: { return vec2<f32>(-0.8,     0.156);  }   // crinkled spiral
    case 2u: { return vec2<f32>(-0.122,   0.745);  }   // Douady's rabbit
    case 3u: { return vec2<f32>( 0.285,   0.01);   }   // dendrite filaments
    case 4u: { return vec2<f32>(-0.391,  -0.587);  }   // Siegel disk
    case 5u: { return vec2<f32>(-0.7,     0.27015);}   // classic spiral
    case 6u: { return vec2<f32>( 0.355,   0.355);  }   // curls
    default: { return vec2<f32>(-1.25,    0.0);    }   // basilica edge
  }
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let aspect = g.resolution.x / g.resolution.y;
  // Zoom breath frames the set tight: most rich Julia structure lives within
  // ±0.8 in the complex plane, and we want the y half-range a bit smaller
  // than that so the shape actually fills the screen. Beat kicks pull in
  // further on top of the breath.
  let zoom_breath = 0.7 + 0.15 * sin(preset_time() * 0.08);
  let zoom = zoom_breath - beat() * p_beat_zoom();
  var p = (in.uv - vec2<f32>(0.5)) * vec2<f32>(aspect, 1.0) * zoom * 2.0;
  p = rot2(preset_time() * 0.05) * p;

  // Cycle through anchors; smoothstep blends the transition so we don't get
  // a discrete jump between fractals.
  let cycle = max(p_cycle(), 1.0);
  let phase = preset_time() / cycle;
  let i0 = u32(floor(phase)) % 8u;
  let i1 = (i0 + 1u) % 8u;
  let blend = smoothstep(0.0, 1.0, fract(phase));
  let c_base = mix(julia_anchor(i0), julia_anchor(i1), blend);

  // Audio-driven drift on top. Kept moderate so we stay in the rich
  // neighborhood of each anchor instead of overshooting into a stable bulb.
  // Drift periods (~14–16s) are faster than the anchor cycle so that even
  // when the macro-morph is between transitions, the surface keeps squirming.
  let drive = p_c_drive();
  let c = c_base + drive * vec2<f32>(
    sin(preset_time() * 0.42 + bass() * 1.8),
    cos(preset_time() * 0.36 + mid()  * 1.6),
  );

  var z = p;
  let max_iter = u32(clamp(p_iters(), 16.0, 192.0));
  var i: u32 = 0u;
  loop {
    if (i >= max_iter) { break; }
    let zx = z.x * z.x - z.y * z.y + c.x;
    let zy = 2.0 * z.x * z.y + c.y;
    z = vec2<f32>(zx, zy);
    if (dot(z, z) > 256.0) { break; }
    i = i + 1u;
  }

  // Inside the set: near-black with a subtle audio glow so it's not just dead.
  if (i >= max_iter) {
    let glow = vec3<f32>(0.05, 0.04, 0.08) * (1.0 + bass() * 0.7);
    return vec4<f32>(reinhard(glow), 1.0);
  }

  // Smooth iteration count: log(log(|z|)) correction. With escape radius 16
  // (|z|² > 256), this turns iso-iteration bands into a continuous gradient.
  let mag = max(length(z), 1.0001);
  let smooth_iter = f32(i) - log2(log2(mag));
  let t = smooth_iter / f32(max_iter);

  let hue = fract(t * 1.4 + preset_time() * 0.04 + centroid() * 0.5);
  // Bright near the boundary, attenuates deeper so the interior reads as foreground.
  let edge = 1.0 - ramp(t, 0.0, 0.85);
  let v = 0.5 + edge * 0.9 + treble() * 0.4 + beat() * 0.5;
  return vec4<f32>(reinhard(palette_v(hue, v)), 1.0);
}
