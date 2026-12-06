# Portable alpha verification

Version reviewed: **0.1.0-alpha.31**. This source includes the local server,
configurable harness, performance, Black Team Code, the memory vault, projects
and optional Hermes work added for the public Black Team project. It is separate from the older machine-specific installation.

## Automated checks

The production React/Vite build passes. There are 112 passing JavaScript tests
and 20 passing Python tests in this review. The suites cover:

- Per-user configuration, header/runtime validation, restricted file permissions,
  owned model process start/stop/authentication, cancellation and failure handling.
- Loopback-only existing server URLs, model discovery, optional authentication,
  exact selected model IDs, key redaction and non-destructive disconnect.
- Local tokenizer context budgeting for owned llama.cpp; explicitly labeled byte
  estimates for generic servers; protected input and complete-turn trimming.
- Harness launch argument boundaries and local provider environment; invalid
  integration settings and unknown harness rejection.
- Hermes profile/model/compaction configuration, correlated approvals, events,
  session resume, process-group cancellation and temporary query cleanup with a
  mocked Hermes subprocess. These do not prove live Hermes/model compatibility.
- Agent-vs-chat routing, public job serialization and saved conversation kind.
- Black Team Code with a scripted model: the tool loop, append-only history,
  speed-derived budgets, trimming at step boundaries, overflow retry, the
  stuck-call guard, approvals bound to one command, stop, key redaction,
  workspace-confined writes, credential and private-data refusal, diffs and
  ordered undo, and search without ripgrep.
- The memory vault: path confinement, links and graph, dated facts by project,
  journals, chat lookup that stays quiet without a real match, limits, archive
  sweeps and model condensing that keeps the original.
- Server routes for memory, projects, undo and dictation; Core and recalled
  lines replayed unchanged across turns; the keeper using only a loaded model.
- Host/origin checks, desktop/phone authentication, private route isolation,
  streaming parsing, durable request IDs, persistence and interrupted recovery.
- Electron bridge sandbox and action allowlists using mocked Electron.
- Installer upgrade/rollback, checksums, payload allowlist and unsafe archive/asset
  rejection using fake runtime archives.
- Synthetic context experiment policy/response checks. No hosted JEV call is
  required by or made during the normal test suite.

## Live follow-up — October 10, 2026

A fresh GitHub clone completed npm installation and production build. The real
Electron 44.7.0 app and an isolated packaged installation both launched. The
archive checksum and all 110 payload hashes matched; installation into a path
containing spaces succeeded. Installer upgrade/rollback checks also passed.

Desktop controls discovered and connected an existing llama.cpp model server.
Real local chat succeeded. A custom external harness launched through Black
Team's provider environment and obtained the expected response from that model.
This does not establish compatibility with every third-party harness.

The real Hermes host created and read workspace files. Cancellation stopped its
process group in 1.55 seconds, and resuming preserved the saved session and prior
conversation. A fix shares installed Hermes dependencies instead of reinstalling
several gigabytes per conversation, while retaining separate conversation state.
One model turn selected an incorrect nested path and added an unwanted newline;
model task accuracy remains a limitation.

Desktop phone setup enabled a separate private Tailscale route. A remote Mac
client verified pairing, reconnect, and rejection of unpaired, wrong-key,
cross-origin and direct-network access. Automated checks cover cookie persistence
and revocation. This is remote-client evidence, not physical phone certification.

## Guided setup review — October 10, 2026

The revised desktop was opened with an isolated fresh application profile. Real
Electron UI controls were exercised through Clawd Cursor's DOM interface:

- Four model connection choices, local server discovery, model selection, and
  Save and open chat.
- Installed Hermes detection and one-button connection, followed by its Connected
  state and direct Agent conversation action.
- A detected Codex launcher was added and saved without typing paths or JSON.
  This checks launcher setup, not Codex's local provider compatibility.
- One-button phone setup detected the current Tailscale computer/account and
  prepared the pairing QR/link on the separate portable-app route.

New automated checks cover bounded installation discovery, incomplete installs,
virtual-environment interpreter identity, phone setup and disabled-access cleanup
failure, retry after an unsuccessful pairing exchange, native action locking and
fixed installation-help destinations. The real UI retained an unsent Agent draft and its work mode after visiting
Settings and returning to Conversations; uncertain sends retain their request identity and
prevent switching to a different conversation until resolved.

These checks do not certify visual layout or physical phone scanning. The earlier
packaged archive predates this UI revision; it must be rebuilt and checked before
shipping the new flows as a binary. The [product principles](PRODUCT-PRINCIPLES.md)
record the simplicity guideline and the remaining acceptance scenarios.

## Live follow-up — October 11, 2026 (alpha.4)

On one Linux laptop (CPU only), the portable backend was run without mocks
against an existing llama.cpp server holding a 35B Q4 model at a 65,536-token
context, connected as a local server.

- **Code:** asked to change a function in a small Python file, run it, report the
  output and save a fact. It searched, read, edited, ran and remembered in 57
  seconds; the file and the reported output (`15`) were correct. Measured 49
  tokens/s reading and 13 writing, using 1,998 of a 35,185-token working budget.
- **Memory:** the fact was filed under the project with a journal entry. A new
  Chat conversation asking about it was handed that one line and answered
  correctly in 6 seconds.
- **Undo:** undoing the recorded edit restored the original line.

The interface was also driven in headless Chromium against the same real
backend, with only the model scripted: creating a project from the sidebar, a
Code turn with two file changes, Undo, the memory graph and notes, Chat using
memory, Remember this, and the dictation button, at desktop and phone widths,
with no page errors.

The alpha.4 Linux package was then built and checked on the same laptop: both
checksums verify, the payload contains the engine, tools and memory modules and
the license, and the packaged app started with an empty data folder, opened its
window, created its vault and engine folders, answered 401 without a session and
403 for a foreign Host header, and quit cleanly.

The published alpha.4 release was then installed and used the way a new user
would, on the same laptop on 2026-10-11. This was an empty home folder with a
stripped environment, not a separate Linux account: nothing from the developer's
own setup was visible to the installer or the app.

- **Download and install:** both release files were fetched from GitHub and both
  checksums verified. `install.sh` installed the app, launcher and menu entry,
  and refused a second install of the same version.
- **First run:** the installed app opened its real window on the setup screen.
  It was connected to the llama.cpp server through "Another server", found the
  model, and saved a 65,536-token context.
- **Code in the packaged build:** in a new project, asked to write a script, run
  it, report the output and save a fact. It did all three in 53 seconds; the
  file and reported output were correct and the diff with Undo appeared.
  Measured 48 tokens/s reading and 12 writing.
- **Memory in the packaged build:** the Memory graph showed the project's notes,
  and a new Chat conversation recalled the saved fact and answered correctly in
  11 seconds.
- **Privacy on disk:** the data folder and vault were mode 700 and the
  configuration and phone key files 600. Nothing was written outside the test
  home. No page errors.

That run showed replies displaying Markdown as raw text (`**bold**`, code
fences). Replies are now formatted, by a small renderer that builds interface
elements from text and never inserts HTML; links are shown with their address
and are not clickable. This fix is in alpha.5 and is covered by parser tests and a
rendered check at desktop and phone widths; the alpha.4 package does not have it.

The alpha.5 package was built and put through the same clean-home test on the
same day: checksums verified, the installer ran, first-run setup connected to
the local server, Code wrote and ran a file and saved a fact in 50 seconds with
its reply shown formatted, and Chat recalled the fact in 9 seconds. No page
errors.

Not covered by these runs: a separate Linux account or another machine, an
owned GGUF runtime or Ollama/LM Studio with Code, trimming and approvals during
a long real task, model condensing by a real model, and dictation with a real
speech tool.

The package's Electron sandbox helper is not installed setuid root, so the app
relies on unprivileged user namespaces, which Ubuntu 24.04 and later deny to
programs without an AppArmor profile. From alpha.6 the installer and launcher
detect this, explain it, and offer `--enable-sandbox`, which installs one
profile through `sudo`. This was tested with simulated kernel settings, and the
generated profile compiles with the AppArmor 4.0.1 parser from Ubuntu 24.04. It
has not been run on an Ubuntu machine, so whether the window then starts there
is still unconfirmed.

The alpha.6 package was built and put through the clean-home test on
2026-10-11: checksums verified, the installer ran, the window started as before
on this unrestricted laptop, Code wrote and ran a file and saved a fact in 67
seconds, and Chat recalled it in 12 seconds, with no page errors. With the
Ubuntu restriction simulated against the installed package, it reported the
blocked sandbox and printed the `--enable-sandbox` instruction.

## Live follow-up — October 11, 2026 (alpha.7)

Four changes merged after alpha.6, each checked from source before the package
was built:

- **Saved models and switching.** Each model set up joins a list; with two or
  more, the chat header is a menu and Settings lists them with Use and Remove.
  Driven in headless Chromium against the real backend and config store with a
  scripted model server: switch from the header, replies labelled by model,
  switch back, remove.
- **Agents found on the computer.** The Workspace page lists the agents on the
  command path with one-step Connect and Open. For Claude Code 2.1, Codex 0.162,
  Pi, OpenCode 1.19 and DeepSeek Harness 0.2, the settings Black Team builds were
  run through each real program against a logging stand-in server, and each sent
  its request to the given local address with the given model and key. A full
  session through a real model was not run for each; Aider was not installed.
- **Model finder and first-run flow.** On this laptop it found the running
  llama.cpp server on a non-standard port with its 65,536 context and two GGUF
  files, skipping three helper files. The two-step first run was driven against
  the real backend and the real finder. Ollama, LM Studio, Jan and KoboldCpp were
  not running; their handling is covered by scripted tests. Starting a found
  GGUF file through Black Team's own runtime was not run.
- **Computer readout.** Physical cores and threads, clock, temperature, memory
  the kernel can hand out, swap, the model server's own memory and usable disk
  space, checked against `lscpu`, `/proc/meminfo`, `df` and the model process's
  status on this laptop.

Automated suites at the build: 136 Node and 22 Python tests pass.

The alpha.7 package was then installed into an empty home folder with a
stripped environment and driven through its real window on the same laptop:
checksums verified; the first screen listed the running llama.cpp server with
its 65,536 context, already ticked; Add took it to step two, which listed Black
Team Code (no other agents are on a bare path); Start chatting opened the
conversation. In a new project, Code wrote and ran a file and saved a fact in 62
seconds with the reply labelled by model and shown formatted; the Memory graph
showed three notes; Chat recalled the fact in 15 seconds; Settings listed the
model as in use and the finder marked it as already saved; the Workspace cards
showed the model server holding 26.3 GB. No page errors.

## Live follow-up — October 11, 2026 (alpha.8)

Four changes merged after alpha.7, each checked from source:

- **Vault ready on first start.** A new vault gets its folders and a Core note
  holding only guidance, which the model never sees; the Memory page explains
  the flow until Core is written. Rendered against the real backend with a fresh
  data folder, including writing Core through the page.
- **Code map (graphify).** With graphify 0.9.85 installed, Code asked the map
  where risky commands are approved and answered correctly (`lib/tools.cjs`, the
  `run` tool, line 157) in 152 seconds on the llama.cpp server; the map was
  written under the data folder, not the project.
- **Thinking level.** The mode selector now carries the thinking controls. On
  the llama.cpp server, Off answered 17×23 in 4 tokens with no reasoning;
  Standard produced reasoning first (73 tokens in all).
- **Found models offered on the home page.** With Ornith saved by hand, the
  home page offered the two Qwen files on the laptop; Not now hid one and Add
  listed the other without changing the model in use.

Automated suites at the build: 140 Node and 22 Python tests pass.

The alpha.8 package was then installed into an empty home folder with a
stripped environment and driven through its real window on the same laptop:
checksums verified; the first screen found the running llama.cpp server; Add
took it to step two and the vault already held `Core.md`, `Notes/`, `Projects/`
and `Archive/`; the Memory page showed the introduction; the Chat / Code page
showed the Thinking selector at Standard. In a new project, Code (thinking on)
wrote and ran a file and saved a fact in 84 seconds with the reply labelled and
formatted; the Memory graph showed four notes; Chat recalled the fact in 31
seconds; Settings showed the Code map card reporting graphify not installed,
as a bare path has none. No page errors.

## Live follow-up — October 11, 2026 (alpha.9)

One change merged after alpha.8: the launch plan for model files. The
llama-server build's help is read once and each setting is added only when that
build understands it: physical-core threads, smaller CPU batches, a 1 GiB prompt
cache, an eight-bit KV cache with flash attention, the vision projector and a
draft model found beside the file. Files are named from their own GGUF metadata
and offered a context that fits beside their weights. Checked with unit tests
(launch plan, GGUF reader, finder, desktop wiring) and a dry plan for the
laptop's Qwen 3.8 27B file with the mainline llama.cpp build, which matched the
user's hand-tuned launch in substance.

The plan was then run for real on the laptop, with the usual model server
stopped so the file fit in memory. Through the same `ModelRuntime` code path
the app uses, the finder's description of the Qwen 3.8 27B Q4_K_XL file
(32,768 context, 6 threads, projector and MTP draft found beside it) started
the mainline llama.cpp build 11390 with all four planned features; the server
was ready in 17 seconds the first time and 5 seconds warm, reported the same
model file and 32,768 context, enforced the private key, and the process used
23.8 GiB. Two chat completions answered correctly and the runtime stopped
cleanly. On a 1,063-token prompt it processed 5.1 tokens/s and generated 1.36
tokens/s; without the draft file, 5.1 and 1.27. The user's own hand-tuned
launch of the same file on a different (forked) llama.cpp build measured 6.1
and 2.34 on the same prompt, so the plan runs the model well for a mainline
build but a specialised build is still faster at generation. That forked build
also rejects `--no-webui`, which the plan always passes, so it cannot be used
as Black Team's runtime; the finder only proposes a running server's executable
when no `llama-server` is on PATH.

That was fixed before the package was rebuilt: `--no-webui`, `--alias` and
`--n-gpu-layers` are now added only when the build's help lists them (with
`--webui none` for builds that take a value, and `-ngl` for that spelling), a
help text without `--port` keeps the basics because the build could not be
asked, and a build whose help shows `--spec-type mtp:...` gets the model's own
MTP heads enabled instead of a draft file it cannot load. Run live through the
same `ModelRuntime` path, the forked build then started the Qwen file with
"6 threads, q8 cache, vision, MTP", was ready in 2.6 seconds warm, enforced the
private key, and answered the same prompts at 6.5 tokens/s prompt and 2.0
tokens/s generation, matching the user's hand-tuned launch. The mainline build's
plan is unchanged.

Automated suites at the build: 145 Node and 22 Python tests pass.

The alpha.9 package was rebuilt with that fix and installed into an empty
home folder with a stripped environment, then driven through its real window
on the same laptop: checksums verified; the payload holds the corrected launch
plan; the first screen found the running llama.cpp server, already ticked, and
one click added it; step two named it ready; in a new project, Code (thinking
at Standard) created `greeting.txt` with the exact requested line and saved the
requested fact to the vault in 80 seconds without asking for an approval; a
fresh Chat recalled the fact in 7 seconds, citing the memory note it used; the
Memory page listed the project's conversations; Settings showed the Code map
card and the saved model; the Workspace cards showed the model server's 24.5
GB. The vault held `Core.md`, the project's Overview and Journal and the saved
note. One console error appeared on every load: the page's own inline theme
script is blocked by its Content Security Policy (`script-src 'self'`), so the
saved theme is applied a moment later by the app instead of before first paint.
It does not affect function; a fix is to allow that script's hash.

## Live follow-up — October 12, 2026 (alpha.18)

Changes after alpha.17, all on macOS. The Linux code is unchanged.

**The room.** A Room page per project: members (any saved model, or the
subscription agents Claude Code and Codex, each with a role), a to-do list, and
a log. In a **team run** the person gives one goal; the lead (Claude Code by
default) plans at most six tasks and assigns them by role; members work one at
a time, given the goal, their task and the team's results so far; an optional
reviewer may send a task back once; the lead writes the report. Caps: six
tasks, twenty member runs, sixty minutes. Sharing among members is agreed once
before a run, in a text naming the members and which are cloud, bound by a
digest. A run with a cloud member needs a project that allows cloud models,
cannot be started from a phone, and keeps the memory vault out for every
member, local ones included. Outside a team run nothing moves between members
except a hand-off the person confirms after seeing its exact text.

**Which copy of a tool runs.** Claude Code and Codex are now looked for in the
folders the person's login shell searches, in its order. A Mac with an old copy
under Homebrew and a current one in `~/.local/bin` had been running the old one.

**Out of date.** A tool that says it requires a newer version is reported in
plain words with a button that runs its own updater in Terminal. When a
subscription agent is selected or run, at most every twelve hours, the
installed version is compared with the one on the npm registry and a line is
shown if a newer one exists. Nothing is updated without the person asking.

**Interface.** Text-only buttons are outlined or underlined so they read as
buttons, styled buttons show the pointing hand, and a Bold text / Plain text
switch sits under the theme picker.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 483
Swift tests pass on macOS. For a team with a cloud member they assert on every
member's request body: no Core text, no recalled notes, no memory tools.

Checked live on a Mac mini. From the command line, inside the logged-in
Terminal: Claude Code (lead), a local Ornith 1.5 9B and a free OpenRouter model
(reviewer) were given a bug to fix and a file to write; the agreement was
shown, four tasks planned, one sent back by the reviewer, the local member ran
the script, the lead reported; ten member runs. The owner then ran teams from
the Room page with Claude Code, Codex and a free OpenRouter model. The first
attempts failed at Codex (the old copy was being run); after the fix a run
finished with eleven member runs and a report, seen in the app's data. The
command-line tool started with a bare environment ran Codex on the model the
old copy had been refused.

Not checked: the Update button and the "is available" line in the app (both
tools were current); the Plain text setting, underlines and pointing hand in
the running app beyond the owner's own look; a team with more than three
members; a team run stopped part-way from the page. The clearing of an earlier
run's unfinished tasks has no test of its own.

## Live follow-up — October 11, 2026 (alpha.17)

One change after alpha.16, on macOS only: a **permission level** for each
subscription-agent conversation, and **signing in from Black Team**. The Linux
code is unchanged.

- Ask: Claude Code runs in its manual mode; what it is refused becomes an
  approval card, and what is allowed is resumed with `--allowedTools` naming
  exactly that command or file, for that resume only. Nothing outside the
  project folder can be approved. Codex cannot ask from inside another program,
  so Ask makes it read-only.
- Edit (the default): Claude Code `acceptEdits`, which also runs simple file
  commands such as `touch`; Codex `workspace-write`.
- Auto: Claude Code's own `auto` mode; Codex `--approve-for-me`.
- Neither tool is given a skip-permissions flag. Snapshot and roll back apply at
  every level.
- A signed-out tool is reported as such, with a button that opens the tool's own
  sign-in in Terminal.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 427
Swift tests pass on macOS.

Checked live on a Mac mini with the real tools, run inside the logged-in
Terminal from the command line: Claude Code in Ask created a file after
approval; in Auto it ran the command; Codex in Auto created a file and a
resumed follow-up created another; Codex in Ask could not write and said so.
The owner then used the Permission select in the app; a completed Claude Code
conversation with its level saved (Edit) was found in the app's data before
this release.

Not checked: Ask and Auto chosen from the app's own select (only Edit was seen
there); the sign-in button and signed-out detection against a really expired
login; compound commands in Ask.

Subscription agents must not be tested by running Claude Code over SSH on a
Mac: with the keychain locked it renews its login into a file and the keychain
copy goes stale. That happened once during this work and the owner had to sign
in again.

## Live follow-up — October 11, 2026 (alpha.16)

Two changes after alpha.15, both on macOS. The Linux code is unchanged; the
Linux package differs from alpha.15 only in its version and documents.

**OpenRouter models work.** In alpha.15 every message to an OpenRouter model
failed with "not a valid model ID": the model search sent Anthropic-style
headers to every service, and OpenRouter answers those with a list whose names
its chat route rejects. The headers now go to Anthropic only. Checked live with
the owner's key: the search returned real ids, and a free model (Nemotron 3.5
Lightning) answered a Chat message and completed a Code step that edited a
file. The owner then used the same free model in the app on a second Mac mini;
a completed cloud conversation with it was found in that app's data before this
release was made. A model saved with alpha.15 has the wrong id and must be
chosen again.

**Subscription agents.** Black Team can hand a task to the person's own Claude
Code or Codex command-line app, under their subscription and its own saved
login. A run counts as a cloud conversation and passes the same gate (local-only
projects, no silent conversion, not from a phone, nothing from the memory
vault). The project folder is archived first so a task can be rolled back.
Checked live on a Mac mini from the command line with the real tools: Claude
Code fixed a file, a follow-up resumed the same session and roll back restored
the file; Codex fixed a file and ran it to confirm; both were saved as cloud; a
run from a local conversation was refused before any tool started.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 409
Swift tests pass on macOS.

Not checked: the app's own screens for subscription agents (the model select
entries, the notice and the roll back button) have not been looked at or
driven by anyone; the 30-minute run limit; OpenAI, Anthropic and Google cloud
models directly; image attachments to a cloud model.

## Live follow-up — October 11, 2026 (alpha.15)

One change after alpha.14, on macOS only: **cloud models you bring yourself**.
A person can add an OpenAI-compatible cloud service by its HTTPS address, their
own key and a model id (presets for OpenRouter, OpenAI, Anthropic and Google).
Privacy is a rule the backend enforces: every conversation is local or cloud;
a local one is never sent to a cloud model without a conversion that names the
service; projects are local only unless switched; the memory vault is not used
in cloud conversations; a phone cannot start or convert one. The picker can
show only free models that can use tools. See `docs/PRIVACY.md`. The Linux code
is unchanged; the Linux package differs from alpha.14 only in its version and
documents.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 361
Swift tests pass on macOS, 40 of them for cloud models. They assert on the
request bodies themselves: no vault text, no memory tools, no llama.cpp-only
fields.

Checked on a Mac mini with a throwaway data folder against a stand-in server:
Chat and Code turns from the command line, a file edited through the stand-in's
tool calls, usage totals, and the retries that learn what a service rejects.
The variable that lets tests use a stand-in address is read only by the
command-line tool and is absent from the app binary.

The first real use, by the owner with a free OpenRouter model, failed: every
message was rejected as "not a valid model ID". The cause was in Black Team:
its model search sent Anthropic-style headers to every service, and OpenRouter
answers those with a different list whose names its chat route does not accept.
Those headers now go to Anthropic only. With that fix and the owner's key, a
free OpenRouter model (Nemotron 3.5 Lightning) answered a Chat message and
completed a Code step that edited a file. That is the only real service tried;
OpenAI, Anthropic and Google have not been tried directly, nor image attachments
to a cloud model. alpha.15 as released has the fault. (An earlier version of
this note said the owner had used a free model successfully before release;
that had not happened.)

## Live follow-up — October 11, 2026 (alpha.14)

One change after alpha.13, on macOS only: **image attachments in Chat**. Up to
four pictures per message, by "+ Files", drag and drop or paste. Each is scaled
to 1280 on its longer side and stored as a JPEG without metadata under
`attachments/` in the data folder; the conversation keeps a reference only, and
a paired phone is sent the text alone. A GGUF model needs its projector file:
the starter list names one for Ornith 1.5 9B and Qwen3.5 0.8B and 4B, and
attaching a picture offers the download and restarts the model with it. The
Linux code is unchanged; the Linux package differs from alpha.13 only in its
version and documents.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 321
Swift tests pass on macOS, 42 of them for images.

Checked live on a Mac mini. From the command line, Qwen3.5 0.8B answered "A red
circle." and "blue rectangle"; Ornith 1.5 9B with its own vision file answered
"A green triangle." and read "HERON 4721" from a picture of text. A 4000×3000
picture was stored as 1280×960; stored files were JPEG, mode 0600, with no EXIF
or GPS tags, and the conversation files held no image data. In the app's own
window with Ornith 1.5 9B: pasting a picture showed its preview, removing it
worked, sending got "It is a green triangle.", and Code mode had no image
button. With no vision file, the notice appeared, the 922 MB download ran with
progress, the running model restarted with the projector, and the next picture
was read correctly. Image cost on llama.cpp measured about one token per 32×32
pixels (1,614 for the largest picture sent); 1,700 is allowed per picture.

The owner then used image attachments in the app on a second Mac mini and
reported that they work. The Qwen3.5 4B vision file has not been downloaded or
tried. There are no image attachments from a paired phone.

## Live follow-up — October 11, 2026 (alpha.13)

One change after alpha.12: the Thinking selector in the web interface names its
levels as the Mac's "Set the pace" does, Fast, Balanced, Deep and Extended. It
used to say "Off · fastest" and "Standard". The values sent to the model are
unchanged. The web interface is shared, so this shows in the Linux window and
on a phone paired with either a Linux computer or a Mac.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 279
Swift tests pass on macOS.

Checked: the interface a Mac serves to a paired phone was fetched over the
tailnet and carried the new names; the owner then confirmed on a physical
iPhone that the selector reads Fast. The Linux package was installed as an
update over alpha.12 and its window opened on the first-run screen.

## Live follow-up — October 11, 2026 (alpha.12)

One change after alpha.11, on macOS only: **private phone access**. The Mac app
serves the web interface on 127.0.0.1:18199 while phone access is on, and
Tailscale Serve publishes it on the tailnet on HTTPS port 8449, as on Linux. The
Linux code is unchanged; the Linux package differs from alpha.11 only in its
version and documents.

Automated suites at the build: 148 Node and 22 Python tests pass on Linux; 279
Swift tests pass on macOS, 53 of them for phone access (wrong Host, wrong
Origin, non-loopback peer, missing or wrong Tailscale login, unpaired cookie,
wrong pairing secret, route not connected, access off, oversized body, path
traversal, and a phone calling a route it must not).

Checked live on a Mac mini with a throwaway data folder, from a laptop on the
same tailnet: the page loaded; an unpaired `/api/status` was refused (401); a
wrong pairing secret was refused (401); a request without an Origin was refused
(403); the right secret paired; the paired status held no model key, file path
or desktop setting. A phone-sized headless Chromium paired from the link, the
fragment left the address bar, and a chat message got the model's reply. After
a pairing reset the old cookie and old link were refused. From the real app
bundle, Enable private phone access created the route and a listener on
127.0.0.1 only, and Turn off, after its confirmation, removed both. The Mac's
other Tailscale Serve routes were identical before and after.

The owner then paired a physical iPhone with the app on a second Mac mini and
reported that it works. Android has not been tried. Notifications and sending
files by Taildrop are not part of the Mac app.

## Live follow-up — October 11, 2026 (alpha.11)

Changes after alpha.10:

- **DeepSeek Harness launch.** The preset started it with a profile named
  `terminal`, which exists only where a separate add-on has been installed; an
  ordinary install exited at once. It now starts the built-in `web` profile on a
  port Black Team picks. Black Team opens the page when it answers, unless the
  harness guards the page (it answers 401 or 403), in which case the harness
  opens the browser itself.
- **Logo.** The wordmark reads `/BLACK TEAM`.
- **macOS.** A native Swift app is in `macos/`; see `macos/README.md`. It is
  packaged separately from the Linux archive.

Automated suites at the build: 148 Node and 22 Python tests pass.

The alpha.11 package was checked as an update: in an empty home folder with a
stripped environment, the alpha.10 package was installed first and the alpha.11
installer run over it under the same prefix. It switched `current` to alpha.11
and left `previous` on alpha.10. The installed app was driven through its real
window on the same laptop, with DeepSeek Harness 0.2.0-rc.2 on the PATH: the
first screen found the running llama.cpp server and one click added it; the
agents list showed DeepSeek Harness and Connect turned into Open; Open started
`dsh --profile web --patch … --port <n>` in a terminal, the app reported
"DeepSeek Harness opened with" the model's name, the harness's plain address
answered 401, and one browser window titled DeepSeek Harness opened, from the
harness itself.

Not checked in this pass: a task sent through the DeepSeek Harness page to the
model, Chat and Code in the installed alpha.11 window (unchanged since
alpha.10), and DeepSeek Harness versions older than 0.2 on Linux.

## Live follow-up — October 11, 2026 (alpha.10)

One change after alpha.9: the theme bootstrap that applies a saved theme
before first paint moved from an inline script in `index.html` to
`public/theme.js`, loaded with an ordinary script tag and served by the local
backend from the same origin. The page's Content Security Policy is unchanged
(`script-src 'self'`); it no longer blocks anything of the page's own, so the
console error on every load is gone and a Light or Ghost theme is in place
before the app mounts. A new test keeps the page free of inline scripts and
inline event handlers and checks the bootstrap's saved, missing, unknown and
blocked-storage cases. Checked live with the source app over the DevTools
protocol: no console errors, `theme.js` served as JavaScript, and after saving
Light the attribute already read `light` while the document was still loading.

Automated suites at the build: 148 Node and 22 Python tests pass.

The alpha.10 package was then checked as an update: in an empty home folder
with a stripped environment, the alpha.9 package was installed first and the
alpha.10 installer run over it under the same prefix. It verified the payload,
staged the release, switched `current` to alpha.10 and left `previous` on
alpha.9. The installed app was driven through its real window on the same
laptop: no console errors on load (the page has no inline script and loads
`theme.js`); the first screen found the running llama.cpp server, already
ticked, and one click added it; in a new project, Code (thinking at Standard)
created `greeting.txt` with the exact requested line and saved the requested
fact in 61 seconds without an approval prompt; a fresh Chat recalled the fact
in 7 seconds, citing the memory note, and the stored reply read exactly "The
project codename is Heron."; the Memory page listed the project's two
conversations; Settings showed the Code map card; the Workspace cards showed
the model server's memory; choosing Light and reloading showed the attribute
already set to `light` while the document was still loading. The vault held
`Core.md` and the project's Overview, Journal and saved note.

## Still outstanding

- Installation under a separate account, on another machine and on other Linux
  distributions; the `--enable-sandbox` step on a real Ubuntu 24.04 machine; a
  simpler download/install experience.
- Live Ollama/LM Studio startup; owned GGUF startup on a GPU, with other models and other llama.cpp builds.
- Physical iPhone/Android Home Screen cookies, background/reconnect behavior,
  phone-triggered agent approvals and file downloads in this portable build.
- Real UI approval/denial of a model-requested risky tool, browser/desktop opt-ins,
  and additional named third-party harnesses.
- CPU/RAM readings compared against system measurements during sustained work.

The older machine-specific Camp's physical iPhone and image-upload results are
separate. Its local image customization is not included in this public source.

## Live release checklist

Two scripts run the first steps of this list by themselves and print PASS or
FAIL per step. `scripts/smoke-cli.sh <path to black-team>` goes through the
command on a Mac or on Linux. `node scripts/smoke-window.mjs` opens the Linux
window and presses its buttons: it downloads a starter model with the Download
button, opens every page and Settings section, types a chat and, with `--code` and `--approval`,
runs a coding task and a file deletion that it denies once and approves once. Give `--app <launcher>` to test an installed
package instead of the checkout. Both use a data folder of their own when asked
to, and both check that no model server is left running. Run them on each
machine before a release; they do not replace the hand checks below.

Use a clean Linux user account with the source dependencies installed. Configure
an owned GGUF and an existing server separately. Send a real streaming chat,
cancel, restart, change models and test context pressure. Confirm the configured
model receives requests and no unintended provider is used.

Configure Hermes using that user's own installation. Enable coding first; create
and read a harmless workspace file, approve/deny a prompted action, attach a
result, stop a turn and resume it. Then separately test browser/desktop opt-ins.
Confirm keys never appear in renderer status or logs. Launch at least two external
harnesses, checking each actually uses the chosen local provider. Check CPU and
RAM reporting during work; external jobs are not app-owned jobs.

Pair both an iPhone and Android phone. Verify correct-account plus paired-browser
access, wrong-account/unpaired rejection, agent approvals, private downloads,
reconnect/retry behavior, Home Screen install and revocation. Verify the computer
must remain awake and open for work to continue.

Package with a reviewed upstream Electron runtime, verify its upstream checksum,
then verify app archive checksums and fresh install/upgrade/rollback. Archives are
unsigned; SHA-256 checks integrity, not publisher identity. Do not label this
alpha production-ready, universally model-compatible, or multi-distro certified.

## Continuous integration template

The GitHub Actions build/test configuration is included as `docs/ci-checks.yml`.
It is a template and is not active. The publishing credential did not have GitHub's
`workflow` scope. To enable CI later, move this file to
`.github/workflows/checks.yml` using a GitHub session or credential permitted to
manage workflows. It builds the renderer and runs the automated suites without
downloading an Electron binary.

## Live follow-up — October 12, 2026 (alpha.19)

Changes after alpha.18: one engine for both platforms.

**The Swift engine on Linux.** The engine in `macos/Sources/BlackTeamKit`
builds and passes its tests on Linux (573 tests, 6 skipped; 513 on macOS). The
Linux parts are its own: the phone server on POSIX sockets, the runtime
download for Linux, terminal launching, hardware readout from `/proc` and
`/sys`.

**The `black-team` command.** One terminal program for Mac and Linux: an
interactive session with slash commands, `-p` for one message, and subcommands
for status, models, chat, code, agents and the room. On the Mac it is inside
the app; `black-team install-command` links it into `~/.local/bin`. Checked on a
Mac mini with Ornith 1.5 9B: a one-shot answer, a chat and a Code task that
wrote and re-read a file in a session; closing the terminal stopped the model
server each time. Only one program may start a local model at a time
(`engine.lock`), so the app and the command take turns.

**The Linux app runs on the Swift engine.** The Electron app starts
`black-team desktop-service` as a child process and talks to it over JSON lines
(`engine-client.cjs`); the engine serves the window and the phone on
`127.0.0.1:18199`. The Node engine in `lib/` is removed. The engine reads the
data folder the Node app wrote as it is; a fixture written by the alpha.18 Node
modules proves it in the tests. The Hermes runner is ported to Swift. The
packaged engine is fully static (Swift's Static Linux SDK, `scripts/build-engine.sh`)
so it does not depend on the C library of the build machine; the packager
refuses an engine that is not.

Checked on the development laptop (Arch), through the real window:
- a data folder in the alpha.18 format shows its model, conversations and
  project, and a new reply is saved;
- a clean first run reaches setup and saves a model;
- a running local server (Ornith 1.5 35B) answers a chat and completes a Code
  task; the same model loaded from its GGUF file by the app is ready in 18
  seconds and answers; two Code tasks run through Hermes in the workspace;
- a normal quit and a force-killed app both stop the engine and its model
  server and free the port and the lock;
- the packaged tarball installs over alpha.18 in a clean home and starts with
  the earlier data (see the release notes for the exact run).

Not checked for this release: phone pairing on Linux with the new engine (the
router and its tests are shared with the Mac, where pairing is in use), the
optional AppArmor profile on a system that needs it (the profile is unchanged
and names only the window program), and any distribution other than Arch. The
static engine made HTTPS requests on Arch; where another distribution keeps
its certificates could differ.

On macOS the app is the same as alpha.18 apart from carrying the `black-team`
command and reporting its version.

## Live follow-up — October 12, 2026 (alpha.20)

Changes after alpha.19.

**The Linux window has the Mac app's newer features**, in its own look: cloud
models with your own key (OpenRouter by default, with a filter for free models
that can use tools), the privacy questions before a conversation would leave
the computer, Claude Code and Codex with Ask, Edit and Auto, "Roll back this
task", picture attachments, and the Room with team runs. The desktop service
gained the actions and routes for them (`macos/Sources/BlackTeamKit/Desktop/`).
All of it is for the desktop window only: a paired phone is refused by the
engine, with one test per rule. Keys are kept in the private data folder
(0600) and never returned. Engine texts say "this computer" off macOS.

**Fixed.** The Linux window's messages were sent as if from a phone, so it
could never start a cloud conversation. In Ask mode, an approved file write
was still refused by Claude Code 2.1.295: a `Write(...)` rule no longer lets
Write through. The rule is now `Edit(//absolute/path)`, checked directly with
the tool. This fix applies to the Mac app as well.

Checked: Linux 602 engine tests (6 skipped), macOS 542 and 41, Node 43,
Python 23, no failures. In the real Linux window with scratch data: a
local-only project refuses Claude Code with its card; "Allow cloud models"
asks first; an Ask-mode Claude Code task asks once, writes the file, and
"Roll back this task" removes it; requests without the window's session are
refused. Also seen: a service's model list and the free filter (with a key
that is not real), saving and removing a cloud model, pictures, room members,
the agreement card, starting and stopping a team run, tasks, hand-off and the
log. alpha.20 installed over alpha.19 in a clean home kept the model,
conversation and project, answered a new chat, and shows the Room.

Not checked for this release: a chat sent to a real cloud service from the
Linux window; a Codex run from it; a team run that completes with a report on
Linux; the phone's view of these screens; the sign-in and Update buttons; the
Ask fix against Claude Code older than 2.1.295; and, as in alpha.19, phone
pairing on Linux, the AppArmor profile, and distributions other than Arch.
Not included: the vision-file download button in the Linux window.

## Live follow-up — October 12, 2026 (alpha.21)

Changes after alpha.20.

**The name people see is Black Team Agent.** Titles and labels use it: window
titles and About on Mac and Linux, the version line in the Linux sidebar, the
installer's messages and desktop entry, the README heading, and the command's
help text and session banner. Running text, the mode names Black Team Chat and
Black Team Code, the logo, the `black-team` command, data folders, the Mac
bundle identifier and file name, download names and the repository are
unchanged, so updates and existing data are not affected.

**A website**, `site/` in this repository, published at
https://rickndanger-ctrl.github.io/black-team/ from the `gh-pages` branch. It
makes no requests to other hosts and sets no cookies.

**Fixed.** `docs/PRIVACY.md` said the Linux app was local only, which stopped
being true in alpha.20. The Linux sidebar logo collapsed when the sidebar ran
out of height. One "this Mac" remained in the Linux cloud form.

Checked: Linux 602 engine tests (6 skipped), macOS 542 and 41, Node 43, Python
23, no failures. alpha.21 installed over alpha.20 in a clean home kept the
model, conversation and project, answered a new chat, and shows the new name
in the window title, the sidebar and the desktop entry.

Not checked for this release: the same list as alpha.20 (a chat sent to a real
cloud service from the Linux window, a Codex run from it, a completed team run
on Linux, a phone's view of the new screens, the Sign in and Update buttons,
the Ask fix against Claude Code older than 2.1.295, phone pairing on Linux, the
AppArmor profile, and distributions other than Arch).

## Live follow-up — October 12, 2026 (alpha.22)

Changes after alpha.21, in the Linux window.

**Download a starter model.** A "Download a model to this computer" panel on
first run and in Settings lists the starter models with size, licence and
context, marks the one recommended for the computer's memory, and downloads
the chosen one together with the llama.cpp program that runs it when none is
installed. Progress and Stop are shown. Until now only the Mac app and the
`black-team` command could do this.

**Download a model's vision file.** When a starter model has no vision file
yet, Chat offers "Download vision file" with its size, then shows progress.

Both are started by a desktop action that answers at once; progress is part
of the desktop status (`starterInstall`, `visionInstall`). A paired phone
cannot start either.

Checked: Linux 604 engine tests (6 skipped), macOS 544 and 41, Node 43, Python
23, no failures. In the real window with scratch data and real downloads: on
a clean first run, Download on the smallest starter fetched llama.cpp and the
model, set it up, and the model answered a chat; for a starter installed with
the command, the vision file (205 MB) downloaded with stage, percent and speed
shown, and the model then answered "red" to a red square sent as a picture.
alpha.22 installed over alpha.21 in a clean home kept the model, conversation
and project and answered a new chat.

Not checked for this release: Stop in the middle of a real download in the
window, and resuming afterwards (covered by the engine's tests only); the
three larger starter models; and the list carried from alpha.20 (a chat sent
to a real cloud service from the Linux window, a Codex run from it, a
completed team run on Linux, a phone's view of the newer screens, the Sign in
and Update buttons, the Ask fix against Claude Code older than 2.1.295, phone
pairing on Linux, the AppArmor profile, and distributions other than Arch).

On macOS the app is unchanged from alpha.21.

## Live follow-up — October 12, 2026 (alpha.23)

One fix after alpha.22, on both platforms.

**Team members who share a name no longer lose tasks.** In a real team run
with two members both named "Ornith" (a builder and a writer), the lead wrote
`"member":"Ornith (writer)"` in its plan, the form it had been shown, and
three of five tasks were dropped as naming someone not on the team; the run
built nothing. The lead is now given a distinct name for each member (the
role in brackets when names repeat, a number when the role does not settle
it), and a plan's member is matched by that name, the bare name, the name
with its role, the role alone, or the id. A name that is on the team is never
dropped. The agreement text also agrees in number ("Claude Code is cloud").

Checked: a test with the exact member strings the real lead wrote, looser
forms, and members with the same name and role. Linux 605 engine tests (6
skipped), macOS 545 and 41, Node 43, Python 23, no failures. alpha.23
installed over alpha.22 in a clean home kept the model, conversation and
project and answered a new chat.

Not checked for this release: a fresh real team run with two same-named
members after the fix; and the lists carried from alpha.20 and alpha.22.

## Live follow-up — October 13, 2026 (after alpha.23, released in alpha.24)

**A repeatable check of the Linux window.** `scripts/smoke-window.mjs` opens
the window on a data folder of its own and presses its buttons. On the Dell
laptop (Intel i7-10810U, no graphics card), from a fresh folder: the Download
button fetched and set up Ornith 1.5 9B in 177 s; all six pages and the three
Settings sections opened with no error shown; a typed chat was answered
("Hello!", 20 s including loading the model); a coding task typed into Code
wrote the file it was asked for in 176 s; the window reported no errors of its
own, closed when asked and left no model server running. The same run with
Qwen3.5 0.8B took 20 s to set up and 5 s to answer. Run against the installed
alpha.23 package with `--app`, every step passed as well.

**Wide tables in the room's team conversation.** A layout rule meant for the
row with the member's name also matched the text under it, so a reply with
more than one block was laid out side by side: a paragraph 147 px wide next to
a table squeezed into 325 px of a 525 px line. The rule now matches the name
row only; measured in the window, the same paragraph and table each take the
full 525 px.

Checked: Node 43 and Python 24 tests, no failures. The engine is unchanged
since the fixes merged earlier the same day (Linux 606, macOS 546 and 41).

Not checked: the window test's coding step with a task that asks for approval
(this one needed none); the window test on a Linux computer other than the
Dell.

## Live follow-up — October 13, 2026 (alpha.24)

Fixes found by testing alpha.23 on three computers, and two scripts that
repeat that testing.

**The smallest starter model answers simple questions.** Qwen3.5 0.8B refused
"17 plus 25" ("I do not have the ability to perform arithmetic"). The app sent
thinking on by default, and the model reasoned from "this conversation has no
tools" to "I cannot do arithmetic". The chat instructions now say what to do
before what is not available (on that model, 20 of 20 simple questions right
with thinking on and off; the old wording gave 20 of 24 with thinking on), and
a starter model marked as not thinking is asked without thinking at every
pace. The reworded instructions apply to every local chat.

**The Linux command reports its version.** The packaged `bin/black-team
--version` said `0.1.0-dev`; it now reads the version of the app it came with.

**The Linux installer sets up the `black-team` command.** `install.sh` links
it next to the launcher when that name is free, and prints its path either way.

**Wide tables in the room's team conversation** use the full width (see the
entry above).

Checked: Linux 606 engine tests (6 skipped), macOS 546 and 41, Node 43, Python
24, no failures. In a clean home on the Dell: alpha.23 installed, the window
test downloaded Qwen3.5 0.8B and chatted; alpha.24 installed over it kept the
model and the conversation, linked the command (`black-team 0.1.0-alpha.24`),
and passed the window test and the command test. Through the packaged command
that model answered "42" and "Paris".

Not checked for this release: the window test on a Linux computer other than
the Dell; a coding task that asks for approval in the window test; and the
lists carried from alpha.20, alpha.22 and alpha.23.

## Live follow-up — October 13, 2026 (alpha.25)

Three small fixes after alpha.24, and the test scripts extended.

**The Room page shows changes made elsewhere.** It read its room once, and
again only while a run or a task was going, so a member or task changed from
the `black-team` command or the phone appeared only after leaving the page.
It now reads quietly every 10 s and when the window comes back into view. The
Mac app does the same; it was told only about changes made inside itself.

**Lines typed ahead in the `black-team` session are kept.** Keys typed after
an Enter that arrived in the same read were thrown away, so of four commands
sent at once only the first ran. They now wait for the next line. A question
(an approval, a choice) still takes only what is typed after it is shown.

**A window run from the checkout uses the newest engine build.** It looked
only at `macos/.build/release` and `debug`, never at the engine
`scripts/build-engine.sh` makes, and could start an old build that had no
starter models. Installed packages were not affected.

**The window test covers approval.** `scripts/smoke-window.mjs --approval`
asks Code to delete a file twice: denied, the file stays; approved once, it
goes.

Checked: Linux 606 engine tests (6 skipped), macOS 546, Node 43, Python 24, no
failures. In the Linux window, a member added from the command appeared on the
open Room page within the 10 s cycle. On the Dell with Ornith 1.5 9B, Deny
kept the file and Approve once deleted it, each asked once. In a clean home,
alpha.25 installed over alpha.24 kept the model and the conversation and
passed the window test and the command test; four commands sent at once to
the packaged command all ran in order. A real team run with two members both
named Ornith (alpha.24, Ornith 1.5 9B, Mac): six tasks planned, none left
out, both members given work, both files written.

Not checked for this release: the Mac app's Room refresh on screen (it
compiles and calls the load the page already used); the window test on a
Linux computer other than the Dell; and the lists carried from alpha.20 and
alpha.22.

## Live follow-up — October 13, 2026 (alpha.26)

One change to the Linux window after alpha.25.

**A microphone beside every writing box.** The dictation button was only on
the message box. One shared button now sits beside the Room goal, member
role, task title and send-back note, the memory search, note name and note
editor, and both project name boxes. Paths, addresses, keys and number fields
have none. The system has one dictation session, so pressing a second
microphone stops the first. The message box's microphone is switched off
while the box itself is; before, it could start listening with nowhere to
type. The buttons show only when a dictation tool is found (Voxtype), as
before. The Mac app is unchanged: it has no dictation button, and macOS
dictation works in its text boxes already.

Checked: Linux 606 engine tests (6 skipped), macOS 546 (5 skipped), Node 43,
Python 24, no failures. In the Linux window on a fresh data folder, with the
dictate call answered locally, each microphone moved the cursor to its own
box (Search memory, New note name, Note editor, Role, Goal, Task title) and
lit up, with no window errors. In a clean home, alpha.26 installed over
alpha.25 kept the model and the conversation and passed the window test and
the command test.

Not checked for this release: real speech arriving in the new boxes; the
send-back note and sidebar project microphones pressed in the window (same
button); the window test on a Linux computer other than the Dell; and the
lists carried from alpha.20 and alpha.22.

## Live follow-up — October 13, 2026 (alpha.27)

One layout fix to the Linux window after alpha.26.

**Room boxes keep a readable width beside their microphone.** In "Add a
member" the role box was squeezed until its placeholder was cut off. A
general rule for inputs in a button row made the Room's role, task title and
send-back note boxes shrink instead of letting the row wrap. Each box and its
microphone are now one group that moves to its own line before the box gets
narrow. The Mac app is unchanged.

Checked: Linux 606 engine tests (6 skipped), macOS 546 (5 skipped), Node 43,
Python 24, no failures. In the Linux window at 800 px wide on a fresh data
folder, the role box was 274 px and showed its whole placeholder, the task
title box 214 px with nothing cut off, and the page did not scroll sideways.
In a clean home, alpha.27 installed over alpha.26 kept the model and the
conversations and passed the window test and the command test.

Not checked for this release: the send-back note box on screen (same
grouping); the Room at phone width; real speech arriving in the boxes that
gained a microphone in alpha.26; the window test on a Linux computer other
than the Dell; and the lists carried from alpha.20 and alpha.22.

## Live follow-up — October 13, 2026 (alpha.28)

One change to how found models are handled, in the shared engine.

**Found models join the list by themselves.** A model found at first setup
went into the list, but one that turned up later (a server started afterwards,
a new model file) was only offered, with an Add step of its own. Once Black
Team is set up, every found model that can run is now added when it is found;
the model in use does not change. A model that was removed or passed over
stays out, and adding it by hand still works. A file larger than the
computer's memory, a file with no llama.cpp to run it, Black Team's own
running server and anything past the 24-model limit are not added. A file
that a saved server entry already serves is no longer offered a second time.
The Linux home page names what was added; `black-team find` prints an `added`
line for each. First-run setup still shows its list to tick.

Checked: Linux 607 engine tests (6 skipped), macOS 547 (5 skipped), Node 43,
Python 24, no failures. On the Dell, with a scratch copy of a setup that had
one saved model, `black-team find` added a running llama.cpp server and a
second model file, left the model in use alone, and added nothing on a second
run; the Linux window showed the note on its home page. In a clean home,
alpha.28 installed over alpha.27 kept the model and the conversation, passed
the window test and the command test, and its list then held the three models
found on that computer beside the starter model. The notarized Mac app passed
the command test on two Macs (one with a chat and a coding task on real data).

Not checked for this release: a found model being added on a Mac (neither
test Mac had one that was not already in its list), and the Mac window, which
gets the behaviour from the engine but shows no note; Ollama or LM Studio
servers offering many models; removing a model in the window and looking
again (covered by an engine test only); the window test on a Linux computer
other than the Dell; and the lists carried from alpha.20 and alpha.22.

## Live follow-up — October 13, 2026 (alpha.29)

Six pieces: a found model is started from its file when its server is not
running (and a server that goes away after Black Team connected to it is
replaced the same way), with a question before another loaded model is
stopped to make room; the model catalogue ranked for this computer, Hugging
Face search and download; Optimize, run by itself after a download, with hand
edits winning over its result; one approval that connects every agent found
and can install Hermes Agent, Black Team Code staying the default engine; the
Room's driven runs, where a paid agent hands work to local members; and
Hermes's tool groups, skills, plugins and MCP servers with their reading cost.

Checked: Linux 767 engine tests (8 skipped), Node 52, Python 28, no failures.
On the Dell, in the Linux window with a fresh data folder and the real Ornith
1.5 35B-A3B: first run found Ornith's server and both Qwen 3.8 files; one
approval connected Claude Code, Codex, Pi, OpenCode, Hermes Terminal and the
installed Hermes; a chat was answered in 6 s. With Ornith's server stopped,
Black Team started the file itself and answered in 41 s. With Ornith loaded by
its own launcher, choosing Qwen 3.8 asked to stop Ornith (22.2 GB); after
approval only that server stopped and Qwen answered in 89 s. Qwen3.5 0.8B was
downloaded from Get a model with its vision file in 36 s; Optimize then ran by
itself, tried three settings and kept 5 threads (reads 106 tokens/s, writes
25), and put the model in use back. A Code task through Hermes on Ornith wrote
the asked-for file (294 s, including loading Ornith). The window test passed on
a fresh folder with the tiny model, including approve and deny.

Found and fixed while testing: the recommended picks did not show (entries had
no id), a server that had gone away after connecting was still used, and the
memory question never appeared on Linux because the system counts a loaded
model's weights as available.

Not checked for this release: a real driven Room run (it needs a paid
subscription or key; tested with stand-ins only), the Hermes Agent download
on a computer without Hermes (run once by its builder in a sealed scratch
home), the Mac app and its screens, which do not show the new pages yet, and a
computer other than the Dell.

## Live follow-up — October 14, 2026 (alpha.30)

Four pieces: the background service (a per-user systemd or launchd unit the
window attaches to, with schedules, an inbox for questions asked while nobody
is watching, unattended permissions, unloading an idle model and restarting
helpers that stop answering); Black Team Code's run controls (phases shown as
it plans, works and checks, pause, resume and continue, token and money
ceilings, tool arguments checked and repaired before they run, and skills it
can save in the same `SKILL.md` form Hermes uses); the organization (roles
staffed by any model, tickets moving Intake → Spec → Design → Plan → Build →
Review → QA → Ship with approvals at the gates, a branch and folder per ticket,
a ledger and a stand-up), and an organization that works from a board of
ticket notes in an Obsidian vault.

Checked: Linux 948 engine tests (8 skipped), Node 83, Python 32; Mac 888 engine
tests (8 skipped); no failures. On the Dell with the real Ornith 1.5 35B-A3B: a
Code task showed its phases and finished in 88 s; a skill was saved only after
approval and written as `SKILL.md`; an organization ticket ("Add greet.sh") on a
scratch project went from Intake through the spec gate, Build on its own branch,
Review and the Ship gate to done, about 152,000 local tokens, with the main
branch untouched. alpha.30 installed over alpha.29 in a clean home kept working;
the window test passed there with the tiny model, including approve and deny.

Found and fixed while testing: `org start` ended at once; a ticket stayed
"running" after its run had ended; approvals could not be answered without the
service (the terminal now asks); roles had no model when none was named (the
model in use is now used); the model changed folder into the main checkout
during Build; the Ship step asked for a file instead of a reply; and on the Mac
a stopped helper could hang the service because the wait for it blocked.

Not checked for this release: a real driven Room run (it needs a paid
subscription or key), a service left running for days, the organization on a
real project rather than a scratch one, the Mac app's screens, which do not
show the new pages yet, and a computer other than the Dell.

## Live follow-up — December 5, 2026 (alpha.31)

The main pieces: harnesses that work on local models (lean launches for Claude
Code, Codex, OpenCode, DeepSeek Harness, Pi and Aider, a warm-up with progress
before a harness opens, and longer timeouts), automatic tuning on first load
with batch sizes, cluster guests that report their free memory so tuning can
try larger batches safely, fast-first sharing and drop handling for Instant
Cluster, counting a Mac's cached files as available memory, and the work merged
since alpha.30 (Ask or Bypass, the Camp desktop shell on Linux, pinned
conversations and projects, dictation, and approval-gated mail and calendar
actions).

Checked: Linux 968 engine tests (10 skipped), Node 105, Python 32; Mac 931
engine tests (11 skipped); no failures. Live on a two-Mac Instant Cluster
(Qwen4-35B-A3B, one Mac hosting, one lending 5 GB): auto-tune ran by itself,
kept the 65,536 context and the person's thread count, and chose batch 256/128;
a 3,336-token prompt then read at 294 tokens/s against 190 with the old
default, and Codex answered "hi" in 24.5 s; every harness answered "hi" in
under 30 s on that cluster. With a 9B model loaded on a Mac, the check before
starting a second model gave the same free memory as alpha.30. alpha.31
installed over alpha.30 in a clean home kept the model and conversations; the
command test passed and the window test passed with the tiny model. In three
window runs, the deny step once found the Code button switched off and the
approve step once failed because the 0.8B model did not ask to delete the
file; every step passed in the third run. The notarized Mac app passed
Gatekeeper and the command test with the tiny model.

Found and fixed while testing: auto-tune shrank a model's context and never
tried batch sizes on a cluster; tuning failed under a fixed cluster port; every
batch size was refused on a guest lending its usual share; the check before a
second model treated a loaded model's whole file as used free memory; on Linux
the Overnight Rematch checker needed zsh, which most Linux computers do not
have; and several new tests did not build on Linux.

Not checked for this release: a real driven Room run (it needs a paid
subscription or key), the mail and calendar actions against a real account,
DeepSeek Harness's first-request size in its web interface, and a Linux
computer other than the Dell.
