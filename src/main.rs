use std::path::PathBuf;
use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;
use winit::application::ApplicationHandler;
use winit::event::{ElementState, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow, EventLoop};
use winit::keyboard::{Key, NamedKey};
use winit::window::{Window, WindowId};

mod audio;
#[cfg(target_os = "linux")]
mod audio_pipewire;
mod buffer;
mod features;
mod preset;
mod renderer;
mod uniforms;
mod watcher;

use audio::AudioCapture;
use features::FeatureExtractor;
use renderer::Renderer;
use watcher::PresetWatcher;

struct App {
    window: Option<Arc<Window>>,
    renderer: Option<Renderer>,
    audio: AudioCapture,
    features: FeatureExtractor,
    watcher: PresetWatcher,
    start: Instant,
    last_frame: Instant,
    preset_dir: PathBuf,
}

impl App {
    fn new(preset_dir: PathBuf, shader_dir: PathBuf) -> Result<Self> {
        let audio = AudioCapture::start_default()?;
        let features = FeatureExtractor::new(audio.sample_rate());
        let watcher = PresetWatcher::new(&[&preset_dir, &shader_dir])?;
        let now = Instant::now();
        Ok(Self {
            window: None,
            renderer: None,
            audio,
            features,
            watcher,
            start: now,
            last_frame: now,
            preset_dir,
        })
    }
}

impl ApplicationHandler for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        event_loop.set_control_flow(ControlFlow::Poll);
        let attrs = Window::default_attributes()
            .with_title("miak")
            .with_inner_size(winit::dpi::LogicalSize::new(1280, 720));
        let window = Arc::new(event_loop.create_window(attrs).expect("create window"));
        let renderer = pollster::block_on(Renderer::new(window.clone(), &self.preset_dir))
            .expect("init renderer");
        window.request_redraw();
        self.window = Some(window);
        self.renderer = Some(renderer);
    }

    fn window_event(
        &mut self,
        event_loop: &ActiveEventLoop,
        _id: WindowId,
        event: WindowEvent,
    ) {
        let Some(renderer) = self.renderer.as_mut() else { return };
        let Some(window) = self.window.as_ref() else { return };
        match event {
            WindowEvent::CloseRequested => event_loop.exit(),
            WindowEvent::Resized(size) => renderer.resize(size.width, size.height),
            WindowEvent::KeyboardInput { event, .. } => {
                if event.state != ElementState::Pressed || event.repeat {
                    return;
                }
                let delta = match &event.logical_key {
                    Key::Named(NamedKey::ArrowRight) => 1,
                    Key::Named(NamedKey::ArrowLeft) => -1,
                    Key::Character(c) if c == "n" || c == "N" => 1,
                    Key::Character(c) if c == "p" || c == "P" => -1,
                    _ => return,
                };
                if let Err(e) = renderer.cycle(delta) {
                    log::error!("cycle: {e:#}");
                }
            }
            WindowEvent::RedrawRequested => {
                let now = Instant::now();
                let dt = (now - self.last_frame).as_secs_f32().max(1e-4);
                self.last_frame = now;
                let t = (now - self.start).as_secs_f32();

                let samples = self.audio.drain();
                self.features.feed(&samples);
                let f = self.features.snapshot(t, dt);

                if self.watcher.poll_changed() {
                    match renderer.reload_presets(&self.preset_dir) {
                        Ok(()) => log::info!("preset reloaded"),
                        Err(e) => log::error!("preset reload failed: {e:#}"),
                    }
                }

                if let Err(e) = renderer.render(f, self.features.spectrum()) {
                    log::error!("render: {e:#}");
                }
                window.request_redraw();
            }
            _ => {}
        }
    }
}

fn main() -> Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();

    let manifest_dir = PathBuf::from(env!("CARGO_MANIFEST_DIR"));
    let preset_dir = manifest_dir.join("presets");
    let shader_dir = manifest_dir.join("shaders");

    let event_loop = EventLoop::new()?;
    let mut app = App::new(preset_dir, shader_dir)?;
    event_loop.run_app(&mut app)?;
    Ok(())
}
