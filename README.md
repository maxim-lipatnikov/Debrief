# Debrief

A tiny menu bar app for macOS that records your meetings and turns them into
speaker-labeled transcripts, entirely on your Mac. No bot joins the call, and audio
never leaves your computer.

> **Status:** early. Recording and on-device transcription work today; optional LLM
> clean-up and summaries are in progress.

## Features

- One click in the menu bar to start and stop recording.
- Microphone and system audio are recorded as separate tracks, so "who is me" is
  always known.
- Survives device changes: if a track stalls (headphones connected, output device
  switched), capture recovers on its own and any gap is recorded in `meta.json`.
- Optional Apple echo cancellation for calls on laptop speakers.
- On-device transcription when a recording stops: NVIDIA Parakeet TDT 0.6B v3 (25
  European languages) and speaker diarization of the other side of the call, both via
  [FluidAudio](https://github.com/FluidInference/FluidAudio) on the Neural Engine. An
  hour of audio takes about a minute.
- Markdown transcripts with front matter and timestamps, ready for Obsidian or any
  notes folder.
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
transcript.md the transcript (unless an output folder is configured)
```

A transcript looks like this:

```markdown
**Me** [0:07]: Let's start with the quarterly numbers.

**Speaker 1** [0:12]: Sure. Revenue is up eight percent.
```

The first transcription downloads the speech models (about 600 MB) once.

From the terminal:

```bash
debrief list              # recent recordings and their status
debrief process           # transcribe the latest recording (or: debrief process 0959)
debrief process --force   # transcribe it again
debrief pending           # transcribe everything that is new or failed
debrief doctor            # check permissions, folders and models
```

## Configuration

Settings live in `~/.config/debrief/config.json` and can be changed from the terminal:

```bash
debrief config                              # show all settings and their defaults
debrief config set name "Alex"              # label for your own lines
debrief config set transcript.dir "~/Notes/Meetings"
debrief config unset transcript.dir         # back to the default
```

| Setting | Default | What it does |
|---|---|---|
| `name` | `Me` | How your own lines (the microphone track) are labeled. |
| `recordings_dir` | `~/Recordings` | Where recordings are saved. |
| `launch_at_login` | `false` | Start Debrief when you log in. |
| `mic_voice_processing` | `false` | Apple echo cancellation on the microphone. Turn it on if you take calls on laptop speakers; otherwise the other side leaks into your microphone track. |
| `transcript.enabled` | `true` | Transcribe automatically when a recording stops. |
| `transcript.dir` | the recording's folder | Folder for transcripts, named `YYYY-MM-DD HH-mm.md`. |
| `transcript.diarization_threshold` | `0.6` | Speaker separation: raise it if one person is split into several speakers, lower it if different people are merged. |

## Credits

The recording engine is based on [quill](https://github.com/humanitas-labs/quill) by
Humanitas Labs.

## License

[MIT](LICENSE)
