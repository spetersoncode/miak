# miak

A GPU audio visualizer in the spirit of Milkdrop. Reactive multi-pass
shaders driven by your system's playing audio, written in Rust with
wgpu and cpal.

20+ built-in presets, hot-reload, and a small WGSL primitive library
for writing your own. See [`presets/README.md`](presets/README.md) for
the authoring guide.

## System requirements

- A GPU + drivers that support Vulkan, Metal, or DX12 (anything from
  the last decade).
- An audio input source. miak captures whatever your OS exposes as
  default input. **On Linux**, the easiest way to visualize music
  playback is to point miak at the PipeWire monitor of your output
  sink — see "Capturing system audio" below.
- **Linux** additionally benefits from the PipeWire dev libraries; if
  they're missing, miak silently falls back to cpal.

## Install

From a clone of this repo:

```sh
cargo install --path .
```

That builds in release mode and drops a `miak` binary on your `$PATH`.
Run it with no arguments:

```sh
miak
```

On first run miak creates `~/.config/miak/` (or the platform
equivalent) containing `miak.toml` and a `presets/` directory seeded
with the built-in presets.

To re-seed the presets after a version bump, delete the directory:

```sh
rm -rf ~/.config/miak/presets && miak
```

### Running from source

For development and preset authoring:

```sh
cargo run --release
```

Debug builds and `cargo run` always read presets straight from the
repo's `presets/` directory so the file watcher hot-reloads your
edits. Set `MIAK_USE_REPO_PRESETS=1` to force the same behavior with
release builds.

## Hotkeys

| Key | Action |
|---|---|
| `N` / `→` | Next preset |
| `P` / `←` | Previous preset |
| `R` / `Space` | Random preset (avoids the last few) |
| `L` | Lock the current preset (pause auto-advance) |
| `A` | Toggle auto-advance |
| `↑` / `↓` | Adjust auto-advance interval (±1 s) |
| `O` | Toggle preset name + FPS readout |
| `S` | Toggle spectrum graph + audio meters + beat dot |
| `F` | Toggle fullscreen |
| `H` / `?` | Toggle help panel |
| `Esc` | Quit |

Every action also fires a brief on-screen toast so you can see what
just happened even with the persistent overlays hidden.

## Configuration

`~/.config/miak/miak.toml` — created on first run with the defaults
shown below.

```toml
[audio]
backend = "auto"   # "auto" tries PipeWire first on Linux, then cpal. "cpal" forces cpal.
device  = ""       # Substring matched against input device names. Empty = system default.

[playback]
auto_advance_secs = 15.0
start_preset      = ""   # Preset directory name to start with. Empty = first alphabetical.

[overlay]
show_name     = false
show_spectrum = false
```

### Environment overrides

For one-off testing without editing the config, set any of:

| Env var | Overrides |
|---|---|
| `MIAK_AUDIO_BACKEND=cpal` | `audio.backend` |
| `MIAK_AUDIO_DEVICE=<substring>` | `audio.device` |
| `MIAK_AUTO_ADVANCE_SECS=<n>` | `playback.auto_advance_secs` |
| `MIAK_AUTO_ADVANCE=0` | Disable auto-advance for this run |
| `MIAK_PRESET=<name>` | `playback.start_preset` |
| `MIAK_OVERLAY=1` | `overlay.show_name` |
| `MIAK_SPECTRUM=1` | `overlay.show_spectrum` |
| `MIAK_FADE_SECS=<n>` | Crossfade duration on preset switches |
| `MIAK_USE_REPO_PRESETS=1` | Read presets from the source tree (release builds) |

Env vars always win over the config file.

## Capturing system audio

miak listens to whatever cpal/PipeWire reports as the default input
device, which is normally a microphone. To visualize music playing on
your machine, point it at a monitor of your output sink instead.

### PipeWire (most modern Linux)

PipeWire exposes monitor sources for every output sink. List them:

```sh
pactl list short sources | grep monitor
```

Then either set `audio.device` in `miak.toml` to a substring of the
monitor name, or:

```sh
MIAK_AUDIO_DEVICE="alsa_output.<...>.monitor" miak
```

PulseAudio works the same way (PipeWire ships a Pulse-compatible API).

### macOS / Windows

Use a virtual loopback device (BlackHole on macOS, VB-CABLE on
Windows), set it as the system output, and miak will pick it up as a
regular input device.

## Custom presets

`~/.config/miak/presets/<name>/` — drop a `preset.toml` and one or
more `.wgsl` files. The file watcher hot-reloads on save; shader
compile errors print to the terminal and the previous preset stays on
screen.

See [`presets/README.md`](presets/README.md) for the full authoring
guide: schema, primitive library, design lessons, and audio
calibration notes.

To validate every preset's WGSL parses cleanly without launching the
app:

```sh
cargo run --example validate_presets
```

## Troubleshooting

**Black screen.** miak starts in random preset mode after seeding.
If the window is fully black, the renderer is probably running but no
audio is reaching it — flip `S` to confirm: a flat spectrum means
silence, an active spectrum means the preset itself isn't reactive
enough at the current input level.

**No audio bars / flat spectrum.** Your input device probably isn't
hearing music. List inputs:

```sh
RUST_LOG=info miak
```

The cpal device list prints on startup. Pick one with
`MIAK_AUDIO_DEVICE=<substring>` (PipeWire monitor sources are usually
the answer on Linux).

**Saturating / clipping bars.** The default per-band gains are tuned
for PipeWire monitor capture (full digital amplitude). Microphone
input is much quieter; everything will look weak. If you want richer
visuals on mic, route through a virtual loopback or boost your input
gain at the OS level.

**Stuttering on preset switch.** wgpu compiles each preset's
pipelines on first load. Auto-advance hides this by precompiling, but
the very first switch from cold cache may briefly stutter.

## Building

```sh
cargo build --release            # binary at target/release/miak
cargo run --example validate_presets   # WGSL parse check for every preset + overlay
```

`edition = "2024"` requires Rust 1.85 or newer.
