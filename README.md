<p align="center">
  <img src="Resources/readme/logo.png" width="128" alt="Debrief app icon">
</p>

<h1 align="center">Debrief</h1>

<p align="center">
  A tiny menu bar app for macOS that records your meetings and turns them into
  transcripts and recaps in your notes folder. No bot joins the call, and audio never
  leaves your Mac.
</p>

<p align="center">
  <a href="https://github.com/maxim-lipatnikov/Debrief/releases/latest"><img src="https://img.shields.io/github/v/release/maxim-lipatnikov/Debrief?label=release" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-15%2B-000000?logo=apple" alt="macOS 15 or later">
  <img src="https://img.shields.io/badge/Apple%20silicon-M1%2B-000000" alt="Apple silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT license"></a>
</p>

<p align="center">
  <img src="Resources/readme/menu-recap.png" width="517" alt="The Debrief menu with the Recap submenu open: turn recaps off, pick the model, edit the prompt, choose the folder">
</p>

```
● Start Recording  →  local transcript  →  optional clean-up and recap  →  Markdown notes
```

- **Works with any call.** Zoom, Meet, Teams, Slack, a phone on speaker: Debrief records
  your microphone and whatever your Mac plays, as two separate tracks.
- **Transcribes on your Mac.** Speech recognition and speaker separation run on the
  Neural Engine. An hour of audio takes about a minute, offline, for free.
- **Writes a recap, if you want one.** Topics, decisions, action items and open
  questions, with timestamps pointing into the transcript, by the model you choose: a
  local one (Ollama, LM Studio) for a fully offline setup,
  [Claude Code or Codex with your subscription](#with-your-claude-or-chatgpt-subscription),
  or any API with your key. Only text goes to the model, never audio.
- **Lands in your notes.** Plain Markdown with front matter, named after what the
  meeting was about, ready for Obsidian or any folder.

## Install

Debrief needs a Mac with Apple silicon (M1 or later) and macOS 15 or later. Pick one
of three ways:

### 1. One command (recommended)

Open Terminal, paste this line, press Return:

```bash
curl -fsSL https://raw.githubusercontent.com/maxim-lipatnikov/Debrief/main/scripts/setup | sh
```

It downloads the latest release, puts `Debrief.app` into Applications, adds the
`debrief` command to `~/.local/bin` and starts the app. Unlike the download below,
macOS does not block the first launch.

### 2. Download the app

Get `Debrief.dmg` from the
[latest release](https://github.com/maxim-lipatnikov/Debrief/releases/latest), open it
and drag Debrief into Applications. Debrief is not signed by a registered Apple
developer, so the first time you open it macOS refuses:

1. Open Debrief; macOS says it cannot verify it. Click **Done**.
2. Open **System Settings → Privacy & Security**, scroll down to the message about
   Debrief and click **Open Anyway**, then confirm with your password.

### 3. Build from source

Needs the Command Line Tools (`xcode-select --install`):

```bash
git clone https://github.com/maxim-lipatnikov/Debrief.git
cd Debrief
scripts/build
scripts/install
```

### After installing

On the first recording, macOS asks for access to the **Microphone** and **System Audio
Recording**; after an update it may ask again. The first transcription downloads the
speech models (about 600 MB) once.

That is enough for recording and transcripts. To also get cleaned-up transcripts and
recaps, connect a language model: your Claude or ChatGPT subscription, a local model
or an API key. See [Models](#models).

## Updating

Debrief never updates itself without asking. Two ways:

1. **From the menu.** Debrief checks GitHub for new versions every few hours. When one
   is out, you get a notification and the menu shows **Update to …** with what has
   changed. One click downloads it, replaces the app and restarts it; during a
   recording it waits until you stop. While the app is closed, `debrief update` does
   the same from the terminal.
2. **By hand.** Install again in any of the ways above: your settings, context and
   recordings stay as they are.

To stop the checks: `debrief config set updates.check false`.

## Using Debrief

Click the menu bar icon → **Start Recording**. When the call is over → **Stop
Recording**. While you only listen, **Mute Microphone** records silence on your own
track until you unmute; the menu bar icon shows when you are muted. Debrief then works through three steps, each with its own submenu where
you turn it on or off, pick a model and choose its folder:

| Step | What it does | Done by | Default |
|---|---|---|---|
| **Transcribe** | Speech to text, with speakers separated | built-in, on your Mac | on |
| **Enhance** | Cleans up the transcript: misheard terms, punctuation, filler words, speaker names | the model you choose | off |
| **Recap** | Summary, decisions, action items, open questions | the model you choose | off |

<p align="center">
  <img src="Resources/readme/menu-transcribe.png" width="388" alt="The Transcribe submenu: turn transcribing off, your speaker name, speaker separation, its folder">
  &nbsp;
  <img src="Resources/readme/menu-recent.png" width="385" alt="Recent Recordings: open a meeting's transcript or recap, redo a step, open its folder or delete it">
</p>

**Recent Recordings** opens a meeting's files or runs a step again. Files land in
`~/Documents/Debrief/`, one folder per step:

```
Transcripts/  2026-12-03 09-59 Release planning.md
Enhanced/     2026-12-03 09-59 Release planning (enhanced).md
Recaps/       2026-12-03 09-59 Release planning (recap).md
```

A transcript looks like this:

```markdown
**Me** [0:07]: Let's start with the quarterly numbers.

**Speaker 1** [0:12]: Sure. Revenue is up eight percent.
```

The audio stays in `~/Recordings/<yyyy.MM.dd-HHmm>/`: `mic.caf` (you), `system.caf`
(everything your Mac played) and `meta.json` (timing and capture health). If a track
stalls (headphones connected, output device switched), capture recovers on its own and
the gap is noted in `meta.json`. For calls on laptop speakers, turn on **Echo
Cancellation** so the other side does not leak into your microphone track.

### Context

Both model steps read a context file: plain Markdown that helps the model get names
and words right (menu → **Edit Context…**). Put in it who takes part in your meetings,
the terms and product names you use, and the words speech recognition tends to
mishear, with how they should be written:

```markdown
## People
- Sam Lee: product manager
- Priya: data engineer

## Terms
- Atlas: our internal reporting tool
- Kubernetes, often shortened to "k8s"

## Often misheard
- "get hub" -> GitHub
- "jera", "jeera" -> Jira
```

### File names

All files of a meeting follow one name template (menu → **Edit File Name…**): the
template itself, plus a one-line description for each field the model should fill.

- `{date}` and `{time}` always work.
- Any other field in braces is filled by the model, but only if it has a description.
- Fields are filled by Enhance or Recap, whichever runs first, inside its usual
  request: no extra calls. With both off, only `{date}` and `{time}` are used.

For example:

| Template | Descriptions | File name |
|---|---|---|
| `{date} {time} {title}` | `title: 2-5 words on what the meeting was about` | `2026-12-03 09-59 Release planning.md` |
| `{date} {time} {title}` | none | `2026-12-03 09-59.md` |
| `{date} {time} {title} {participants}` | `title: 2-5 words on what the meeting was about` | `2026-12-03 09-59 Release planning.md` |
| `{date} {time} {title} {participants}` | `title: …` and `participants: first names of everyone who spoke` | `2026-12-03 09-59 Release planning Sam, Priya.md` |

The transcript is written as soon as recognition ends, named by date and time, and
renamed once the meeting has a name.

### Prompts

What Enhance and Recap do is a short prompt you can change to fit how you work (menu →
**Edit Prompt…**): for Enhance, what to clean up and how to write numbers and names; for
Recap, what the recap contains and how it is laid out. Both start as the defaults below
and can be reset to them. The part that tells the model how to read the transcript and
format its answer is built in, so your edits change what is written, not how Debrief
reads it.

<details>
<summary>Default Enhance prompt</summary>

```
Produce a clean verbatim transcript:
- Keep the meeting's language, including switches between languages mid-sentence.
- Fix misheard and non-existent words using the conversation, the topic and the context.
- Spell names of products, companies and technical terms as they are usually written ("get hub" -> "GitHub"). Keep slang as it is spoken.
- Write numbers as digits ("thirty percent" -> "30%").
- Remove filler sounds (uh, um), stutters, repetitions and false starts. Keep filler words (like, you know).
- Fix grammar and punctuation, keeping the speaker's own words and style.

Name a speaker only when the conversation or the context makes it clear. Write names as the context writes them, otherwise as they are spoken.
```

</details>

<details>
<summary>Default Recap prompt</summary>

```
Write a short recap of the meeting for someone who missed it.

**Participants:** names
**Topics:** comma-separated

### Discussed
**Topic** [m:ss]: 2-4 sentences with the substance and key facts, not a retelling of the dialogue.

### Decisions
- ...

### Action items
- Owner: task (deadline if mentioned)

### Open questions
- ...

Write in the language of the meeting. Skip empty sections. Up to 500 words: a short meeting gets a short recap. No intro or comments.
```

</details>

`debrief config prompt recap --print` shows the prompt in use.

## Models

A step's model is written `provider:model`. Command-line tools you are signed in to
are found on their own: `claude-cli` (Claude Code) and `codex-cli` (Codex), billed to
your subscription. APIs are added with their key, which goes into the macOS Keychain,
not the config file (menu: **Model ▸ Manage Models…**).

### With your Claude or ChatGPT subscription

No API key, nothing extra to pay: Debrief uses Claude Code or Codex, signed in to
your subscription. Sign in once in Terminal:

```bash
claude auth login   # Claude Code
codex login         # Codex
```

Then pick the model in the menu: **Enhance ▸ Model** or **Recap ▸ Model**. If a step
later fails with an authentication error, sign in again and run `debrief pending`.

### With an API key or a local model

Known APIs: `anthropic`, `openai`, `openrouter`, `deepseek`, `mistral`, `groq`,
`ollama`, `lmstudio`. Any other API that speaks the OpenAI chat completions protocol
works with `--base-url`. A local server such as Ollama keeps even the text on your Mac.

### Choosing a model

Which model to use is a trade-off: a stronger model cleans up and summarizes better, at
a higher cost or a bigger share of your plan's limits. One way to split it: a lighter
model for Enhance, which rewrites the whole transcript (for example Sonnet or Haiku),
and a stronger one for Recap, which decides what mattered (for example Opus). A
transcript plus a recap is often all you need; Enhance is for when you want the full
text cleaned up too.

## Command line

Everything in the menu can also be done from the terminal:

```bash
debrief list                          # recent recordings and their status
debrief process                       # process the latest recording (or: debrief process 0959)
debrief process 0959 --only recap     # run one step: transcribe, enhance or recap
debrief process --force               # redo every enabled step
debrief pending                       # finish everything that is new or failed
debrief doctor                        # check permissions, folders and models
debrief update                        # install a new version, if there is one

debrief config                        # show all settings and their defaults
debrief config set recap.enabled true
debrief config set recap.model claude-cli:opus
debrief config unset transcript.dir   # back to the default
debrief config prompt recap           # edit the recap prompt in $EDITOR (--print, --reset)

debrief config provider                                  # providers, their state and models
debrief config provider add openrouter --model deepseek/deepseek-chat
debrief config provider add ollama --model qwen3         # a local model, no key
debrief config provider add work --base-url https://llm.example.com/v1 --model big
```

Settings live in `~/.config/debrief/config.json`:

| Setting | Default | What it does |
|---|---|---|
| `name` | `Me` | How your own lines (the microphone track) are labeled. |
| `recordings_dir` | `~/Recordings` | Where recordings are saved. |
| `mic_voice_processing` | `false` | Echo cancellation on the microphone, for calls on laptop speakers. |
| `updates.check` | `true` | Look for new versions on GitHub. |
| `transcript.enabled` | `true` | Transcribe automatically when a recording stops. |
| `transcript.dir` | `~/Documents/Debrief/Transcripts` | Folder for transcripts. |
| `transcript.diarization_threshold` | `0.6` | Speaker separation: raise it if one person is split into several speakers, lower it if different people are merged. |
| `enhance.enabled` | `false` | Clean up each transcript with a language model. |
| `enhance.model` | `claude-cli:sonnet` | Model as `provider:model`. |
| `enhance.effort` | the model's default | Reasoning effort, in the provider's levels: Claude `low`…`max`, Codex `minimal`…`xhigh`, OpenAI and OpenRouter `low`…`high`. |
| `enhance.dir` | `~/Documents/Debrief/Enhanced` | Folder for enhanced transcripts. |
| `recap.enabled` | `false` | Write a recap of each meeting. |
| `recap.model` | `claude-cli:sonnet` | Model for the recap. |
| `recap.effort` | the model's default | Reasoning effort for the recap. |
| `recap.dir` | `~/Documents/Debrief/Recaps` | Folder for recaps. |
| `file_name` | `{date} {time}` | Name template of a meeting's files. |
| `file_fields` | `title` | What each model-filled field means; edited in the File Name window. |
| `context` | `~/.config/debrief/context.md` | The context file both model steps read. |

## Privacy

- Audio never leaves your Mac. Recording and transcription are local.
- Enhance and Recap are off until you turn them on. Then the transcript text, your
  context file and the prompt go to the model you chose, and nothing else.
- Claude Code and Codex run in an empty folder, without tools, your settings, MCP
  servers or API keys: a call sees only the meeting and is billed to your subscription.
- No accounts, analytics or telemetry. The only other request is the update check to
  GitHub, which you can turn off (`updates.check`).

## Credits

The recording engine is based on [quill](https://github.com/humanitas-labs/quill) by
Humanitas Labs. Speech recognition and speaker separation by
[FluidAudio](https://github.com/FluidInference/FluidAudio), with NVIDIA Parakeet TDT
0.6B v3 (25 European languages).

## License

[MIT](LICENSE)
