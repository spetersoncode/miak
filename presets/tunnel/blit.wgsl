// blit — tone-map the HDR feedback buffer to the display.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let c = textureSample(input_main, input_sampler, in.uv).rgb;
  // Reinhard tone map: keeps highlights from blowing out while letting
  // bright areas accumulate above 1.0 in the buffer.
  let mapped = c / (1.0 + c);
  return vec4<f32>(mapped, 1.0);
}
