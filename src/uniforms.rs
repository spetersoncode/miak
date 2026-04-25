use bytemuck::{Pod, Zeroable};

use crate::features::Features;

// Wire format shared with every WGSL preset (see shaders/prelude.wgsl).
// Layout matches WGSL uniform rules: vec2 + 2*f32 (offsets 0/8/12), then two vec4s
// at 16-aligned offsets 16 and 32. Total 48 bytes.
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
}

impl Globals {
    pub fn from_features(f: Features, resolution: [f32; 2]) -> Self {
        Self {
            resolution,
            time: f.time,
            dt: f.dt,
            bands: [f.bass, f.mid, f.treble, f.level],
            attacks: [f.bass_attack, f.mid_attack, f.treble_attack, f.beat],
        }
    }
}
