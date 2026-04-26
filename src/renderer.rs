use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{Result, anyhow};
use winit::window::Window;

use crate::buffer::{BUFFER_FORMAT, Buffers};
use crate::features::{Features, SPECTRUM_BINS};
use crate::overlay::{Overlay, OverlayState};
use crate::preset::{LoadedPass, LoadedPreset, list_preset_dirs, load_preset, pick_initial_idx};
use crate::uniforms::{CompositorUniform, Globals, UserParams};

const SPECTRUM_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::R32Float;
const DEFAULT_FADE: Duration = Duration::from_millis(400);

const COMPOSITOR_SHADER: &str = r#"
struct VsOut {
  @builtin(position) pos: vec4<f32>,
  @location(0) uv: vec2<f32>,
};

struct U { mix: f32, _pad0: f32, _pad1: f32, _pad2: f32, };

@group(0) @binding(0) var samp: sampler;
@group(0) @binding(1) var tex_prev: texture_2d<f32>;
@group(0) @binding(2) var tex_curr: texture_2d<f32>;
@group(0) @binding(3) var<uniform> u: U;

@vertex
fn vs_main(@builtin(vertex_index) idx: u32) -> VsOut {
  var p = array<vec2<f32>, 3>(
    vec2<f32>(-1.0, -1.0),
    vec2<f32>( 3.0, -1.0),
    vec2<f32>(-1.0,  3.0),
  );
  let xy = p[idx];
  var out: VsOut;
  out.pos = vec4<f32>(xy, 0.0, 1.0);
  var uv = (xy + vec2<f32>(1.0, 1.0)) * 0.5;
  uv.y = 1.0 - uv.y;
  out.uv = uv;
  return out;
}

@fragment
fn fs_main(in: VsOut) -> @location(0) vec4<f32> {
  let a = textureSample(tex_prev, samp, in.uv);
  let b = textureSample(tex_curr, samp, in.uv);
  return mix(a, b, u.mix);
}
"#;

pub struct Renderer {
    surface: wgpu::Surface<'static>,
    device: wgpu::Device,
    queue: wgpu::Queue,
    config: wgpu::SurfaceConfiguration,
    size: (u32, u32),

    globals_buf: wgpu::Buffer,
    globals_bgl: wgpu::BindGroupLayout,
    globals_bg: wgpu::BindGroup,

    params_buf: wgpu::Buffer,

    spectrum_tex: wgpu::Texture,

    linear_sampler: wgpu::Sampler,

    buffers: Buffers,
    overlay: Overlay,
    preset: Option<CompiledPreset>,
    preset_paths: Vec<PathBuf>,
    current_idx: usize,
    preset_loaded_at: Instant,

    // Compositor: every preset's "screen" pass renders into composite_curr.
    // A final blit copies composite_curr to the surface, optionally crossfading
    // from composite_prev — which is a frozen copy of composite_curr taken at
    // the moment of the last preset switch. A frozen snapshot is good enough
    // for ~0.4s and avoids running both presets (and both their feedback
    // buffers) simultaneously.
    composite_format: wgpu::TextureFormat,
    composite_curr: wgpu::Texture,
    composite_curr_view: wgpu::TextureView,
    composite_prev: wgpu::Texture,
    composite_prev_view: wgpu::TextureView,
    compositor_pipeline: wgpu::RenderPipeline,
    compositor_bgl: wgpu::BindGroupLayout,
    compositor_bg: wgpu::BindGroup,
    compositor_uniform_buf: wgpu::Buffer,
    fade_started_at: Option<Instant>,
    fade_duration: Duration,
    has_rendered: bool,
}

#[derive(Clone, Copy)]
pub struct OverlayUiState<'a> {
    pub show_name: bool,
    pub show_spectrum: bool,
    pub show_help: bool,
    pub locked: bool,
    pub auto_advance: Option<Duration>,
    pub auto_advance_default: Duration,
    pub fps: f32,
    pub toast: Option<&'a str>,
    pub toast_age_secs: f32,
}

struct CompiledPass {
    pipeline: wgpu::RenderPipeline,
    inputs_bgl: Option<wgpu::BindGroupLayout>,
    inputs: Vec<String>,
    output: String,
}

struct CompiledPreset {
    name: String,
    passes: Vec<CompiledPass>,
}

impl Renderer {
    pub async fn new(
        window: Arc<Window>,
        preset_dir: &Path,
        start_preset: Option<&str>,
    ) -> Result<Self> {
        let phys = window.inner_size();
        let size = (phys.width.max(1), phys.height.max(1));

        let instance =
            wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
        let surface = instance.create_surface(window.clone())?;
        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: Some(&surface),
                force_fallback_adapter: false,
            })
            .await?;

        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor {
                label: Some("miak"),
                required_features: wgpu::Features::empty(),
                required_limits: wgpu::Limits::default(),
                memory_hints: wgpu::MemoryHints::Performance,
                trace: wgpu::Trace::Off,
                experimental_features: wgpu::ExperimentalFeatures::default(),
            })
            .await?;

        let caps = surface.get_capabilities(&adapter);
        let format = caps
            .formats
            .iter()
            .copied()
            .find(|f| f.is_srgb())
            .unwrap_or(caps.formats[0]);

        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width: size.0,
            height: size.1,
            present_mode: wgpu::PresentMode::AutoVsync,
            alpha_mode: caps.alpha_modes[0],
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
        };
        surface.configure(&device, &config);

        let globals_buf = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("globals"),
            size: std::mem::size_of::<Globals>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let globals_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("bgl-globals"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: false },
                        view_dimension: wgpu::TextureViewDimension::D1,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
            ],
        });

        let params_buf = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("user-params"),
            size: std::mem::size_of::<UserParams>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let spectrum_tex = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("spectrum"),
            size: wgpu::Extent3d {
                width: SPECTRUM_BINS as u32,
                height: 1,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D1,
            format: SPECTRUM_FORMAT,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        let spectrum_view = spectrum_tex.create_view(&wgpu::TextureViewDescriptor {
            dimension: Some(wgpu::TextureViewDimension::D1),
            ..Default::default()
        });

        let globals_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg-globals"),
            layout: &globals_bgl,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: globals_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(&spectrum_view),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: params_buf.as_entire_binding(),
                },
            ],
        });

        let linear_sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("linear-sampler"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            address_mode_w: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Nearest,
            ..Default::default()
        });

        let buffers = Buffers::new(size);

        let overlay = Overlay::new(&device, &queue, config.format, &spectrum_view);

        let composite_format = config.format;
        let (composite_curr, composite_curr_view) =
            make_composite_tex(&device, size, composite_format, "composite-curr", true);
        let (composite_prev, composite_prev_view) =
            make_composite_tex(&device, size, composite_format, "composite-prev", false);

        let compositor_uniform_buf = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("compositor-uniform"),
            size: std::mem::size_of::<CompositorUniform>() as u64,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let compositor_bgl = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("compositor-bgl"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 3,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: None,
                    },
                    count: None,
                },
            ],
        });

        let compositor_bg = make_compositor_bg(
            &device,
            &compositor_bgl,
            &linear_sampler,
            &composite_prev_view,
            &composite_curr_view,
            &compositor_uniform_buf,
        );

        let compositor_shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("compositor-shader"),
            source: wgpu::ShaderSource::Wgsl(COMPOSITOR_SHADER.into()),
        });

        let compositor_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("compositor-layout"),
            bind_group_layouts: &[Some(&compositor_bgl)],
            immediate_size: 0,
        });

        let compositor_pipeline =
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some("compositor-pipeline"),
                layout: Some(&compositor_layout),
                vertex: wgpu::VertexState {
                    module: &compositor_shader,
                    entry_point: Some("vs_main"),
                    buffers: &[],
                    compilation_options: Default::default(),
                },
                fragment: Some(wgpu::FragmentState {
                    module: &compositor_shader,
                    entry_point: Some("fs_main"),
                    targets: &[Some(wgpu::ColorTargetState {
                        format: config.format,
                        blend: None,
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                    compilation_options: Default::default(),
                }),
                primitive: wgpu::PrimitiveState::default(),
                depth_stencil: None,
                multisample: wgpu::MultisampleState::default(),
                multiview_mask: None,
                cache: None,
            });

        let fade_duration = std::env::var("MIAK_FADE_SECS")
            .ok()
            .and_then(|s| s.parse::<f32>().ok())
            .filter(|s| *s >= 0.0)
            .map(Duration::from_secs_f32)
            .unwrap_or(DEFAULT_FADE);

        let preset_paths = list_preset_dirs(preset_dir)?;
        if preset_paths.is_empty() {
            return Err(anyhow!("no presets in {}", preset_dir.display()));
        }
        let current_idx = pick_initial_idx(&preset_paths, start_preset);

        let mut me = Self {
            surface,
            device,
            queue,
            config,
            size,
            globals_buf,
            globals_bgl,
            globals_bg,
            params_buf,
            spectrum_tex,
            linear_sampler,
            buffers,
            overlay,
            preset: None,
            preset_paths,
            current_idx,
            preset_loaded_at: Instant::now(),
            composite_format,
            composite_curr,
            composite_curr_view,
            composite_prev,
            composite_prev_view,
            compositor_pipeline,
            compositor_bgl,
            compositor_bg,
            compositor_uniform_buf,
            fade_started_at: None,
            fade_duration,
            has_rendered: false,
        };
        me.load_current()?;
        log::info!(
            "keys: ←/→/N/P cycle, R/Space random, L lock, A auto, ↑/↓ interval, O name+FPS, S spectrum+meters, F fullscreen, H help, Esc quit"
        );
        Ok(me)
    }

    fn load_current(&mut self) -> Result<()> {
        let path = &self.preset_paths[self.current_idx];
        let loaded = load_preset(path)?;
        let params = UserParams::from_slice(&loaded.params);
        let compiled = self.compile_preset(loaded)?;
        self.queue
            .write_buffer(&self.params_buf, 0, bytemuck::bytes_of(&params));
        log::info!(
            "preset [{}/{}]: {} ({} pass{})",
            self.current_idx + 1,
            self.preset_paths.len(),
            compiled.name,
            compiled.passes.len(),
            if compiled.passes.len() == 1 { "" } else { "es" }
        );
        self.preset = Some(compiled);
        self.preset_loaded_at = Instant::now();
        Ok(())
    }

    pub fn cycle(&mut self, delta: i32) -> Result<()> {
        let n = self.preset_paths.len() as i32;
        if n == 0 {
            return Err(anyhow!("no presets"));
        }
        let new_idx = (self.current_idx as i32 + delta).rem_euclid(n) as usize;
        self.goto(new_idx)
    }

    pub fn goto(&mut self, idx: usize) -> Result<()> {
        if idx >= self.preset_paths.len() {
            return Err(anyhow!("preset index {idx} out of range"));
        }
        if idx == self.current_idx {
            return Ok(());
        }
        let prev_idx = self.current_idx;
        // Snapshot current frame as the fade-from image before the new
        // preset overwrites composite_curr. Skip on the very first switch
        // before any frame has been drawn — composite_curr is still black,
        // so a fade-from-black is fine.
        if self.has_rendered {
            self.snapshot_for_fade();
        }
        self.current_idx = idx;
        if let Err(e) = self.load_current() {
            self.current_idx = prev_idx;
            self.fade_started_at = None;
            return Err(e);
        }
        Ok(())
    }

    fn snapshot_for_fade(&mut self) {
        let mut enc = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("snapshot-for-fade"),
            });
        enc.copy_texture_to_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &self.composite_curr,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::TexelCopyTextureInfo {
                texture: &self.composite_prev,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            wgpu::Extent3d {
                width: self.size.0,
                height: self.size.1,
                depth_or_array_layers: 1,
            },
        );
        self.queue.submit(Some(enc.finish()));
        self.fade_started_at = Some(Instant::now());
    }

    pub fn preset_count(&self) -> usize {
        self.preset_paths.len()
    }

    pub fn current_idx(&self) -> usize {
        self.current_idx
    }

    pub fn resize(&mut self, w: u32, h: u32) {
        if w == 0 || h == 0 {
            return;
        }
        self.size = (w, h);
        self.config.width = w;
        self.config.height = h;
        self.surface.configure(&self.device, &self.config);
        self.buffers.resize((w, h), &self.device, &self.queue);

        // Composite textures must match the new size; rebuild and rebind.
        // Cancel any in-flight fade — its prev snapshot is now stale and the
        // old size, which would render as a corner-anchored stretch.
        let (curr, curr_view) = make_composite_tex(
            &self.device,
            self.size,
            self.composite_format,
            "composite-curr",
            true,
        );
        let (prev, prev_view) = make_composite_tex(
            &self.device,
            self.size,
            self.composite_format,
            "composite-prev",
            false,
        );
        self.composite_curr = curr;
        self.composite_curr_view = curr_view;
        self.composite_prev = prev;
        self.composite_prev_view = prev_view;
        self.compositor_bg = make_compositor_bg(
            &self.device,
            &self.compositor_bgl,
            &self.linear_sampler,
            &self.composite_prev_view,
            &self.composite_curr_view,
            &self.compositor_uniform_buf,
        );
        self.fade_started_at = None;
        self.has_rendered = false;
    }

    pub fn reload_presets(&mut self, dir: &Path) -> Result<()> {
        let new_paths = list_preset_dirs(dir)?;
        if new_paths.is_empty() {
            return Err(anyhow!("no presets in {}", dir.display()));
        }
        // Track current preset by path so newly-added folders don't shift our selection.
        let new_idx = self
            .preset_paths
            .get(self.current_idx)
            .and_then(|cur| new_paths.iter().position(|p| p == cur))
            .unwrap_or(0);
        let same_preset = self
            .preset_paths
            .get(self.current_idx)
            .zip(new_paths.get(new_idx))
            .is_some_and(|(a, b)| a == b);
        self.preset_paths = new_paths;
        self.current_idx = new_idx;
        let prev_loaded_at = self.preset_loaded_at;
        self.load_current()?;
        // Hot-reload of the same preset: don't reset preset_time (would cause a
        // visible jump in any sin(preset_time()*…) animation) and don't fade.
        if same_preset {
            self.preset_loaded_at = prev_loaded_at;
        }
        Ok(())
    }

    fn compile_preset(&self, loaded: LoadedPreset) -> Result<CompiledPreset> {
        if loaded.passes.is_empty() {
            return Err(anyhow!("preset {} has no passes", loaded.name));
        }
        let scope = self.device.push_error_scope(wgpu::ErrorFilter::Validation);
        let passes: Vec<CompiledPass> = loaded
            .passes
            .iter()
            .enumerate()
            .map(|(i, p)| self.compile_pass(&loaded.name, i, p))
            .collect();
        if let Some(err) = pollster::block_on(scope.pop()) {
            return Err(anyhow!("preset compile: {err}"));
        }
        Ok(CompiledPreset {
            name: loaded.name,
            passes,
        })
    }

    fn compile_pass(&self, preset: &str, idx: usize, p: &LoadedPass) -> CompiledPass {
        let label = format!("{preset}.{idx}");
        let shader = self
            .device
            .create_shader_module(wgpu::ShaderModuleDescriptor {
                label: Some(&label),
                source: wgpu::ShaderSource::Wgsl(p.source.clone().into()),
            });

        let inputs_bgl = if p.inputs.is_empty() {
            None
        } else {
            let mut entries = vec![wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                count: None,
            }];
            for i in 0..p.inputs.len() {
                entries.push(wgpu::BindGroupLayoutEntry {
                    binding: (i + 1) as u32,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                });
            }
            Some(
                self.device
                    .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                        label: Some(&format!("{label}.inputs-bgl")),
                        entries: &entries,
                    }),
            )
        };

        let mut bgls: Vec<Option<&wgpu::BindGroupLayout>> = vec![Some(&self.globals_bgl)];
        if let Some(bgl) = &inputs_bgl {
            bgls.push(Some(bgl));
        }
        let layout = self
            .device
            .create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some(&format!("{label}.layout")),
                bind_group_layouts: &bgls,
                immediate_size: 0,
            });

        let target_format = if p.output == "screen" {
            self.config.format
        } else {
            BUFFER_FORMAT
        };

        let pipeline = self
            .device
            .create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(&label),
                layout: Some(&layout),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some("vs_main"),
                    buffers: &[],
                    compilation_options: Default::default(),
                },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some(&p.entry),
                    targets: &[Some(wgpu::ColorTargetState {
                        format: target_format,
                        blend: None,
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                    compilation_options: Default::default(),
                }),
                primitive: wgpu::PrimitiveState::default(),
                depth_stencil: None,
                multisample: wgpu::MultisampleState::default(),
                multiview_mask: None,
                cache: None,
            });

        CompiledPass {
            pipeline,
            inputs_bgl,
            inputs: p.inputs.clone(),
            output: p.output.clone(),
        }
    }

    pub fn render(
        &mut self,
        f: Features,
        spectrum: &[f32],
        ov: OverlayUiState<'_>,
    ) -> Result<()> {
        let preset_time = self.preset_loaded_at.elapsed().as_secs_f32();
        let globals = Globals::from_features(
            f,
            [self.size.0 as f32, self.size.1 as f32],
            preset_time,
        );
        self.queue
            .write_buffer(&self.globals_buf, 0, bytemuck::bytes_of(&globals));

        debug_assert_eq!(spectrum.len(), SPECTRUM_BINS);
        self.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &self.spectrum_tex,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            bytemuck::cast_slice(spectrum),
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some((SPECTRUM_BINS * std::mem::size_of::<f32>()) as u32),
                rows_per_image: Some(1),
            },
            wgpu::Extent3d {
                width: SPECTRUM_BINS as u32,
                height: 1,
                depth_or_array_layers: 1,
            },
        );

        let Some(preset) = self.preset.as_ref() else {
            return Ok(());
        };

        // Ensure all named buffers used by the preset exist.
        let mut needed: HashSet<String> = HashSet::new();
        for pass in &preset.passes {
            if pass.output != "screen" {
                needed.insert(pass.output.clone());
            }
            for inp in &pass.inputs {
                needed.insert(inp.clone());
            }
        }
        for n in &needed {
            self.buffers.ensure(n, &self.device, &self.queue);
        }
        self.buffers.retain(&needed);

        let frame = match self.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(t)
            | wgpu::CurrentSurfaceTexture::Suboptimal(t) => t,
            wgpu::CurrentSurfaceTexture::Outdated | wgpu::CurrentSurfaceTexture::Lost => {
                self.surface.configure(&self.device, &self.config);
                return Ok(());
            }
            wgpu::CurrentSurfaceTexture::Timeout | wgpu::CurrentSurfaceTexture::Occluded => {
                return Ok(());
            }
            wgpu::CurrentSurfaceTexture::Validation => {
                return Err(anyhow!("surface validation error"));
            }
        };
        let surface_view = frame.texture.create_view(&Default::default());

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("frame"),
            });

        for pass in &preset.passes {
            {
                let output_view = if pass.output == "screen" {
                    // "screen" is a logical name — every preset writes to the
                    // composite_curr texture, and the compositor blit pass
                    // below resolves to the actual surface (with optional
                    // crossfade against the snapshot in composite_prev).
                    &self.composite_curr_view
                } else {
                    self.buffers
                        .write_view(&pass.output)
                        .expect("buffer ensured above")
                };

                let inputs_bg = if pass.inputs.is_empty() {
                    None
                } else {
                    let input_views: Vec<&wgpu::TextureView> = pass
                        .inputs
                        .iter()
                        .map(|name| {
                            self.buffers
                                .read_view(name)
                                .expect("input buffer ensured above")
                        })
                        .collect();
                    let mut entries = vec![wgpu::BindGroupEntry {
                        binding: 0,
                        resource: wgpu::BindingResource::Sampler(&self.linear_sampler),
                    }];
                    for (i, view) in input_views.iter().enumerate() {
                        entries.push(wgpu::BindGroupEntry {
                            binding: (i + 1) as u32,
                            resource: wgpu::BindingResource::TextureView(view),
                        });
                    }
                    Some(self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                        label: Some("inputs-bg"),
                        layout: pass.inputs_bgl.as_ref().expect("inputs_bgl present"),
                        entries: &entries,
                    }))
                };

                let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: output_view,
                        resolve_target: None,
                        depth_slice: None,
                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                            store: wgpu::StoreOp::Store,
                        },
                    })],
                    depth_stencil_attachment: None,
                    timestamp_writes: None,
                    occlusion_query_set: None,
                    multiview_mask: None,
                });
                rpass.set_pipeline(&pass.pipeline);
                rpass.set_bind_group(0, &self.globals_bg, &[]);
                if let Some(bg) = inputs_bg.as_ref() {
                    rpass.set_bind_group(1, bg, &[]);
                }
                rpass.draw(0..3, 0..1);
            }
            if pass.output != "screen" {
                self.buffers.flip(&pass.output);
            }
        }

        // Compositor blit: composite_curr (just rendered) and composite_prev
        // (snapshot at last switch) are mixed by `mix` ∈ [0,1] to the surface.
        // mix=1 → no fade in progress (or fade complete), show curr only.
        let mix = match self.fade_started_at {
            Some(start) => {
                let elapsed = start.elapsed().as_secs_f32();
                let dur = self.fade_duration.as_secs_f32().max(1e-3);
                let t = (elapsed / dur).clamp(0.0, 1.0);
                if t >= 1.0 {
                    self.fade_started_at = None;
                }
                t
            }
            None => 1.0,
        };
        self.queue.write_buffer(
            &self.compositor_uniform_buf,
            0,
            bytemuck::bytes_of(&CompositorUniform {
                mix,
                _pad: [0.0; 3],
            }),
        );
        {
            let mut rpass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("compositor"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &surface_view,
                    resolve_target: None,
                    depth_slice: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });
            rpass.set_pipeline(&self.compositor_pipeline);
            rpass.set_bind_group(0, &self.compositor_bg, &[]);
            rpass.draw(0..3, 0..1);
        }

        // The overlay pass also owns the toast HUD, which must render even
        // when the user has hidden every named overlay group. A live (or
        // recently-fired) toast forces the pass on.
        let toast_visible = ov
            .toast
            .is_some_and(|_| ov.toast_age_secs < crate::uniforms::TOAST_FADE_SECS);
        if ov.show_name || ov.show_spectrum || ov.show_help || toast_visible {
            let state = OverlayState {
                name: &preset.name,
                features: f,
                size: self.size,
                show_name: ov.show_name,
                show_spectrum: ov.show_spectrum,
                show_help: ov.show_help,
                locked: ov.locked,
                auto_advance: ov.auto_advance,
                auto_advance_default: ov.auto_advance_default,
                fps: ov.fps,
                toast: ov.toast,
                toast_age_secs: ov.toast_age_secs,
            };
            self.overlay.update(&self.queue, &state);
            self.overlay.render(&mut encoder, &surface_view);
        }

        self.queue.submit(Some(encoder.finish()));
        frame.present();
        self.has_rendered = true;
        Ok(())
    }
}

fn make_composite_tex(
    device: &wgpu::Device,
    size: (u32, u32),
    format: wgpu::TextureFormat,
    label: &str,
    is_render_target: bool,
) -> (wgpu::Texture, wgpu::TextureView) {
    let mut usage = wgpu::TextureUsages::TEXTURE_BINDING;
    if is_render_target {
        // composite_curr is written by every preset's "screen" pass and copied
        // to composite_prev at switch — needs RENDER_ATTACHMENT and COPY_SRC.
        usage |= wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC;
    } else {
        // composite_prev is only ever populated by copy_texture_to_texture.
        usage |= wgpu::TextureUsages::COPY_DST;
    }
    let tex = device.create_texture(&wgpu::TextureDescriptor {
        label: Some(label),
        size: wgpu::Extent3d {
            width: size.0,
            height: size.1,
            depth_or_array_layers: 1,
        },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format,
        usage,
        view_formats: &[],
    });
    let view = tex.create_view(&Default::default());
    (tex, view)
}

fn make_compositor_bg(
    device: &wgpu::Device,
    bgl: &wgpu::BindGroupLayout,
    sampler: &wgpu::Sampler,
    prev_view: &wgpu::TextureView,
    curr_view: &wgpu::TextureView,
    uniform: &wgpu::Buffer,
) -> wgpu::BindGroup {
    device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("compositor-bg"),
        layout: bgl,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: wgpu::BindingResource::Sampler(sampler),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: wgpu::BindingResource::TextureView(prev_view),
            },
            wgpu::BindGroupEntry {
                binding: 2,
                resource: wgpu::BindingResource::TextureView(curr_view),
            },
            wgpu::BindGroupEntry {
                binding: 3,
                resource: uniform.as_entire_binding(),
            },
        ],
    })
}
