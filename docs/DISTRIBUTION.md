# Black Team Agent Linux preview

This is an unsigned Linux x86-64 alpha. It includes an upstream Electron runtime
and the Black Team application. The `BUILD.json` inside the installed release
records both versions. The alpha.31 package was tested with Electron 44.7.0.
Older archives may contain an older runtime and older application features;
check their `BUILD.json` rather than assuming all alpha archives are equivalent.
This preview is not a claim of support across all Linux distributions.

## Install and launch

A source download from GitHub is not an installable desktop archive. If the
repository has no release assets yet, use the README’s **Run from source** steps.
The instructions below apply only to a packaged `linux-x64.tar.gz` release.

Download both the archive and its matching `.sha256` file into the same folder,
then verify and extract them. For alpha.31:

```sh
sha256sum -c black-team-0.1.0-alpha.31-linux-x64.tar.gz.sha256
tar -xzf black-team-0.1.0-alpha.31-linux-x64.tar.gz
cd black-team-0.1.0-alpha.31-linux-x64
```

Extract the complete `black-team-<version>-linux-x64.tar.gz` archive. From the
extracted folder run:

```sh
./install.sh
~/.local/bin/black-team-desktop
```

The application menu entry is **Black Team**. The executable is deliberately named
`black-team-desktop` so the installer will not replace an existing `black-team`
command. Installation requires no administrator access and does not start the app.
The installer refuses to replace unrelated files at its managed launcher/menu paths.

The default install is `~/.local/share/black-team/releases/<version>` with a
`current` symlink. Use `./install.sh --prefix /absolute/directory` to install under
another prefix; its `bin` and `share` directories are used. Keep the extracted
archive if you want to reinstall elsewhere. The installer supports paths with
spaces and does not modify shell configuration.

Black Team's application data is held separately in its per-user data directory
(`~/.local/share/black-team-data` with the default Linux environment). Installing
or rolling back does not delete conversations, settings or imported model files.
The runtime is not granted setuid permissions; Electron's sandbox remains enabled.

## Updates and rollback

Quit Black Team before applying an update. Obtain a newer versioned archive,
extract it, and run its installer using the same prefix. The installer validates
the payload SHA-256, stages the release, then atomically switches `current`.
Earlier releases remain on disk and `previous` points at the release replaced.
An already-installed version is not overwritten.

```sh
~/.local/bin/black-team-desktop --rollback
```

If you turned on the [background service](SERVICE.md) (`black-team service install`), an update
or rollback stops it while the release changes and starts it again afterwards, only when it was
running. The installer touches only the unit that Black Team wrote (it carries the
`black-team-managed-v1` marker and points into this install), never starts or enables anything
that was not already running, and never writes the unit itself. The unit names
`.../current/resources/app/bin/black-team`, so it follows `current` to the new release. A window
and a service of different versions ask you to restart the service.

Rollback swaps `current` and `previous`. It does not roll back application data;
future releases that change data formats must document compatibility. This alpha
does not include an automatic updater, update server, publisher signature,
license activation service or recurring online license check. SHA-256 sidecars
detect corruption; they do not authenticate the publisher.

## Runtime and system requirements

This preview targets Linux x86-64. It needs the desktop libraries required by its
bundled Electron version (including glibc, GTK 3, NSS, ALSA and X11/Wayland support)
and a working Chromium sandbox/user-namespace configuration. The installer needs
standard shell/core utilities plus `tar`, `gzip` and `sha256sum`. A successful
installation is not a guarantee that a particular distribution can launch it.
Do not work around launch errors by adding `--no-sandbox`.

## Sandbox on Ubuntu 24.04 and later

Black Team's window runs inside Chromium's sandbox, which needs unprivileged
user namespaces. Ubuntu 24.04 and later deny those to any program that has no
AppArmor profile, so on those systems the window cannot start after a plain
install. The installer and the launcher detect this and say so. To allow the
sandbox for this Black Team install only:

```sh
~/.local/bin/black-team-desktop --enable-sandbox
```

This shows the profile, asks for your password through `sudo`, installs it as
`/etc/apparmor.d/black-team-<id>` and loads it. It is the same kind of profile
Ubuntu ships for other Chromium-based applications: it confines nothing and
grants only the right to create the sandbox. It names this install's folder, so
it carries over to updates under the same prefix, and each prefix needs its own.
It is the only step that uses root; nothing else in Black Team does.

To see the profile without installing it, run `./install.sh --sandbox-profile`
(add `--prefix` if you used one). The profile's first lines give the two
commands that remove it. An install folder with spaces or unusual characters
cannot be named safely in a profile and is refused; use a simpler prefix.

If user namespaces are switched off entirely (`kernel.unprivileged_userns_clone`
or `user.max_user_namespaces` is 0), a profile does not help; an administrator
has to turn them on.

This was checked with simulated kernel settings, and the profile compiles with
Ubuntu 24.04's AppArmor parser. It has not been run on an Ubuntu machine.

Models and the inference engine are supplied separately. Either connect an
already-running local OpenAI-compatible server, or select a GGUF model and an
intact compatible llama-server runtime directory, including its libraries.
No model or inference runtime is automatically downloaded. Available memory, model
size and context settings affect whether inference fits on a customer's computer.
Keep third-party runtime and model license files with those downloads.

Companion remains an optional Home Screen web application connected to the
customer's computer. The desktop application works independently of phone pairing.
Phone access requires the configured private connection and an awake computer.

## Build another archive

With the renderer already built, run from the source checkout:

```sh
npm run build
python3 scripts/package.py --runtime-zip /path/to/electron-v44.7.0-linux-x64.zip --out release
```

The engine is the Swift program `black-team`. The packager copies it from
`macos/.build/engine/black-team` by default, or from `--engine <path>`, and fails
with a message if it is missing or needs system libraries. Build it first with
`scripts/build-engine.sh`, which makes a fully static program (Swift's Static Linux
SDK) so the package does not depend on the C library of the computer that built it.

The packager uses Python's standard library and an explicit application allowlist:
`main.cjs`, `preload.cjs`, `engine-client.cjs`, the engine as `bin/black-team`,
`scripts/agent-runner.py` with the companion plugin it uses, built `dist`, a minimal
`package.json` and required third-party notices. It does not include the source checkout's
`node_modules`, home directories, models, chats, keys or existing customer state.
It rejects symlinks in app assets, source maps and unsafe runtime ZIP paths.
The payload includes a file-hash manifest; the outer archive has a SHA-256 sidecar.
No downloads or global package installations happen during packaging.

Run the installer regression suite with:

```sh
python3 -m unittest discover -s tests -p 'install*.py' -v
```

Tests use fake runtimes in temporary prefixes and do not change the live install.
Fresh-machine launch, real model inference and phone pairing must also be verified
on the intended customer environment before a public release.

## Agent and external harness dependencies

The archive includes the Black Team Hermes host and Companion tools plugin.
It does not include Hermes itself, Python, model weights, llama.cpp, browser/desktop
drivers, or other harnesses. Configure your installed dependencies in Settings.
Existing local server connections do not require a GGUF/runtime selection.
See [MODELS.md](MODELS.md) and [HARNESSES.md](HARNESSES.md).

## Instant Cluster on Linux

In the installed Linux desktop, open **Models → Instant Cluster**. On the Mac that hosts the model, open **Models → Instant Cluster → Pool Devices (Host) → Introduce Device**. Select that Mac on Linux and enter its six-digit code. If the Dell already has a saved SSH alias for the Mac, use it to protect enrollment end to end. Direct enrollment uses the same trusted-LAN pairing as the Mac guest. Both machines must be on the same private LAN for discovery. When the SSH host resolves to Tailscale, the service advertises its private Tailscale address so it can work through a LAN firewall.

Start lending on Linux, then select the Dell in the Mac host’s device list. Review the host’s model and memory plan before locking in. Black Team supervises the Linux worker with a per-user systemd service. The worker uses four CPU threads and offers 4 GiB of system RAM. The service has a 4.5 GiB hard limit, including overhead. The guest stops under sustained memory pressure and retries through systemd. Start lending also enables the guest at login. Stop lending releases the worker and disables startup.

The Dell build bundles the verified llama.cpp b12977 CPU RPC binary and the matching Linux x86-64 Haswell libraries. A build without the bundled worker also looks under the user data directory in `black-team-cluster/runtimes/b12977/`. Avahi provides LAN discovery. Lending requires a standalone `node` executable on the desktop’s `PATH` with ChaCha20-Poly1305 support. Raw RPC listens on loopback. Only the paired host can use the encrypted transport. The Dell’s dedicated GPU memory is separate. A guest listed as ready has advertised its budget. The host must select it and load a model before it does inference.
