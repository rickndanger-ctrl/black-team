<p align="center"><img src="public/black-team-mark.png" width="120" alt="Black Team emblem"></p>

# Black Team Agent

**100% local-only. A fast, private model harness for Mac and Linux.**

Website: https://blackteamagent.com · Video (72 seconds): https://youtu.be/WEKZ1CKsT0k

> The app was called "Black Team" up to 0.1.0-alpha.20. The `black-team` command, its folders and the downloads keep that name.

Black Team Agent is a local-only model harness: one place to find or download GGUF
models, tune their launch settings to your hardware, and run them either in Black
Team's own built-in coding harness or in your own installed CLI — Claude Code,
Codex or DeepSeek — pointed strictly at your local model's endpoint. There is no
cloud agent, no account, and no inference leaves your computer unless you choose
a model that itself calls out.

**Status: alpha, 0.1.0-alpha.31.** Source and automated tests are available for
both the Linux (Electron) app and the native macOS (Swift) app; see
[verification and known limits](docs/VERIFICATION.md).

## What Black Team does

- **Finds your local models.** On first start, the **Models** tab lists the GGUF
  files and local model servers already on your computer — llama.cpp, Ollama, LM
  Studio, or another OpenAI-compatible server — and lets you attach to a LAN or
  cluster server just as easily as a model on disk. See [Models](docs/MODELS.md).
- **Downloads models and runtimes, verified.** Browse and download public GGUFs
  from Hugging Face, and GPU-aware llama.cpp runtimes for your hardware, each
  checked against a SHA-256 before anything runs.
- **Tunes itself to your hardware.** Black Team reads your CPU, GPU and memory and
  sets launch flags — context size, GPU layers, threads — to match, instead of
  making you guess.
- **Chat.** A straightforward conversation with your local model. Every reply
  says which model wrote it; switch models from the top of the conversation.
- **A coding harness sized to your model.** Black Team's own agent loop reads,
  searches and edits files and runs commands in your chosen folder. It measures
  your model's reading and writing speed and budgets its context from that. File
  edits appear as diffs with Undo; commands that delete, install or reach the
  network wait for your approval. See [Black Team Code](docs/CODE.md).
- **Your own CLI, pointed at your model.** The **Harnesses** tab launches your
  installed Claude Code, Codex or DeepSeek CLI already configured for your local
  model's endpoint — zero cloud inference, zero tracking, no subscription
  required. See [Harnesses](docs/HARNESSES.md).
- **Settings, not surprises.** One place for model defaults, runtime paths,
  hardware overrides and harness presets (Black Team, Claude Code local, Codex
  local, DeepSeek local). Nothing calls out to a cloud service unless you add
  one yourself.
- **A terminal command.** `black-team` starts a session in a terminal, or asks
  one question with `black-team -p`, using the same local models and settings
  as the app.
- **Keep your own data.** Conversation history, configuration and model settings
  are stored on your computer. No Black Team account, hosted backend, analytics
  integration, or cloud fallback is required.

## The workspace

Four tabs, always local:

```text
Chat        Conversations with your local model.
Models      Find, download, verify and configure GGUF models and runtimes.
Harnesses   Launch Black Team's coding harness or your own Claude Code / Codex / DeepSeek CLI.
Settings    Model defaults, runtime paths, hardware overrides, harness presets.
```

## What "100% local-only" means

Model requests go only to a loopback address on your computer, or to a local
server you point it at — Black Team never switches silently to a hosted AI
service, has no analytics, and sets no telemetry. Conversations, model settings
and files stay on disk.

The internet is used only when you explicitly search for or download a model or
runtime, from Hugging Face or GitHub Releases, and every download is verified
with SHA-256. A local server can itself be configured to call the cloud —
choose a downloaded local model in Ollama, LM Studio, or another server if you
want local inference; Black Team cannot prove how another program routes its
requests. Your installed Claude Code, Codex or DeepSeek CLI, launched from
Harnesses, keeps its own provider settings and privacy behavior once pointed at
your local endpoint.

Local files have private permissions but are **not encrypted by Black Team**.
Read the complete [privacy boundaries](docs/PRIVACY.md).

## Get started

### Requirements

- macOS (Apple Silicon) or a Linux desktop (x86-64).
- Enough RAM/VRAM for your chosen model and its context window. There is no
  universal minimum that fits every model.
- Either a compatible GGUF plus a llama.cpp runtime (Black Team can download
  both), **or** a running local server with `/v1/models` and streaming
  `/v1/chat/completions` support.
- Optional: an installed Claude Code, Codex or DeepSeek CLI if you want to use
  your own harness pointed at your local model instead of Black Team's built-in
  one.

### macOS

```sh
macos/build-app.sh
```

Builds and launches the native Swift app. On first run it can download a
starter model and the llama.cpp runtime for you. See
[`macos/README.md`](macos/README.md).

### Linux

Download or clone this repository, open its folder, then run:

```sh
npm install
npm start
```

`npm start` builds the UI and launches the project-local Electron dependency.
The first install needs network access to fetch dependencies and Electron.

If an alpha archive is provided with a release, verify its SHA-256, extract it,
and run `./install.sh` from the extracted directory. Open **Black Team** from
applications, or run `~/.local/bin/black-team-desktop`. The per-user installer
needs no root install, preserves data across versions, and supports rollback.
It includes Electron, but **does not bundle models or llama.cpp**. See
[installation and packaging](docs/DISTRIBUTION.md).

```sh
npm run build
npm test
scripts/build-engine.sh
npm run package:linux -- --runtime-zip /path/to/electron-v44.7.0-linux-x64.zip --out release
```

## Connect your model

On first launch, **Models** shows the model setup. To change it later, open
**Settings → Models**.

| What you already have | Choose | Next step |
| --- | --- | --- |
| Ollama with downloaded models | **Ollama** | Black Team finds models at its usual local address; select one |
| LM Studio with its local server running | **LM Studio** | Black Team finds models at its usual local address; select one |
| A compatible GGUF | **Model file** | Choose the model; use the detected llama.cpp runtime or choose its executable |
| Another compatible local server | **Another server** | Enter its loopback `/v1` address, then choose **Find models** |
| Nothing yet | **Get a model** | Black Team ranks models for this computer, downloads your choice (or any GGUF from Hugging Face), checks it and sets it up; see [docs/MODELS.md](docs/MODELS.md) |

A successful model list confirms discovery; a real reply confirms generation.
Agent work in Black Team's coding harness additionally requires tool calling and
a context window of at least 8,192 tokens.

## Use your own harness

Harnesses presets point an installed CLI at your local model's endpoint instead
of a cloud account: **Black Team** (built-in), **Claude Code (local)**,
**Codex (local)**, and **DeepSeek (local)**. Pick one from the Harnesses tab and
it launches already configured for the endpoint, model ID and workspace you
chose. Each CLI keeps its own session and tool permissions; Black Team only
supplies the local connection details. Review [harness setup and tool
boundaries](docs/HARNESSES.md) before enabling agent tools — enabled tools
operate as your user, and the chosen workspace is a working directory, **not a
sandbox**.

## Data and limitations

Appearance is chosen in Settings: **Covert** (default), **Light**, or
**Ghost**. The choice is remembered on each device and never sent anywhere.

On Linux, data defaults to `~/.local/share/black-team-data`, or
`$XDG_DATA_HOME/black-team-data` when that variable is an absolute path.
Settings has an **Open data folder** button. Quit before backing it up. Model
weights stay where you selected them.

This release does not include Windows packaging, automatic GPU monitoring, or
a hosted phone companion. See [VERIFICATION.md](docs/VERIFICATION.md) for what
still needs live, physical-machine testing.

Black Team is free software under the [GNU Affero General Public License,
version 3](LICENSE). You may use, study, change and share it; if you distribute a
changed version or offer it as a service, you must publish your changes under
the same license. Copyright © 2026 the Black Team authors. Third-party components
retain their own licenses; see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md). Model and
harness licensing also remains with their respective publishers.
