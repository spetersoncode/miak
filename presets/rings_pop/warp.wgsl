// rings_pop — warp pass. Discrete rings spawn on transients; old rings
// persist via feedback and drift outward. Two trigger channels (beat() and
// bass_attack()) keep the rate of pops visibly tied to the music even on
// material where the beat detector is sparse.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let center = vec2<f32>(0.5, 0.5);
  let p = aspect_uv(in.uv);
  let r = length(p);

  // Audio-reactive outward flow speed. Quiet material keeps the floor;
  // loud sections accelerate the existing rings outward.
  let zoom = max(p_expand(), 1.001)
           + bass_attack() * 0.03
           + beat() * 0.02;
  let prev_uv = (in.uv - center) / zoom + center;
  let prev = textureSample(input_main, input_sampler, prev_uv).rgb * p_decay();

  // Primary ring: spawns on detected beats. Centroid tints it.
  let w = max(p_ring_width(), 0.005);
  let beat_ring = exp(-pow((r - 0.06) / w, 2.0));
  let beat_tint = mix(
    vec3<f32>(1.0, 0.5, 0.25),
    vec3<f32>(0.6, 0.9, 1.0),
    centroid(),
  );
  let inject_beat = beat_ring * beat() * 2.4 * beat_tint;

  // Secondary ring: spawns on bass transients (often firing on hits the
  // beat detector misses, like off-grid kicks). At a different radius so
  // the two channels visibly stack instead of overlapping.
  let bass_ring = exp(-pow((r - 0.10) / (w * 1.2), 2.0));
  let inject_bass = bass_ring * bass_attack() * 1.4
                  * vec3<f32>(1.0, 0.4, 0.2);

  // Bass-driven core: bright at center, pumps continuously with bass.
  let core = exp(-r * r * 120.0)
           * (0.2 + bass() * 1.2)
           * vec3<f32>(0.95, 0.55, 0.3);

  // Treble shimmer riding on existing rings.
  let shimmer = sparks(in.uv, 32.0, 0.90) * treble() * 0.6
              * vec3<f32>(0.9, 0.95, 1.0);

  return vec4<f32>(prev + inject_beat + inject_bass + core + shimmer, 1.0);
}
