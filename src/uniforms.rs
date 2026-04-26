use bytemuck::{Pod, Zeroable};

use crate::features::Features;

// Wire format shared with every WGSL preset (see shaders/prelude.wgsl).
// Layout matches WGSL uniform rules: vec2 + 2*f32 (offsets 0/8/12), then three vec4s
// at 16-aligned offsets 16, 32, 48. Total 64 bytes.
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable, Default)]
pub struct Globals {
    pub resolution: [f32; 2],
    pub time: f32,
    pub dt: f32,
    /// x=bass, y=mid, z=treble, w=level (all smoothed, 0..1)
    pub bands: [f32; 4],
    /// x=bass_attack, y=mid_attack, z=treble_attack, w=beat (fast envelopes + beat pulse)
    pub attacks: [f32; 4],
    /// x=preset_time, y=beat_phase, z=bpm, w=spectral_centroid
    pub extras: [f32; 4],
}

impl Globals {
    pub fn from_features(f: Features, resolution: [f32; 2], preset_time: f32) -> Self {
        Self {
            resolution,
            time: f.time,
            dt: f.dt,
            bands: [f.bass, f.mid, f.treble, f.level],
            attacks: [f.bass_attack, f.mid_attack, f.treble_attack, f.beat],
            extras: [preset_time, f.beat_phase, f.bpm, f.centroid],
        }
    }
}

pub const MAX_USER_PARAMS: usize = 16;

// Per-preset float knobs declared in preset.toml [params]. Packed into 4
// vec4s (64 bytes) for std140-friendly layout. Unused slots are zero.
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
pub struct UserParams {
    pub values: [[f32; 4]; 4],
}

impl Default for UserParams {
    fn default() -> Self {
        Self {
            values: [[0.0; 4]; 4],
        }
    }
}

impl UserParams {
    pub fn from_slice(vals: &[f32]) -> Self {
        let mut out = Self::default();
        for (i, v) in vals.iter().take(MAX_USER_PARAMS).enumerate() {
            out.values[i / 4][i % 4] = *v;
        }
        out
    }
}

// Compositor uniform: a single mix factor in 0..1, padded to a vec4 for
// std140 alignment. mix=1 → fully show curr (no fade), 0 → fully prev.
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable, Default)]
pub struct CompositorUniform {
    pub mix: f32,
    pub _pad: [f32; 3],
}

pub const OVERLAY_TEXT_LEN: usize = 64;
pub const OVERLAY_HELP_LINES: usize = 12;
pub const OVERLAY_HELP_COLS: usize = 40;
pub const OVERLAY_HELP_LEN: usize = OVERLAY_HELP_LINES * OVERLAY_HELP_COLS;
pub const TOAST_TEXT_LEN: usize = 48;
pub const TOAST_FADE_SECS: f32 = 1.2;

// Bit 0 covers the preset name + FPS readout (top-left).
// Bit 1 covers the spectrum graph + four-band bars + beat dot — these are all
// "audio HUD" and toggle as one. Bit 2 is the centered help modal.
pub const OVERLAY_FLAG_NAME: u32 = 0x1;
pub const OVERLAY_FLAG_SPECTRUM: u32 = 0x2;
pub const OVERLAY_FLAG_HELP: u32 = 0x4;

// Mirrors shaders/overlay.wgsl::OverlayUniform. All offsets are std140-friendly:
// vec4 fields land on 16-byte boundaries; small scalars fill the gaps. The four
// f32/u32 fields between help_cols and text pack a scalar quad ending at
// offset 80, where the first array<vec4<u32>> begins.
#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
pub struct OverlayUniform {
    pub resolution: [f32; 2],
    pub char_count: u32,
    pub flags: u32,
    pub bands: [f32; 4],
    pub attacks: [f32; 4],
    pub auto_advance_secs: f32,
    pub help_lines: u32,
    pub help_cols: u32,
    pub fps: f32,
    pub toast_age_secs: f32,
    pub toast_char_count: u32,
    pub _pad0: u32,
    pub _pad1: u32,
    pub text: [[u32; 4]; OVERLAY_TEXT_LEN / 4],
    pub help_text: [[u32; 4]; OVERLAY_HELP_LEN / 4],
    pub toast_text: [[u32; 4]; TOAST_TEXT_LEN / 4],
}

impl Default for OverlayUniform {
    fn default() -> Self {
        Self {
            resolution: [0.0, 0.0],
            char_count: 0,
            flags: 0,
            bands: [0.0; 4],
            attacks: [0.0; 4],
            auto_advance_secs: 0.0,
            help_lines: 0,
            help_cols: 0,
            fps: 0.0,
            toast_age_secs: f32::INFINITY,
            toast_char_count: 0,
            _pad0: 0,
            _pad1: 0,
            text: [[0; 4]; OVERLAY_TEXT_LEN / 4],
            help_text: [[0; 4]; OVERLAY_HELP_LEN / 4],
            toast_text: [[0; 4]; TOAST_TEXT_LEN / 4],
        }
    }
}

impl OverlayUniform {
    pub fn set_text(&mut self, s: &str) {
        let mut buf = [0u32; OVERLAY_TEXT_LEN];
        let mut n = 0;
        for c in s.chars() {
            if n >= OVERLAY_TEXT_LEN {
                break;
            }
            // Outside printable ASCII renders blank in the overlay shader.
            buf[n] = c as u32;
            n += 1;
        }
        self.char_count = n as u32;
        for (i, w) in buf.iter().enumerate() {
            self.text[i / 4][i % 4] = *w;
        }
    }

    pub fn set_help(&mut self, lines: &[String]) {
        let mut buf = [0u32; OVERLAY_HELP_LEN];
        let used_lines = lines.len().min(OVERLAY_HELP_LINES);
        for (li, line) in lines.iter().take(used_lines).enumerate() {
            let row = li * OVERLAY_HELP_COLS;
            for (ci, c) in line.chars().take(OVERLAY_HELP_COLS).enumerate() {
                buf[row + ci] = c as u32;
            }
        }
        self.help_lines = used_lines as u32;
        self.help_cols = OVERLAY_HELP_COLS as u32;
        for (i, w) in buf.iter().enumerate() {
            self.help_text[i / 4][i % 4] = *w;
        }
    }

    pub fn set_toast(&mut self, s: &str) {
        let mut buf = [0u32; TOAST_TEXT_LEN];
        let mut n = 0;
        for c in s.chars() {
            if n >= TOAST_TEXT_LEN {
                break;
            }
            buf[n] = c as u32;
            n += 1;
        }
        self.toast_char_count = n as u32;
        for (i, w) in buf.iter().enumerate() {
            self.toast_text[i / 4][i % 4] = *w;
        }
    }
}
