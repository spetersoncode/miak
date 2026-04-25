// fluid — blit pass. Reinhard tone-map the HDR feedback buffer.

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let c = textureSample(input_main, input_sampler, in.uv).rgb;
  return vec4<f32>(c / (1.0 + c), 1.0);
}
