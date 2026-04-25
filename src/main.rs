use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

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
mod overlay;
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
    overlay_enabled: bool,
    spectrum_enabled: bool,
    auto_advance: Option<Duration>,
    auto_advance_default: Duration,
    last_change: Instant,
    rng: u64,
}

// Small PCG-style PRNG; we just need cheap, decorrelated indices for shuffle.
fn rand_next(state: &mut u64) -> u64 {
    *state = state
        .wrapping_mul(6364136223846793005)
        .wrapping_add(1442695040888963407);
    *state
}

fn rand_index(state: &mut u64, n: usize, exclude: usize) -> usize {
    if n <= 1 {
        return 0;
    }
    let r = (rand_next(state) >> 33) as usize;
    let pick = r % (n - 1);
    if pick >= exclude { pick + 1 } else { pick }
}

impl App {
    fn new(preset_dir: PathBuf, shader_dir: PathBuf) -> Result<Self> {
        let audio = AudioCapture::start_default()?;
        let features = FeatureExtractor::new(audio.sample_rate());
        let watcher = PresetWatcher::new(&[&preset_dir, &shader_dir])?;
        let now = Instant::now();

        let overlay_enabled = matches!(
            std::env::var("MIAK_OVERLAY").ok().as_deref(),
            Some("1") | Some("true")
        );
        let spectrum_enabled = matches!(
            std::env::var("MIAK_SPECTRUM").ok().as_deref(),
            Some("1") | Some("true")
        );
        let auto_advance_default = std::env::var("MIAK_AUTO_ADVANCE_SECS")
            .ok()
            .and_then(|s| s.parse::<f32>().ok())
            .filter(|s| *s > 0.0)
            .map(Duration::from_secs_f32)
            .unwrap_or_else(|| Duration::from_secs(15));
        let auto_advance = match std::env::var("MIAK_AUTO_ADVANCE").ok().as_deref() {
            Some("0") | Some("false") | Some("off") => None,
            _ => Some(auto_advance_default),
        };

        let rng_seed = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos() as u64)
            .unwrap_or(0)
            ^ std::process::id() as u64
            ^ 0x9E37_79B9_7F4A_7C15;

        Ok(Self {
            window: None,
            renderer: None,
            audio,
            features,
            watcher,
            start: now,
            last_frame: now,
            preset_dir,
            overlay_enabled,
            spectrum_enabled,
            auto_advance,
            auto_advance_default,
            last_change: now,
            rng: rng_seed.max(1),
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
                match &event.logical_key {
                    Key::Named(NamedKey::ArrowRight) => self.cycle_preset(1),
                    Key::Named(NamedKey::ArrowLeft) => self.cycle_preset(-1),
                    Key::Character(c) if c == "n" || c == "N" => self.cycle_preset(1),
                    Key::Character(c) if c == "p" || c == "P" => self.cycle_preset(-1),
                    Key::Character(c) if c == "o" || c == "O" => {
                        self.overlay_enabled = !self.overlay_enabled;
                        log::info!(
                            "overlay {}",
                            if self.overlay_enabled { "on" } else { "off" }
                        );
                    }
                    Key::Character(c) if c == "s" || c == "S" => {
                        self.spectrum_enabled = !self.spectrum_enabled;
                        log::info!(
                            "spectrum {}",
                            if self.spectrum_enabled { "on" } else { "off" }
                        );
                    }
                    Key::Character(c) if c == "a" || c == "A" => {
                        self.auto_advance = match self.auto_advance {
                            Some(_) => None,
                            None => Some(self.auto_advance_default),
                        };
                        self.last_change = Instant::now();
                        match self.auto_advance {
                            Some(d) => log::info!("auto-advance on: {:.1}s", d.as_secs_f32()),
                            None => log::info!("auto-advance off"),
                        }
                    }
                    _ => {}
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

                if let Some(d) = self.auto_advance
                    && now - self.last_change >= d
                {
                    let n = renderer.preset_count();
                    let cur = renderer.current_idx();
                    let next = rand_index(&mut self.rng, n, cur);
                    if let Err(e) = renderer.goto(next) {
                        log::error!("auto cycle: {e:#}");
                    }
                    self.last_change = now;
                }

                if let Err(e) = renderer.render(
                    f,
                    self.features.spectrum(),
                    self.overlay_enabled,
                    self.spectrum_enabled,
                ) {
                    log::error!("render: {e:#}");
                }
                window.request_redraw();
            }
            _ => {}
        }
    }
}

impl App {
    fn cycle_preset(&mut self, delta: i32) {
        let Some(renderer) = self.renderer.as_mut() else {
            return;
        };
        if let Err(e) = renderer.cycle(delta) {
            log::error!("cycle: {e:#}");
            return;
        }
        self.last_change = Instant::now();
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
