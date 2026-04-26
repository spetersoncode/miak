// Overlay pass: preset name + FPS (top-left, OVERLAY_FLAG_NAME),
// audio band bars + beat dot + spectrum graph (OVERLAY_FLAG_SPECTRUM),
// help panel (centered, OVERLAY_FLAG_HELP), and an always-visible toast
// that fades over ~1.2s. Alpha-blended on top of the preset's screen output.

struct OverlayUniform {
  resolution: vec2<f32>,
  char_count: u32,
  flags: u32,                              // bit 0: name+fps, bit 1: spectrum+bars+beat, bit 2: help
  bands: vec4<f32>,
  attacks: vec4<f32>,
  auto_advance_secs: f32,
  help_lines: u32,
  help_cols: u32,
  fps: f32,
  toast_age_secs: f32,
  toast_char_count: u32,
  _pad0: u32,
  _pad1: u32,
  text: array<vec4<u32>, 16>,              // 64 chars, packed
  help_text: array<vec4<u32>, 120>,        // 12 lines x 40 cols = 480 chars / 4 = 120 vec4u
  toast_text: array<vec4<u32>, 12>,        // 48 chars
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

fn get_help_char(i: u32) -> u32 {
  let v = ov.help_text[i / 4u];
  let comp = i % 4u;
  if (comp == 0u) { return v.x; }
  if (comp == 1u) { return v.y; }
  if (comp == 2u) { return v.z; }
  return v.w;
}

fn get_toast_char(i: u32) -> u32 {
  let v = ov.toast_text[i / 4u];
  let comp = i % 4u;
  if (comp == 0u) { return v.x; }
  if (comp == 1u) { return v.y; }
  if (comp == 2u) { return v.z; }
  return v.w;
}

fn rect_contains(p: vec2<f32>, r0: vec2<f32>, r1: vec2<f32>) -> bool {
  return p.x >= r0.x && p.x < r1.x && p.y >= r0.y && p.y < r1.y;
}

fn sample_glyph(cc: u32, gx: u32, gy: u32) -> f32 {
  if (cc < 32u || cc > 126u) { return 0.0; }
  if (gx >= 8u || gy >= 8u) { return 0.0; }
  let tex_y = i32((cc - 32u) * 8u + gy);
  return textureLoad(font, vec2<i32>(i32(gx), tex_y), 0).r;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let px = in.uv * ov.resolution;

  let scale = 2.0;
  let cell_w = 8.0 * scale;
  let cell_h = 8.0 * scale;
  let pad = 14.0;

  // Text region (preset name): top-left.
  let text_w = f32(ov.char_count) * cell_w;
  let text_y0 = pad;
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

  let show_name = (ov.flags & 1u) != 0u;
  let show_spectrum = (ov.flags & 2u) != 0u;
  let show_help = (ov.flags & 4u) != 0u;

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

  // ---- Preset name background panel (title only; FPS lives at top-right)
  if (show_name && ov.char_count > 0u && rect_contains(px, text_box0, text_box1)) {
    out_color = vec3<f32>(0.0);
    out_alpha = 0.45;
  }

  // ---- Preset name glyphs
  if (show_name && ov.char_count > 0u && rect_contains(px, vec2<f32>(text_x0, text_y0),
                                                vec2<f32>(text_x0 + text_w, text_y0 + cell_h))) {
    let local = px - vec2<f32>(text_x0, text_y0);
    let char_idx = u32(floor(local.x / cell_w));
    if (char_idx < ov.char_count) {
      let cc = get_char(char_idx);
      let in_x = local.x - f32(char_idx) * cell_w;
      let in_y = local.y;
      let gx = u32(floor(in_x / scale));
      let gy = u32(floor(in_y / scale));
      let v = sample_glyph(cc, gx, gy);
      if (v > 0.5) {
        out_color = vec3<f32>(1.0);
        out_alpha = 1.0;
      }
    }
  }

  // ---- FPS readout (top-right, "FPS NNN" right-aligned). Sits to the left
  //      of where the bars region is — that position is fixed regardless of
  //      whether spectrum is on, so the layout doesn't shift.
  let fps_text_w = 7.0 * cell_w;
  // 32px gap leaves room for the beat dot (16px wide) when spectrum is on.
  let fps_x0 = bars_x0 - 32.0 - fps_text_w;
  let fps_y0 = pad;
  let fps_panel_x0 = fps_x0 - 4.0;
  let fps_panel_y0 = fps_y0 - 4.0;
  let fps_panel_x1 = fps_x0 + fps_text_w + 4.0;
  let fps_panel_y1 = fps_y0 + cell_h + 4.0;
  if (show_name && rect_contains(px, vec2<f32>(fps_panel_x0, fps_panel_y0),
                                      vec2<f32>(fps_panel_x1, fps_panel_y1))) {
    if (out_alpha < 0.45) {
      out_color = vec3<f32>(0.0);
      out_alpha = 0.35;
    }
  }
  if (show_name && rect_contains(px, vec2<f32>(fps_x0, fps_y0),
                                  vec2<f32>(fps_x0 + fps_text_w, fps_y0 + cell_h))) {
    // 999 cap is just defensive — real values track monitor refresh.
    let fps_int = u32(clamp(ov.fps, 0.0, 999.0));
    let h = fps_int / 100u;
    let t = (fps_int / 10u) % 10u;
    let o = fps_int % 10u;
    let local = px - vec2<f32>(fps_x0, fps_y0);
    let char_idx = u32(floor(local.x / cell_w));
    var cc: u32 = 0u;
    if (char_idx == 0u) { cc = 70u; }                // 'F'
    else if (char_idx == 1u) { cc = 80u; }           // 'P'
    else if (char_idx == 2u) { cc = 83u; }           // 'S'
    else if (char_idx == 3u) { cc = 32u; }           // ' '
    // Hundreds slot collapses to a leading space below 100, so 60 reads
    // as " 60" right-aligned and 144 reads as "144".
    else if (char_idx == 4u) { cc = select(48u + h, 32u, h == 0u); }
    else if (char_idx == 5u) { cc = 48u + t; }
    else if (char_idx == 6u) { cc = 48u + o; }
    if (cc != 0u) {
      let in_x = local.x - f32(char_idx) * cell_w;
      let in_y = local.y;
      let gx = u32(floor(in_x / scale));
      let gy = u32(floor(in_y / scale));
      let v = sample_glyph(cc, gx, gy);
      if (v > 0.5) {
        out_color = vec3<f32>(0.75, 0.85, 1.0);
        out_alpha = 0.85;
      }
    }
  }

  // ---- Bars background panel (now grouped with spectrum)
  if (show_spectrum && rect_contains(px, bars_box0, bars_box1)) {
    if (out_alpha < 0.45) {
      out_color = vec3<f32>(0.0);
      out_alpha = 0.35;
    }
  }

  // ---- Bars
  if (show_spectrum && rect_contains(px, vec2<f32>(bars_x0, bars_y0),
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
  if (show_spectrum && d < 8.0) {
    let b = clamp(ov.attacks.w, 0.0, 1.0);
    let dot_a = max(0.25, b);
    let dot_c = mix(vec3<f32>(0.4, 0.0, 0.0), vec3<f32>(1.0, 0.25, 0.25), b);
    out_color = dot_c;
    out_alpha = dot_a;
  }

  // ---- Toast (centered banner that fades over ~1.2s). Always visible
  //      regardless of name/spectrum flags so users get feedback even when
  //      the rest of the HUD is hidden.
  if (ov.toast_char_count > 0u) {
    // Visible for the first ~half, then linearly fade.
    let toast_alpha = clamp(1.0 - max(0.0, ov.toast_age_secs - 0.6) / 0.6, 0.0, 1.0);
    if (toast_alpha > 0.0) {
      let t_scale = 2.0;
      let t_cell_w = 8.0 * t_scale;
      let t_cell_h = 8.0 * t_scale;
      let t_text_w = f32(ov.toast_char_count) * t_cell_w;
      let t_pad_x = 12.0;
      let t_pad_y = 6.0;
      let t_panel_w = t_text_w + 2.0 * t_pad_x;
      let t_panel_h = t_cell_h + 2.0 * t_pad_y;
      let t_panel_x0 = floor((ov.resolution.x - t_panel_w) * 0.5);
      let t_panel_y0 = 70.0;
      let t_panel_x1 = t_panel_x0 + t_panel_w;
      let t_panel_y1 = t_panel_y0 + t_panel_h;
      if (rect_contains(px, vec2<f32>(t_panel_x0, t_panel_y0),
                            vec2<f32>(t_panel_x1, t_panel_y1))) {
        out_color = vec3<f32>(0.0);
        out_alpha = 0.55 * toast_alpha;
        let t_text_x = t_panel_x0 + t_pad_x;
        let t_text_y = t_panel_y0 + t_pad_y;
        let local = px - vec2<f32>(t_text_x, t_text_y);
        if (local.x >= 0.0 && local.y >= 0.0 && local.y < t_cell_h) {
          let char_idx = u32(floor(local.x / t_cell_w));
          if (char_idx < ov.toast_char_count) {
            let cc = get_toast_char(char_idx);
            let in_x = local.x - f32(char_idx) * t_cell_w;
            let in_y = local.y;
            let gx = u32(floor(in_x / t_scale));
            let gy = u32(floor(in_y / t_scale));
            let v = sample_glyph(cc, gx, gy);
            if (v > 0.5) {
              out_color = vec3<f32>(1.0, 0.95, 0.55);
              out_alpha = toast_alpha;
            }
          }
        }
      }
    }
  }

  // ---- Help panel (centered modal). Drawn last so it sits on top.
  if (show_help && ov.help_lines > 0u && ov.help_cols > 0u) {
    let h_scale = 2.0;
    let h_cell_w = 8.0 * h_scale;
    let h_cell_h = 8.0 * h_scale;
    let h_pad_inner = 18.0;
    let panel_w = f32(ov.help_cols) * h_cell_w + 2.0 * h_pad_inner;
    let panel_h = f32(ov.help_lines) * h_cell_h + 2.0 * h_pad_inner;
    let panel_x0 = floor((ov.resolution.x - panel_w) * 0.5);
    let panel_y0 = floor((ov.resolution.y - panel_h) * 0.5);
    let panel_x1 = panel_x0 + panel_w;
    let panel_y1 = panel_y0 + panel_h;
    if (rect_contains(px, vec2<f32>(panel_x0, panel_y0), vec2<f32>(panel_x1, panel_y1))) {
      // Panel background.
      out_color = vec3<f32>(0.0);
      out_alpha = 0.78;

      // Border (1px white-ish frame).
      let on_left = abs(px.x - panel_x0) < 1.0;
      let on_right = abs(px.x - (panel_x1 - 1.0)) < 1.0;
      let on_top = abs(px.y - panel_y0) < 1.0;
      let on_bottom = abs(px.y - (panel_y1 - 1.0)) < 1.0;
      if (on_left || on_right || on_top || on_bottom) {
        out_color = vec3<f32>(0.85, 0.85, 0.95);
        out_alpha = 0.95;
      }

      // Glyphs.
      let text_x = panel_x0 + h_pad_inner;
      let text_y = panel_y0 + h_pad_inner;
      let local = px - vec2<f32>(text_x, text_y);
      if (local.x >= 0.0 && local.y >= 0.0) {
        let line_idx = u32(floor(local.y / h_cell_h));
        let col_idx = u32(floor(local.x / h_cell_w));
        if (line_idx < ov.help_lines && col_idx < ov.help_cols) {
          let cc = get_help_char(line_idx * ov.help_cols + col_idx);
          let in_x = local.x - f32(col_idx) * h_cell_w;
          let in_y = local.y - f32(line_idx) * h_cell_h;
          let gx = u32(floor(in_x / h_scale));
          let gy = u32(floor(in_y / h_scale));
          let v = sample_glyph(cc, gx, gy);
          if (v > 0.5) {
            // Accent the heading line in a brighter tint.
            if (line_idx == 0u) {
              out_color = vec3<f32>(1.0, 0.95, 0.55);
            } else {
              out_color = vec3<f32>(1.0);
            }
            out_alpha = 1.0;
          }
        }
      }
    }
  }

  return vec4<f32>(out_color, out_alpha);
}
