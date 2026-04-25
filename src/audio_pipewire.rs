//! Linux PipeWire capture backend. Attaches automatically to the default
//! sink's monitor (via STREAM_CAPTURE_SINK), so miak reacts to whatever the
//! user is currently playing — no pavucontrol Recording-tab reroute needed.
//!
//! The PipeWire main loop is not Send, so we own it from a dedicated thread.
//! That thread keeps the producer half of the audio ringbuf; the main thread
//! gets the consumer back via `start()` along with the negotiated sample rate.

use std::convert::TryInto;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

use anyhow::{Result, anyhow};
use pipewire as pw;
use pw::properties::properties;
use pw::spa;
use pw::stream::StreamFlags;
use ringbuf::HeapProd;
use ringbuf::traits::Producer;
use spa::param::audio::{AudioFormat, AudioInfoRaw};
use spa::param::format::{MediaSubtype, MediaType};
use spa::param::format_utils;
use spa::pod::Pod;

const NEGOTIATION_TIMEOUT: Duration = Duration::from_secs(2);

pub fn start(prod: HeapProd<f32>, target: Option<String>) -> Result<u32> {
    let (rate_tx, rate_rx) = mpsc::channel::<Result<u32, String>>();

    thread::Builder::new()
        .name("miak-pipewire".into())
        .spawn(move || {
            pw::init();
            if let Err(e) = run(prod, target, rate_tx.clone()) {
                let _ = rate_tx.send(Err(format!("{e:#}")));
            }
        })?;

    match rate_rx.recv_timeout(NEGOTIATION_TIMEOUT) {
        Ok(Ok(rate)) => Ok(rate),
        Ok(Err(msg)) => Err(anyhow!("pipewire init: {msg}")),
        Err(_) => Err(anyhow!(
            "pipewire format negotiation timed out (no default sink monitor?)"
        )),
    }
}

struct UserData {
    format: AudioInfoRaw,
    sent_rate: bool,
    rate_tx: mpsc::Sender<Result<u32, String>>,
    prod: HeapProd<f32>,
}

fn run(
    prod: HeapProd<f32>,
    target: Option<String>,
    rate_tx: mpsc::Sender<Result<u32, String>>,
) -> Result<()> {
    let mainloop = pw::main_loop::MainLoopRc::new(None).map_err(map_pw_err)?;
    let context = pw::context::ContextRc::new(&mainloop, None).map_err(map_pw_err)?;
    let core = context.connect_rc(None).map_err(map_pw_err)?;

    let mut props = properties! {
        *pw::keys::MEDIA_TYPE => "Audio",
        *pw::keys::MEDIA_CATEGORY => "Capture",
        *pw::keys::MEDIA_ROLE => "Music",
        *pw::keys::STREAM_CAPTURE_SINK => "true",
    };
    if let Some(t) = target {
        props.insert(*pw::keys::TARGET_OBJECT, t);
    }

    let stream = pw::stream::StreamBox::new(&core, "miak", props).map_err(map_pw_err)?;

    let user_data = UserData {
        format: AudioInfoRaw::new(),
        sent_rate: false,
        rate_tx,
        prod,
    };

    let _listener = stream
        .add_local_listener_with_user_data(user_data)
        .param_changed(|_, ud, id, param| {
            let Some(param) = param else { return };
            if id != spa::param::ParamType::Format.as_raw() {
                return;
            }
            let Ok((media_type, media_subtype)) = format_utils::parse_format(param) else {
                return;
            };
            if media_type != MediaType::Audio || media_subtype != MediaSubtype::Raw {
                return;
            }
            if ud.format.parse(param).is_err() {
                return;
            }
            if !ud.sent_rate {
                let _ = ud.rate_tx.send(Ok(ud.format.rate()));
                ud.sent_rate = true;
                log::info!(
                    "→ pipewire capture: rate={} channels={}",
                    ud.format.rate(),
                    ud.format.channels()
                );
            }
        })
        .process(|stream, ud| {
            let Some(mut buffer) = stream.dequeue_buffer() else { return };
            let datas = buffer.datas_mut();
            if datas.is_empty() {
                return;
            }
            let data = &mut datas[0];
            let n_channels = ud.format.channels() as usize;
            if n_channels == 0 {
                return;
            }
            let stride = std::mem::size_of::<f32>();
            let n_total = (data.chunk().size() as usize) / stride;
            let n_frames = n_total / n_channels;
            let Some(samples) = data.data() else { return };

            let mut mono = Vec::with_capacity(n_frames);
            for f in 0..n_frames {
                let mut sum = 0.0f32;
                for c in 0..n_channels {
                    let off = (f * n_channels + c) * stride;
                    let bytes: [u8; 4] = samples[off..off + 4].try_into().unwrap();
                    sum += f32::from_le_bytes(bytes);
                }
                mono.push(sum / n_channels as f32);
            }
            let _ = ud.prod.push_slice(&mono);
        })
        .register()
        .map_err(map_pw_err)?;

    let mut audio_info = AudioInfoRaw::new();
    audio_info.set_format(AudioFormat::F32LE);
    let obj = spa::pod::Object {
        type_: spa::utils::SpaTypes::ObjectParamFormat.as_raw(),
        id: spa::param::ParamType::EnumFormat.as_raw(),
        properties: audio_info.into(),
    };
    let values: Vec<u8> = spa::pod::serialize::PodSerializer::serialize(
        std::io::Cursor::new(Vec::new()),
        &spa::pod::Value::Object(obj),
    )
    .map_err(|e| anyhow!("serialize EnumFormat: {e}"))?
    .0
    .into_inner();

    let mut params = [Pod::from_bytes(&values).ok_or_else(|| anyhow!("bad pod bytes"))?];

    stream
        .connect(
            spa::utils::Direction::Input,
            None,
            StreamFlags::AUTOCONNECT | StreamFlags::MAP_BUFFERS | StreamFlags::RT_PROCESS,
            &mut params,
        )
        .map_err(map_pw_err)?;

    mainloop.run();
    Ok(())
}

fn map_pw_err<E: std::fmt::Display>(e: E) -> anyhow::Error {
    anyhow!("{e}")
}
