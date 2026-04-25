// trails.blit — Reinhard tonemap of the HDR feedback buffer.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let c = textureSample(input_main, input_sampler, in.uv).rgb;
  let mapped = c / (1.0 + c);
  return vec4<f32>(mapped, 1.0);
}
