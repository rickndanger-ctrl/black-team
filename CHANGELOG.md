# Changelog

What changed in Black Team Agent, newest first. Versions match the release downloads.

## Unreleased

- The Chat / Code / Agent buttons and New conversation now say why they are off (a reply or task is still finishing) and come back on their own; the window test waits for them instead of failing on a moment.

## 0.1.0-alpha.31 (2026-12-05)

### Lean harness launches

Claude Code, Codex, OpenCode, DeepSeek Harness, Pi and Aider now start with a much smaller first prompt. A local model reads the whole first request before it answers, so a smaller prompt means a faster first reply. Black Team leaves out your own (global) instruction files, memory, plugins, skills, MCP servers, web search and telemetry, using only options each harness documents. The project's own `AGENTS.md` and `CLAUDE.md` still load, and the core coding tools (read and edit files, run commands) stay. Your own harness settings are never changed: Claude Code, Codex, Pi and DeepSeek Harness get their own settings folder inside Black Team's data folder, and OpenCode gets a config folder there that leaves out only your OpenCode settings.

First request for "hi", in tokens, measured against a stand-in model server with a test home that has a personal instruction file, a skill and an MCP server, in a project with its own `AGENTS.md` and `CLAUDE.md`:

| Harness | Before | After |
| --- | ---: | ---: |
| Claude Code | 13,542 | 5,524 |
| Codex | 12,723 | 8,629 |
| OpenCode | 8,233 | 5,053 |
| DeepSeek Harness | 7,012 | about 1,461 (estimate, not yet confirmed in its web interface) |
| Pi | 1,441 | 1,255 |
| Aider | 977 | 783 |

The "after" numbers include the project's small test instruction file; a long one adds to them.

### Other changes

- **Warm-up before a harness opens.** The model is loaded and has answered once before the harness gets the terminal. Black Team shows progress while the model loads and reads, so you no longer wait in front of a blank harness.
- **Longer timeouts for slow local reads.** Harnesses wait much longer for the first reply, so a long prompt on a slow computer no longer times out.
- **Automatic tuning on first load.** The first time a model loads, Black Team tunes its settings, including batch and micro-batch sizes, for your hardware. Choose Skip to use the usual defaults.
- **Clusters tune batch sizes safely.** A Mac or Linux computer lending its memory now tells the host how much memory it has free and how large its worker is, over the same paired and encrypted link, only when the host asks. Auto-tune uses that to try larger batch sizes on a cluster, checks each guest's memory during every trial, and stops the moment a guest runs low. A guest that does not answer (an older version, asleep, or slow) is left on the usual 128/64 sizes, and the tuning record says so. Hosts and guests of different versions keep working together.
- **Instant Cluster fills fast machines first by default, and copes with drops.** A new install shares the model out with "Fill fast machines first" on (a choice you made earlier is kept), and the panel says plainly when a machine is left at 0% and adds nothing right now. If the model stops or a computer leaves while you work, Black Team tells you, tools that are connected are refused straight away instead of waiting, and Reload starts the model again on the devices that are left. "Uncluster & Reload" checks that the model fits on this Mac first and says so if it needs the cluster. Auto-tune ignores a computer that holds none of the model.
- **Auto-tune no longer shrinks your context or fails on a cluster.** Tuning never lowers a model's context below the one you set (or below what the largest harness needs), and a result saved by an older version that did is ignored and the context put back. On a cluster, auto-tune now gets time for a slow first load, skips host thread counts (they hardly matter there) and tries the batch sizes, using a context large enough for its long test. The tuning record stores the graphics-chip setting the test really used. Test launches never take the cluster's fixed client port, and a failure with a passing cause (no free port, a time limit) is not remembered, so auto-tune tries again later.
- **Auto-tune judges a lending Mac against itself.** A Mac that lends its usual share of memory already sits below the safe margin, so every larger batch size used to be refused. Each size is now compared with the same Mac running the usual sizes, and is refused only if its free memory falls clearly below that (by 512 MiB or a tenth, whichever is more), it drops under 1 GiB, or its worker grows past what it lent. On a cluster your own thread count is kept, and the progress bar shows the longer time a cluster run can take.
- **Guard-rail tests.** A test fails if any harness preset loses its lean options or drops the project's instruction files. An opt-in test starts each installed harness against a stand-in model server on this computer and fails if its first request grows past a set size, leaves out the project's `AGENTS.md`/`CLAUDE.md`, or includes the person's own instruction file or MCP server. Run it with `BLACK_TEAM_HARNESS_BUDGET=1 swift test --filter PresetGuard` in `macos/`.
- **Memory counts cached files.** Black Team now counts the file cache a Mac can drop at once as available memory, without counting anything twice, and keeps compressed memory out so a lending Mac never swaps. The check before starting a second model still gives the same answer while another model is loaded.
- **Overnight Rematch checks run on Linux.** The checker used zsh, which most Linux computers do not have; it now uses bash where zsh is not installed.
