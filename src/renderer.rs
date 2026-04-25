use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Result, anyhow};
use winit::window::Window;

use crate::buffer::{BUFFER_FORMAT, Buffers};
use crate::features::{Features, SPECTRUM_BINS};
use crate::overlay::Overlay;
use crate::preset::{LoadedPass, LoadedPreset, list_preset_dirs, load_preset, pick_initial_idx};
use crate::uniforms::{Globals, UserParams};

const SPECTRUM_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::R32Float;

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
    pub async fn new(window: Arc<Window>, preset_dir: &Path) -> Result<Self> {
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

        let preset_paths = list_preset_dirs(preset_dir)?;
        if preset_paths.is_empty() {
            return Err(anyhow!("no presets in {}", preset_dir.display()));
        }
        let current_idx = pick_initial_idx(&preset_paths);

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
        };
        me.load_current()?;
        log::info!("keys: ←/→ or P/N cycle, O overlay, S spectrum graph, A auto-advance");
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
        let prev_idx = self.current_idx;
        self.current_idx = idx;
        if let Err(e) = self.load_current() {
            self.current_idx = prev_idx;
            return Err(e);
        }
        Ok(())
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
        self.preset_paths = new_paths;
        self.current_idx = new_idx;
        self.load_current()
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
        show_bands: bool,
        show_spectrum: bool,
    ) -> Result<()> {
        let globals = Globals::from_features(f, [self.size.0 as f32, self.size.1 as f32]);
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
                    &surface_view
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

        if show_bands || show_spectrum {
            self.overlay.update(
                &self.queue,
                &preset.name,
                f,
                self.size,
                show_bands,
                show_spectrum,
            );
            self.overlay.render(&mut encoder, &surface_view);
        }

        self.queue.submit(Some(encoder.finish()));
        frame.present();
        Ok(())
    }
}
