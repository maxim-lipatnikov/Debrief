# Debrief

A tiny menu bar app for macOS that records your meetings and turns them into
speaker-labeled transcripts, entirely on your Mac. No bot joins the call, and audio
never leaves your computer.

> **Status:** early. Recording, on-device transcription and optional LLM clean-up work
> today; summaries are in progress.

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
- Optional clean-up by a language model you already use (Claude through the `claude`
  CLI and your subscription): turns the raw recognition into readable text — fixes
  misheard words and terms from your glossary, broken sentences and punctuation,
  removes filler sounds, joins one speaker's lines into paragraphs and names the
  speakers. Only text is sent, never audio, and the raw
  transcript is always kept next to the enhanced one.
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
debrief process --force   # redo every enabled step
debrief process 0959 --only enhance   # run one step: transcribe or enhance
debrief pending           # finish everything that is new or failed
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

### Enhanced transcripts

Turn it on and give the model a glossary:

```bash
debrief config set enhance.enabled true
debrief config set enhance.model claude-cli:sonnet   # backend:model
```

The glossary is a plain Markdown file (`~/.config/debrief/glossary.md` by default)
that the model reads as context. Write it the way you would brief a new colleague:

```markdown
## People
- Sam Lee: product manager
- Priya: data engineer

## Terms
- Atlas: our internal reporting tool
- "get hub" -> GitHub
```

How the model edits (what to clean up, how to write numbers and names) is a short
prompt you can change. It starts as the built-in default:

```bash
debrief config prompt enhance            # open your copy in $EDITOR (created from the default)
debrief config prompt enhance --print    # show the prompt in use
debrief config prompt enhance --reset    # back to the default
```

The enhanced copy is saved as `<transcript> (enhanced).md` next to the transcript, or
in `enhance.dir`. Paragraphs the model shortened by half, dropped or padded keep their
original text. `claude-cli:opus` edits noticeably better than `sonnet`, at a higher
cost against your plan's limits.

| Setting | Default | What it does |
|---|---|---|
| `name` | `Me` | How your own lines (the microphone track) are labeled. |
| `recordings_dir` | `~/Recordings` | Where recordings are saved. |
| `launch_at_login` | `false` | Start Debrief when you log in. |
| `mic_voice_processing` | `false` | Apple echo cancellation on the microphone. Turn it on if you take calls on laptop speakers; otherwise the other side leaks into your microphone track. |
| `transcript.enabled` | `true` | Transcribe automatically when a recording stops. |
| `transcript.dir` | the recording's folder | Folder for transcripts, named `YYYY-MM-DD HH-mm.md`. |
| `transcript.diarization_threshold` | `0.6` | Speaker separation: raise it if one person is split into several speakers, lower it if different people are merged. |
| `enhance.enabled` | `false` | After each transcript, let a language model fix terms, names and punctuation. |
| `enhance.model` | `claude-cli:sonnet` | Model as `backend:model`. Backends: `claude-cli` (needs Claude Code, signed in). |
| `enhance.effort` | the model's default | Reasoning effort: `low`, `medium`, `high`, `xhigh`, `max`. |
| `enhance.glossary` | `~/.config/debrief/glossary.md` | Markdown with people, roles and terms. Used if it exists. |
| `enhance.dir` | next to the transcript | Folder for enhanced transcripts. |

## Credits

The recording engine is based on [quill](https://github.com/humanitas-labs/quill) by
Humanitas Labs.

## License

[MIT](LICENSE)
