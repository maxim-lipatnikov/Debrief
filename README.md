# Debrief

A tiny menu bar app for macOS that records your meetings: your microphone and the
other side of the call as two separate tracks. No bot joins the call, and audio
never leaves your Mac.

> **Status:** early. Recording works today; on-device transcription and optional
> LLM clean-up and summaries are in progress.

## Features

- One click in the menu bar to start and stop recording.
- Microphone and system audio are recorded as separate tracks, so "who is me" is
  always known.
- Survives device changes: if a track stalls (headphones connected, output device
  switched), capture recovers on its own and any gap is recorded in `meta.json`.
- Optional Apple echo cancellation for calls on laptop speakers.
- Launch at login.

## Requirements

- macOS 15 or later on Apple Silicon
- Xcode or the Command Line Tools (`xcode-select --install`) to build

## Install

```bash
git clone https://github.com/maxim-lipatnikov/debrief.git
cd debrief
scripts/build
scripts/install
```

This puts `Debrief.app` into `~/Applications`, links the `debrief` command into
`~/.local/bin`, and starts the app. On the first recording, macOS asks for access to
the **Microphone** and **System Audio Recording**.

## Usage

Click the menu bar icon → **Start recording**. When you are done → **Stop recording**.
Each session is saved to `~/Recordings/<yyyy.MM.dd-HHmm>/`:

```
mic.caf       your microphone
system.caf    everything your Mac plays (the other side of the call)
meta.json     timing, track segments and capture health
```

`debrief doctor` checks permissions and the recordings folder.

## Configuration

Optional, in `~/.config/debrief/config.json`:

```json
{
  "recordings_dir": "~/Recordings",
  "mic_voice_processing": true
}
```

- `recordings_dir`: where sessions are saved.
- `mic_voice_processing`: Apple echo cancellation on the microphone. Turn it on if you
  take calls on laptop speakers rather than headphones; otherwise the other side
  leaks into your microphone track.

## Credits

The recording engine is based on [quill](https://github.com/humanitas-labs/quill) by
Humanitas Labs.

## License

[MIT](LICENSE)
