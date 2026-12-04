# Debrief

A tiny menu bar app for macOS that records your meetings and turns them into
speaker-labeled transcripts, entirely on your Mac. No bot joins the call, and audio
never leaves your computer.

> **Status:** early. Recording, on-device transcription, optional LLM clean-up and
> meeting recaps work today.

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
- Optional clean-up by a language model you already use: Claude Code or Codex with your
  subscription, or any API with your key (Anthropic, OpenAI, OpenRouter, DeepSeek, a local
  Ollama…). It turns the raw recognition into readable text — fixes
  misheard words and terms from your context file, broken sentences and punctuation,
  removes filler sounds, joins one speaker's lines into paragraphs and names the
  speakers. Only text is sent, never audio, and the raw
  transcript is always kept next to the enhanced one.
- Optional recap of each meeting by the same kind of model: topics, decisions, action
  items and open questions, with timestamps pointing into the transcript.
- Launch at login.

## Requirements

- macOS 15 or later on Apple Silicon
- Xcode or the Command Line Tools (`xcode-select --install`) to build

## Install

Debrief needs a Mac with Apple silicon (M1 or later) and macOS 15 or later.

**One command.** Open Terminal, paste this line, press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/maxim-lipatnikov/debrief/main/scripts/setup | sh
```

It downloads the latest release, puts `Debrief.app` into Applications, adds the
`debrief` command to `~/.local/bin` and starts the app.

**Updates.** Debrief checks GitHub for new versions on its own. When one is out, the
menu shows **Update to …**: one click downloads it, replaces the app and restarts it.

**Or download the app.** Get `Debrief.dmg` from the
[latest release](https://github.com/maxim-lipatnikov/debrief/releases/latest), open it
and drag Debrief into Applications. Debrief is not signed by a registered Apple
developer, so the first time you open it macOS refuses:

1. Open Debrief; macOS says it cannot verify it. Click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to the message about
   Debrief and click **Open Anyway**, then confirm with your password.

This is needed only once (and again after each update).

On the first recording, macOS asks for access to the **Microphone** and
**System Audio Recording**. After an update it may ask again.

**From source** (needs the Xcode Command Line Tools):

```bash
git clone https://github.com/maxim-lipatnikov/debrief.git
cd debrief
scripts/build
scripts/install
```

## Usage

Click the menu bar icon → **Start Recording**. When you are done → **Stop Recording**.
The audio of each session is saved to `~/Recordings/<yyyy.MM.dd-HHmm>/`:

```
mic.caf       your microphone
system.caf    everything your Mac plays (the other side of the call)
meta.json     timing, track segments and capture health
```

The text goes to `~/Documents/Debrief/`, one folder per step, each configurable:

```
Transcripts/  2026-12-03 09-59.md
Enhanced/     2026-12-03 09-59 (enhanced).md
Recaps/       2026-12-03 09-59 (recap).md
```

All three files follow one name template (menu → **Edit File Name…**). `{date}` and
`{time}` always work. Any other `{field}` is filled by the language model, so the files
can carry what the meeting was about: put the field in the template and say in one line
what it means. A field without a description stays empty.

```
Template:  {date} {time} {title}
Fields:    title: 2-5 words on what the meeting was about
Result:    2026-12-03 09-59 Release planning.md
```

The fields are filled by whichever model step runs first, Enhance or Recap, as part of
its usual request; with both off, files are named by date and time only. The transcript
is written as soon as recognition ends, named by date and time, and renamed once a model
step has named the meeting. From the terminal:

```bash
debrief config set file_name "{date} {time} {title}"
```

A transcript looks like this:

```markdown
**Me** [0:07]: Let's start with the quarterly numbers.

**Speaker 1** [0:12]: Sure. Revenue is up eight percent.
```

The first transcription downloads the speech models (about 600 MB) once.

Everything below can also be done from the menu: each step (**Transcribe**, **Enhance**, **Recap**)
has a submenu to turn it on or off and change its settings, and **Recent Recordings** opens a meeting's files or processes it again. From the
terminal:

```bash
debrief list              # recent recordings and their status
debrief process           # transcribe the latest recording (or: debrief process 0959)
debrief process --force   # redo every enabled step
debrief process 0959 --only enhance   # run one step: transcribe, enhance or recap
debrief pending           # finish everything that is new or failed
debrief doctor            # check permissions, folders and models
debrief update            # install a new version, if there is one
```

## Configuration

Settings live in `~/.config/debrief/config.json` and can be changed from the terminal:

```bash
debrief config                              # show all settings and their defaults
debrief config set name "Alex"              # label for your own lines
debrief config set transcript.dir "~/Notes/Meetings"
debrief config unset transcript.dir         # back to the default
```

### Enhanced transcripts and recaps

After the local transcript, two optional steps use a language model: `enhance` cleans up
the transcript, `recap` writes a short summary of the meeting. Turn them on and give the
model some context:

```bash
debrief config set enhance.enabled true
debrief config set enhance.model claude-cli:sonnet   # provider:model
debrief config set recap.enabled true
```

The context file is plain Markdown (`~/.config/debrief/context.md` by default) that both
steps read. Write it the way you would brief a new colleague (menu → **Edit Context…**):

```markdown
## People
- Sam Lee: product manager
- Priya: data engineer

## Terms
- Atlas: our internal reporting tool
- "get hub" -> GitHub
```

What each step does is a short prompt you can change: for `enhance`, what to clean up and
how to write numbers and names; for `recap`, what the recap contains. Both start as
built-in defaults:

```bash
debrief config prompt enhance            # open your copy in $EDITOR (or: menu → Edit Prompt…)
debrief config prompt enhance --print    # show the prompt in use
debrief config prompt enhance --reset    # back to the default
debrief config prompt recap              # the same for the recap
```

### Models

A step's model is written `provider:model`. Command-line tools you are signed in to are
found on their own: `claude-cli` (Claude Code) and `codex-cli` (Codex). APIs are added
with their key, which goes into the macOS Keychain, not the config file. In the menu bar:
**Model ▸ Manage Models…**; from the terminal:

```bash
debrief config provider                                  # providers, their state and models
debrief config provider add openrouter --model deepseek/deepseek-chat
debrief config provider add anthropic                    # Opus, Sonnet and Haiku
debrief config provider add ollama --model qwen3         # a local model, no key
debrief config provider add work --base-url https://llm.example.com/v1 --model big
debrief config set enhance.model openrouter:deepseek/deepseek-chat
```

Known APIs: `anthropic`, `openai`, `openrouter`, `deepseek`, `mistral`, `groq`, `ollama`,
`lmstudio`. Any other API that speaks the OpenAI chat completions protocol works with
`--base-url`. With an API, the transcript text goes to that service; audio never does.

The recap is written from the enhanced transcript when there is one. Paragraphs the model shortened by half, dropped or padded keep their
original text. `claude-cli:opus` edits noticeably better than `sonnet`, at a higher
cost against your plan's limits.

| Setting | Default | What it does |
|---|---|---|
| `name` | `Me` | How your own lines (the microphone track) are labeled. |
| `recordings_dir` | `~/Recordings` | Where recordings are saved. |
| `launch_at_login` | `false` | Start Debrief when you log in. |
| `mic_voice_processing` | `false` | Apple echo cancellation on the microphone. Turn it on if you take calls on laptop speakers; otherwise the other side leaks into your microphone track. |
| `transcript.enabled` | `true` | Transcribe automatically when a recording stops. |
| `transcript.dir` | `~/Documents/Debrief/Transcripts` | Folder for transcripts. |
| `transcript.diarization_threshold` | `0.6` | Speaker separation: raise it if one person is split into several speakers, lower it if different people are merged. |
| `enhance.enabled` | `false` | After each transcript, let a language model fix terms, names and punctuation. |
| `enhance.model` | `claude-cli:sonnet` | Model as `provider:model` (see Models). |
| `enhance.effort` | the model's default | Reasoning effort, in the provider's levels: Claude `low`…`max`, Codex `minimal`…`xhigh`, OpenAI and OpenRouter `low`…`high`; most other APIs have none. |
| `enhance.dir` | `~/Documents/Debrief/Enhanced` | Folder for enhanced transcripts. |
| `recap.enabled` | `false` | After the transcript, write a short recap of the meeting. |
| `recap.model` | `claude-cli:sonnet` | Model for the recap, as `provider:model`. |
| `recap.effort` | the model's default | Reasoning effort for the recap. |
| `recap.dir` | `~/Documents/Debrief/Recaps` | Folder for recaps. |
| `file_name` | `{date} {time}` | Name of transcripts, enhanced transcripts and recaps; `{date}`, `{time}` and any `{field}` the model fills. |
| `file_fields` | `title` | What each model-filled field means, as `{"title": "2-5 words…"}`; edited in the File Name window. |
| `context` | `~/.config/debrief/context.md` | Markdown with people, roles and terms, used by both steps if it exists. |

## Credits

The recording engine is based on [quill](https://github.com/humanitas-labs/quill) by
Humanitas Labs.

## License

[MIT](LICENSE)
