use anyhow::{Result, anyhow};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use ringbuf::HeapRb;
use ringbuf::traits::{Consumer, Observer, Producer, Split};

const RING_CAPACITY: usize = 1 << 15;

pub struct AudioCapture {
    _stream: cpal::Stream,
    cons: ringbuf::HeapCons<f32>,
    sample_rate: u32,
}

impl AudioCapture {
    pub fn start_default() -> Result<Self> {
        let host = cpal::default_host();

        let devices: Vec<cpal::Device> = host.input_devices()?.collect();
        log::info!("available input devices ({}):", devices.len());
        for (i, d) in devices.iter().enumerate() {
            let n = d
                .description()
                .map(|x| x.name().to_string())
                .unwrap_or_else(|_| "<?>".into());
            log::info!("  [{i}] {n}");
        }
        log::info!(
            "(override with MIAK_AUDIO_DEVICE=<substring>; on PipeWire/Pulse, you can also reroute via pavucontrol Recording tab)"
        );

        // Pick: explicit env var > "monitor" name match > default input.
        let device = if let Ok(needle) = std::env::var("MIAK_AUDIO_DEVICE") {
            let nlc = needle.to_lowercase();
            devices
                .into_iter()
                .find(|d| {
                    d.description()
                        .map(|x| x.name().to_lowercase().contains(&nlc))
                        .unwrap_or(false)
                })
                .ok_or_else(|| anyhow!("no input device matching MIAK_AUDIO_DEVICE={needle}"))?
        } else {
            devices
                .into_iter()
                .find(|d| {
                    d.description()
                        .map(|x| x.name().to_lowercase().contains("monitor"))
                        .unwrap_or(false)
                })
                .or_else(|| host.default_input_device())
                .ok_or_else(|| anyhow!("no input device available"))?
        };

        let name = device
            .description()
            .map(|d| d.name().to_string())
            .unwrap_or_else(|_| "<unknown>".into());
        let cfg = device.default_input_config()?;
        log::info!("→ using: {name} ({cfg:?})");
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
        Ok(Self {
            _stream: stream,
            cons,
            sample_rate,
        })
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
