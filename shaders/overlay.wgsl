// Overlay pass: preset name (bottom-left) + audio band bars (top-right) +
// beat indicator. Drawn with alpha blending on top of the preset's screen output.

struct OverlayUniform {
  resolution: vec2<f32>,
  char_count: u32,
  flags: u32,        // bit 0: draw bands+name overlay, bit 1: draw 256-bin spectrum graph
  bands: vec4<f32>,
  attacks: vec4<f32>,
  text: array<vec4<u32>, 16>,
};

@group(0) @binding(0) var<uniform> ov: OverlayUniform;
@group(0) @binding(1) var font: texture_2d<f32>;
@group(0) @binding(2) var spectrum: texture_1d<f32>;

struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

@vertex
fn vs_main(@builtin(vertex_index) idx: u32) -> VsOut {
  var p = array<vec2<f32>, 3>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>( 3.0, -1.0),
    vec2<f32>(-1.0,  3.0),
  );
  let xy = p[idx];
  var uv = (xy + vec2<f32>(1.0, 1.0)) * 0.5;
  uv.y = 1.0 - uv.y;
  var out: VsOut;
  out.pos = vec4<f32>(xy, 0.0, 1.0);
  out.uv = uv;
  return out;
}

fn get_char(i: u32) -> u32 {
  let v = ov.text[i / 4u];
  let comp = i % 4u;
  if (comp == 0u) { return v.x; }
  if (comp == 1u) { return v.y; }
  if (comp == 2u) { return v.z; }
  return v.w;
}

fn rect_contains(p: vec2<f32>, r0: vec2<f32>, r1: vec2<f32>) -> bool {
  return p.x >= r0.x && p.x < r1.x && p.y >= r0.y && p.y < r1.y;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let px = in.uv * ov.resolution;

  let scale = 2.0;
  let cell_w = 8.0 * scale;
  let cell_h = 8.0 * scale;
  let pad = 14.0;

  // Text region (preset name): bottom-left.
  let text_w = f32(ov.char_count) * cell_w;
  let text_y0 = ov.resolution.y - pad - cell_h;
  let text_x0 = pad;
  let text_box0 = vec2<f32>(text_x0 - 4.0, text_y0 - 4.0);
  let text_box1 = vec2<f32>(text_x0 + text_w + 4.0, text_y0 + cell_h + 4.0);

  // Bars region: top-right. 4 bars (bass, mid, treble, level) + beat dot.
  let bar_w = 10.0;
  let bar_gap = 6.0;
  let bar_h_max = 90.0;
  let bar_count = 4.0;
  let bars_total_w = bar_count * bar_w + (bar_count - 1.0) * bar_gap;
  let bars_x0 = ov.resolution.x - pad - bars_total_w;
  let bars_y0 = pad;
  let bars_box0 = vec2<f32>(bars_x0 - 4.0, bars_y0 - 4.0);
  let bars_box1 = vec2<f32>(bars_x0 + bars_total_w + 4.0, bars_y0 + bar_h_max + 4.0);

  var out_color = vec3<f32>(0.0);
  var out_alpha = 0.0;

  let show_bands = (ov.flags & 1u) != 0u;
  let show_spectrum = (ov.flags & 2u) != 0u;

  // ---- Spectrum graph (drawn first so text/bars paint over it).
  // Bottom strip, full-width, 256 bars matching the audio spectrum bins.
  // Reference lines at 0.5 and 1.0 help calibrate SPECTRUM_GAIN visually.
  if (show_spectrum) {
    let sg_h = 110.0;
    let sg_pad = 14.0;
    let sg_x0 = sg_pad;
    let sg_x1 = ov.resolution.x - sg_pad;
    let sg_y0 = ov.resolution.y - sg_pad - sg_h;
    let sg_y1 = ov.resolution.y - sg_pad;
    if (rect_contains(px, vec2<f32>(sg_x0, sg_y0), vec2<f32>(sg_x1, sg_y1))) {
      let sg_w = sg_x1 - sg_x0;
      // Background panel.
      out_color = vec3<f32>(0.0);
      out_alpha = 0.45;

      // Reference lines: dashed at v=1.0 (saturation) and v=0.5 (target peak).
      let y_one = sg_y1 - sg_h;
      let y_half = sg_y1 - sg_h * 0.5;
      let dashed = (u32(floor(px.x * 0.25)) & 1u) == 0u;
      if (abs(px.y - y_one) < 1.0 && dashed) {
        out_color = vec3<f32>(0.85, 0.20, 0.20);
        out_alpha = 0.85;
      } else if (abs(px.y - y_half) < 1.0 && dashed) {
        out_color = vec3<f32>(0.65, 0.65, 0.20);
        out_alpha = 0.7;
      }

      // Bars.
      let nbins = 256.0;
      let lx = px.x - sg_x0;
      let bin_f = lx / sg_w * nbins;
      let bin_i = i32(clamp(floor(bin_f), 0.0, nbins - 1.0));
      let v = clamp(textureLoad(spectrum, bin_i, 0).r, 0.0, 1.2);
      // Tiny gap between bars so they read as discrete; only when sg_w / 256 >> 1px.
      let frac = bin_f - floor(bin_f);
      let in_bar = frac > 0.10;
      let fill_y = sg_y1 - v * sg_h;
      if (in_bar && px.y >= fill_y) {
        // Color the bar by frequency: low bins red, high bins blue (intuitive EQ).
        let t = f32(bin_i) / (nbins - 1.0);
        let col = mix(
          mix(vec3<f32>(1.0, 0.30, 0.30), vec3<f32>(1.0, 0.85, 0.25), smoothstep(0.0, 0.4, t)),
          vec3<f32>(0.30, 0.75, 1.0),
          smoothstep(0.4, 1.0, t),
        );
        // Fade saturated bars white so it's visible when v >= 1.0.
        let over = smoothstep(0.95, 1.15, v);
        out_color = mix(col, vec3<f32>(1.0), over);
        out_alpha = 0.95;
      }
    }
  }

  // ---- Text background panel
  if (show_bands && ov.char_count > 0u && rect_contains(px, text_box0, text_box1)) {
    out_color = vec3<f32>(0.0);
    out_alpha = 0.45;
  }

  // ---- Glyphs
  if (show_bands && ov.char_count > 0u && rect_contains(px, vec2<f32>(text_x0, text_y0),
                                                vec2<f32>(text_x0 + text_w, text_y0 + cell_h))) {
    let local = px - vec2<f32>(text_x0, text_y0);
    let char_idx = u32(floor(local.x / cell_w));
    if (char_idx < ov.char_count) {
      let cc = get_char(char_idx);
      if (cc >= 32u && cc <= 126u) {
        let in_x = local.x - f32(char_idx) * cell_w;
        let in_y = local.y;
        let gx = u32(floor(in_x / scale));
        let gy = u32(floor(in_y / scale));
        if (gx < 8u && gy < 8u) {
          let tex_y = i32((cc - 32u) * 8u + gy);
          let v = textureLoad(font, vec2<i32>(i32(gx), tex_y), 0).r;
          if (v > 0.5) {
            out_color = vec3<f32>(1.0);
            out_alpha = 1.0;
          }
        }
      }
    }
  }

  // ---- Bars background panel
  if (show_bands && rect_contains(px, bars_box0, bars_box1)) {
    if (out_alpha < 0.45) {
      out_color = vec3<f32>(0.0);
      out_alpha = 0.35;
    }
  }

  // ---- Bars
  if (show_bands && rect_contains(px, vec2<f32>(bars_x0, bars_y0),
                        vec2<f32>(bars_x0 + bars_total_w, bars_y0 + bar_h_max))) {
    let lx = px.x - bars_x0;
    let bar_pitch = bar_w + bar_gap;
    let bar_idx = u32(floor(lx / bar_pitch));
    let in_bar_x = lx - f32(bar_idx) * bar_pitch;
    if (in_bar_x < bar_w && bar_idx < 4u) {
      var v = 0.0;
      var col = vec3<f32>(1.0);
      if (bar_idx == 0u) { v = ov.bands.x; col = vec3<f32>(1.0, 0.30, 0.30); }
      else if (bar_idx == 1u) { v = ov.bands.y; col = vec3<f32>(1.0, 0.85, 0.25); }
      else if (bar_idx == 2u) { v = ov.bands.z; col = vec3<f32>(0.30, 0.75, 1.0); }
      else { v = ov.bands.w; col = vec3<f32>(0.75, 0.75, 0.75); }
      v = clamp(v, 0.0, 1.0);
      let fill_y = bars_y0 + (1.0 - v) * bar_h_max;
      // faint bar track
      out_color = vec3<f32>(0.25);
      out_alpha = 0.55;
      if (px.y >= fill_y) {
        out_color = col;
        out_alpha = 0.95;
      }
    }
  }

  // ---- Beat dot (left of bars)
  let beat_center = vec2<f32>(bars_x0 - 18.0, bars_y0 + 10.0);
  let d = length(px - beat_center);
  if (show_bands && d < 8.0) {
    let b = clamp(ov.attacks.w, 0.0, 1.0);
    let dot_a = max(0.25, b);
    let dot_c = mix(vec3<f32>(0.4, 0.0, 0.0), vec3<f32>(1.0, 0.25, 0.25), b);
    out_color = dot_c;
    out_alpha = dot_a;
  }

  return vec4<f32>(out_color, out_alpha);
}
