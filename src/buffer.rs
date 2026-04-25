use std::collections::{HashMap, HashSet};

pub const BUFFER_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Rgba16Float;

struct PingPong {
    a_view: wgpu::TextureView,
    b_view: wgpu::TextureView,
    current_is_a: bool,
}

impl PingPong {
    fn new(device: &wgpu::Device, queue: &wgpu::Queue, size: (u32, u32), label: &str) -> Self {
        let make = |which: &str| {
            let tex = device.create_texture(&wgpu::TextureDescriptor {
                label: Some(&format!("{label}.{which}")),
                size: wgpu::Extent3d {
                    width: size.0,
                    height: size.1,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: BUFFER_FORMAT,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT
                    | wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            });
            tex.create_view(&Default::default())
        };
        let a_view = make("a");
        let b_view = make("b");

        // Clear both halves to black so first reads return zero.
        let mut enc = device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("clear-buffer"),
        });
        for view in [&a_view, &b_view] {
            let _ = enc.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("clear"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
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
        }
        queue.submit(Some(enc.finish()));

        Self {
            a_view,
            b_view,
            current_is_a: true,
        }
    }

    fn read_view(&self) -> &wgpu::TextureView {
        if self.current_is_a {
            &self.a_view
        } else {
            &self.b_view
        }
    }

    fn write_view(&self) -> &wgpu::TextureView {
        if self.current_is_a {
            &self.b_view
        } else {
            &self.a_view
        }
    }

    fn flip(&mut self) {
        self.current_is_a = !self.current_is_a;
    }
}

pub struct Buffers {
    map: HashMap<String, PingPong>,
    size: (u32, u32),
}

impl Buffers {
    pub fn new(size: (u32, u32)) -> Self {
        Self {
            map: HashMap::new(),
            size,
        }
    }

    pub fn ensure(&mut self, name: &str, device: &wgpu::Device, queue: &wgpu::Queue) {
        if !self.map.contains_key(name) {
            self.map
                .insert(name.to_string(), PingPong::new(device, queue, self.size, name));
        }
    }

    pub fn read_view(&self, name: &str) -> Option<&wgpu::TextureView> {
        self.map.get(name).map(|pp| pp.read_view())
    }

    pub fn write_view(&self, name: &str) -> Option<&wgpu::TextureView> {
        self.map.get(name).map(|pp| pp.write_view())
    }

    pub fn flip(&mut self, name: &str) {
        if let Some(pp) = self.map.get_mut(name) {
            pp.flip();
        }
    }

    pub fn resize(&mut self, size: (u32, u32), device: &wgpu::Device, queue: &wgpu::Queue) {
        if size == self.size {
            return;
        }
        self.size = size;
        let names: Vec<String> = self.map.keys().cloned().collect();
        self.map.clear();
        for n in names {
            self.ensure(&n, device, queue);
        }
    }

    pub fn retain(&mut self, used: &HashSet<String>) {
        self.map.retain(|k, _| used.contains(k));
    }
}
