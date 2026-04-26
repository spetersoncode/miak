use anyhow::{Result, anyhow};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use ringbuf::HeapRb;
use ringbuf::traits::{Consumer, Observer, Producer, Split};

#[cfg(target_os = "linux")]
use crate::audio_pipewire;

const RING_CAPACITY: usize = 1 << 15;

pub struct AudioCapture {
    cons: ringbuf::HeapCons<f32>,
    sample_rate: u32,
    _backend: Backend,
}

#[derive(Debug, Clone, Default)]
pub struct AudioOpts {
    /// Substring matched against input device names. None = system default.
    pub device: Option<String>,
    /// Skip the PipeWire backend even when available.
    pub force_cpal: bool,
}

enum Backend {
    /// PipeWire owns its own thread; we just need to keep the consumer alive.
    /// The thread runs until process exit.
    #[cfg_attr(not(target_os = "linux"), allow(dead_code))]
    Pipewire,
    /// cpal::Stream is RAII-tied to the audio graph; dropping it stops capture.
    Cpal {
        _stream: cpal::Stream,
    },
}

impl AudioCapture {
    pub fn start(opts: AudioOpts) -> Result<Self> {
        #[cfg(target_os = "linux")]
        if !opts.force_cpal {
            match start_pipewire(opts.device.clone()) {
                Ok(cap) => return Ok(cap),
                Err(e) => log::warn!("pipewire backend unavailable, falling back to cpal: {e:#}"),
            }
        }

        start_cpal(opts.device)
    }

    pub fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    pub fn drain(&mut self) -> Vec<f32> {
        let n = self.cons.occupied_len();
        let mut out = vec![0.0; n];
        let _ = self.cons.pop_slice(&mut out);
        out
    }
}

#[cfg(target_os = "linux")]
fn start_pipewire(target: Option<String>) -> Result<AudioCapture> {
    let rb = HeapRb::<f32>::new(RING_CAPACITY);
    let (prod, cons) = rb.split();
    let sample_rate = audio_pipewire::start(prod, target)?;
    Ok(AudioCapture {
        cons,
        sample_rate,
        _backend: Backend::Pipewire,
    })
}

fn start_cpal(target: Option<String>) -> Result<AudioCapture> {
    let host = cpal::default_host();

    let devices: Vec<cpal::Device> = host.input_devices()?.collect();
    log::info!("cpal input devices ({}):", devices.len());
    for (i, d) in devices.iter().enumerate() {
        let n = d
            .description()
            .map(|x| x.name().to_string())
            .unwrap_or_else(|_| "<?>".into());
        log::info!("  [{i}] {n}");
    }

    let device = if let Some(needle) = target {
        let nlc = needle.to_lowercase();
        devices
            .into_iter()
            .find(|d| {
                d.description()
                    .map(|x| x.name().to_lowercase().contains(&nlc))
                    .unwrap_or(false)
            })
            .ok_or_else(|| anyhow!("no cpal input matching MIAK_AUDIO_DEVICE substring"))?
    } else {
        host.default_input_device()
            .ok_or_else(|| anyhow!("no default cpal input device"))?
    };

    let name = device
        .description()
        .map(|d| d.name().to_string())
        .unwrap_or_else(|_| "<unknown>".into());
    let cfg = device.default_input_config()?;
    log::info!("→ cpal capture: {name} ({cfg:?})");
    let sample_rate = cfg.sample_rate();
    let channels = cfg.channels() as usize;

    let rb = HeapRb::<f32>::new(RING_CAPACITY);
    let (mut prod, cons) = rb.split();
    let err_fn = |e| log::error!("audio stream: {e}");

    let sample_format = cfg.sample_format();
    let stream_cfg: cpal::StreamConfig = cfg.into();

    let stream = match sample_format {
        cpal::SampleFormat::F32 => device.build_input_stream(
            &stream_cfg,
            move |data: &[f32], _| push_mono(&mut prod, data, channels),
            err_fn,
            None,
        )?,
        cpal::SampleFormat::I16 => device.build_input_stream(
            &stream_cfg,
            move |data: &[i16], _| {
                let f: Vec<f32> = data.iter().map(|s| *s as f32 / i16::MAX as f32).collect();
                push_mono(&mut prod, &f, channels);
            },
            err_fn,
            None,
        )?,
        cpal::SampleFormat::U16 => device.build_input_stream(
            &stream_cfg,
            move |data: &[u16], _| {
                let f: Vec<f32> = data
                    .iter()
                    .map(|s| (*s as f32 / u16::MAX as f32) * 2.0 - 1.0)
                    .collect();
                push_mono(&mut prod, &f, channels);
            },
            err_fn,
            None,
        )?,
        other => return Err(anyhow!("unsupported sample format: {other:?}")),
    };
    stream.play()?;
    Ok(AudioCapture {
        cons,
        sample_rate,
        _backend: Backend::Cpal { _stream: stream },
    })
}

fn push_mono(prod: &mut ringbuf::HeapProd<f32>, data: &[f32], channels: usize) {
    if channels <= 1 {
        let _ = prod.push_slice(data);
        return;
    }
    let mut mono = Vec::with_capacity(data.len() / channels);
    for frame in data.chunks_exact(channels) {
        mono.push(frame.iter().sum::<f32>() / channels as f32);
    }
    let _ = prod.push_slice(&mono);
}
