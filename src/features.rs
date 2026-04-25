use std::collections::VecDeque;
use std::sync::Arc;

use realfft::RealToComplex;
use realfft::num_complex::Complex;

const FFT_SIZE: usize = 2048;
pub const SPECTRUM_BINS: usize = 256;
const SPECTRUM_GAIN: f32 = 30.0;

#[derive(Clone, Copy, Default)]
pub struct Features {
    pub time: f32,
    pub dt: f32,
    pub bass: f32,
    pub mid: f32,
    pub treble: f32,
    pub bass_attack: f32,
    pub mid_attack: f32,
    pub treble_attack: f32,
    pub level: f32,
    pub beat: f32,
}

pub struct FeatureExtractor {
    sample_rate: u32,
    window: VecDeque<f32>,
    fft: Arc<dyn RealToComplex<f32>>,
    in_buf: Vec<f32>,
    out_buf: Vec<Complex<f32>>,
    spectrum: Vec<f32>,
    prev_spectrum: Vec<f32>,
    bass: f32,
    mid: f32,
    treble: f32,
    bass_fast: f32,
    mid_fast: f32,
    treble_fast: f32,
    level: f32,
    beat: f32,
    flux_history: VecDeque<f32>,
    hann: Vec<f32>,
    log_acc: f32,
    spectrum_smooth: Vec<f32>,
    log_bin_edges: Vec<f32>,
}

impl FeatureExtractor {
    pub fn new(sample_rate: u32) -> Self {
        let mut planner = realfft::RealFftPlanner::<f32>::new();
        let fft = planner.plan_fft_forward(FFT_SIZE);
        let in_buf = fft.make_input_vec();
        let out_buf = fft.make_output_vec();
        let nbins = out_buf.len();
        let hann: Vec<f32> = (0..FFT_SIZE)
            .map(|i| {
                let phase = 2.0 * std::f32::consts::PI * i as f32 / (FFT_SIZE - 1) as f32;
                0.5 - 0.5 * phase.cos()
            })
            .collect();
        // Log-spaced bin edges from 20 Hz to (Nyquist clamped to 20 kHz).
        let nyquist = (sample_rate as f32 * 0.5).min(20_000.0);
        let f_lo = 20.0_f32;
        let f_hi = nyquist.max(f_lo * 2.0);
        let log_bin_edges: Vec<f32> = (0..=SPECTRUM_BINS)
            .map(|i| {
                let t = i as f32 / SPECTRUM_BINS as f32;
                f_lo * (f_hi / f_lo).powf(t)
            })
            .collect();
        Self {
            sample_rate,
            window: VecDeque::from(vec![0.0; FFT_SIZE]),
            fft,
            in_buf,
            out_buf,
            spectrum: vec![0.0; nbins],
            prev_spectrum: vec![0.0; nbins],
            bass: 0.0,
            mid: 0.0,
            treble: 0.0,
            bass_fast: 0.0,
            mid_fast: 0.0,
            treble_fast: 0.0,
            level: 0.0,
            beat: 0.0,
            flux_history: VecDeque::from(vec![0.0; 90]),
            hann,
            log_acc: 0.0,
            spectrum_smooth: vec![0.0; SPECTRUM_BINS],
            log_bin_edges,
        }
    }

    pub fn spectrum(&self) -> &[f32] {
        &self.spectrum_smooth
    }

    pub fn feed(&mut self, samples: &[f32]) {
        for &s in samples {
            if self.window.len() == FFT_SIZE {
                self.window.pop_front();
            }
            self.window.push_back(s);
        }
        // resample-aware: if the audio device runs at non-48k we still treat the window
        // as FFT_SIZE samples; band cutoffs are computed from sample_rate below.
    }

    pub fn snapshot(&mut self, time: f32, dt: f32) -> Features {
        for (i, s) in self.window.iter().enumerate() {
            self.in_buf[i] = *s * self.hann[i];
        }
        let _ = self.fft.process(&mut self.in_buf, &mut self.out_buf);
        std::mem::swap(&mut self.spectrum, &mut self.prev_spectrum);
        for (i, c) in self.out_buf.iter().enumerate() {
            self.spectrum[i] = c.norm() / FFT_SIZE as f32;
        }

        let bin_hz = self.sample_rate as f32 / FFT_SIZE as f32;
        // RMS over band: sqrt(sum of magnitude²). Scales as sqrt(bandwidth) for
        // distributed signal, which gives wider bands (mid, treble) a fair share
        // instead of diluting them by per-bin averaging.
        let band = |spec: &[f32], lo_hz: f32, hi_hz: f32| -> f32 {
            let lo = (lo_hz / bin_hz) as usize;
            let hi = ((hi_hz / bin_hz) as usize).min(spec.len().saturating_sub(1));
            if hi <= lo {
                return 0.0;
            }
            spec[lo..hi].iter().map(|x| x * x).sum::<f32>().sqrt()
        };
        // Per-band gains compensate for music's natural 1/f-ish energy distribution,
        // not just band width. Tuned for PipeWire-monitor-level signal (full digital
        // amplitude); cpal mic-level input will be quieter than expected.
        let bass_raw = (band(&self.spectrum, 20.0, 200.0) * 6.0).min(2.0);
        let mid_raw = (band(&self.spectrum, 200.0, 2000.0) * 10.0).min(2.0);
        let treble_raw = (band(&self.spectrum, 2000.0, 8000.0) * 20.0).min(2.0);

        let attack = 1.0 - (-dt / 0.04).exp();
        let release = 1.0 - (-dt / 0.18).exp();
        smooth(&mut self.bass, bass_raw, attack, release);
        smooth(&mut self.mid, mid_raw, attack, release);
        smooth(&mut self.treble, treble_raw, attack, release);

        // Log-spaced spectrum: aggregate FFT bins into SPECTRUM_BINS buckets,
        // smooth per-bucket with the same envelope shape as the bands.
        let max_fft_bin = self.spectrum.len().saturating_sub(1);
        for i in 0..SPECTRUM_BINS {
            let lo_hz = self.log_bin_edges[i];
            let hi_hz = self.log_bin_edges[i + 1];
            let lo = ((lo_hz / bin_hz).floor() as usize).min(max_fft_bin);
            let hi = ((hi_hz / bin_hz).ceil() as usize).min(max_fft_bin);
            let raw = if hi > lo {
                let s: f32 = self.spectrum[lo..=hi].iter().map(|x| x * x).sum();
                (s / (hi - lo + 1) as f32).sqrt()
            } else {
                self.spectrum[lo]
            } * SPECTRUM_GAIN;
            smooth(&mut self.spectrum_smooth[i], raw, attack, release);
        }

        let fast_a = 1.0 - (-dt / 0.008).exp();
        let fast_r = 1.0 - (-dt / 0.05).exp();
        smooth(&mut self.bass_fast, bass_raw, fast_a, fast_r);
        smooth(&mut self.mid_fast, mid_raw, fast_a, fast_r);
        smooth(&mut self.treble_fast, treble_raw, fast_a, fast_r);

        let rms = (self.window.iter().map(|s| s * s).sum::<f32>() / self.window.len() as f32).sqrt();
        self.level = self.level * 0.9 + rms * 0.1;
        let level_out = (self.level * 2.5).min(1.0);

        let flux: f32 = self
            .spectrum
            .iter()
            .zip(self.prev_spectrum.iter())
            .map(|(c, p)| (c - p).max(0.0))
            .sum();
        self.flux_history.pop_front();
        self.flux_history.push_back(flux);
        let mean = self.flux_history.iter().sum::<f32>() / self.flux_history.len() as f32;
        let var = self
            .flux_history
            .iter()
            .map(|x| (x - mean).powi(2))
            .sum::<f32>()
            / self.flux_history.len() as f32;
        let std = var.sqrt();
        // Adaptive threshold (mean + 2.5σ) catches spectral spikes that exceed the
        // recent ~1.5s baseline; absolute floor guards against firing on silence.
        let threshold = (mean + std * 2.5).max(0.05);
        if flux > threshold {
            self.beat = 1.0;
        } else {
            self.beat *= (-dt / 0.15).exp();
        }

        let out = Features {
            time,
            dt,
            bass: self.bass.min(1.0),
            mid: self.mid.min(1.0),
            treble: self.treble.min(1.0),
            bass_attack: self.bass_fast.min(1.0),
            mid_attack: self.mid_fast.min(1.0),
            treble_attack: self.treble_fast.min(1.0),
            level: level_out,
            beat: self.beat,
        };

        self.log_acc += dt;
        if self.log_acc >= 1.0 {
            self.log_acc = 0.0;
            // Sort a copy of the smoothed spectrum to read percentiles. 256 floats —
            // negligible cost at 1 Hz, and keeps the hot path allocation-free.
            let mut sorted = self.spectrum_smooth.clone();
            sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            let n = sorted.len();
            let pct = |p: f32| sorted[((n - 1) as f32 * p) as usize];
            log::info!(
                "audio: bass={:.2} mid={:.2} treble={:.2} level={:.2} beat={:.2} \
                 spec[p50={:.2} p95={:.2} p99={:.2} max={:.2}]",
                out.bass,
                out.mid,
                out.treble,
                out.level,
                out.beat,
                pct(0.5),
                pct(0.95),
                pct(0.99),
                sorted[n - 1],
            );
        }

        out
    }
}

fn smooth(state: &mut f32, target: f32, attack: f32, release: f32) {
    let alpha = if target > *state { attack } else { release };
    *state += (target - *state) * alpha;
}
