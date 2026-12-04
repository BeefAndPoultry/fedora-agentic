# AGENTS.md — Llamora

Guidance for contributors and AI agents working in this repository. It describes
what this project is, how images are built, and how to customize them. The
authoritative source of truth is the code in this repo — if you spot drift
between this file and the actual files here, trust the **code** and update this
file.

## What this project is

This repository builds a **mutable (traditional `dnf`-based) Fedora distro**
with an agentic layer on top. The stack, from bottom to top, is:

1. A KIWI NG-built Fedora base image (KDE Plasma desktop, slimmed live ISO).
2. [llama.cpp](https://github.com/ggml-org/llama.cpp) running as a **systemd
   service** (`llama-server`) exposing an HTTP inference API on `127.0.0.1:9931`.
3. [pi-agent](https://github.com/earendil-works/pi-coding-agent) as the interface
   to `llama.cpp`.
4. A **custom KDE Plasma widget** (ksystemstats plugin) as the GUI for the
   local inference stack.

The base is a normal, fully-updatable Fedora image: it ships standard
`/etc/yum.repos.d/` files pointing at Fedora's official mirrors, so after
installation users run `sudo dnf upgrade` and receive updates straight from
Fedora's infrastructure — no custom update server is hosted.

**Important split:** the runtime half of the agentic stack (llama-server unit +
sysconfig, launcher, model-populate, pi-config-sync, API-key generator,
ksystemstats plugin, kwin-bridge, desktop shortcuts, snapper/zswap setup) does
**not** live in this repo. It is packaged by the companion
[`llamora-base`](https://github.com/BeefAndPoultry/llamora-base) RPM repo
(as of llamora-base 0.1.1; see its `AGENTS.md`). This repo only builds the
ISO and installs the **real llamora-base RPM from Copr** during the image
build, so the runtime pieces arrive via the normal `dnf` upgrade path.

## How ISOs are built

This repo follows the upstream
[fedora-kiwi-descriptions](https://forge.fedoraproject.org/releng/kiwi-descriptions)
layout and uses **KIWI NG** to build images. KIWI NG runs reliably inside
containers — it does **not** require hardware KVM or SELinux workarounds, which
is why Fedora's own Spin/Edition builds migrated to it (the older
`livemedia-creator` breaks frequently inside containers).

### Build environment

- ISOs are built and expected to run on the latest stable release of Fedora Linux.
- Install build dependencies:

  ```bash
  sudo dnf --assumeyes install kiwi kiwi-systemdeps distribution-gpg-keys git
  ```

- Build an image with the wrapper script (substitute `<image_type>` and
  `<image_profile>` from [`VARIANTS.md`](VARIANTS.md)):

  ```bash
  sudo ./kiwi-build \
      --kiwi-file=Llamora.kiwi \
      --image-type=<image_type> \
      --image-profile=<image_profile> \
      --image-release=0 \
      --output-dir=./outdir
  ```

- The agentic live ISO profile is **`Llamora-Live`**, defined in
  [`teams/agentic-kde.xml`](teams/agentic-kde.xml):

  ```bash
  sudo ./kiwi-build --kiwi-file=Llamora.kiwi --image-type=iso \
      --image-profile=Llamora-Live --image-release=0 --output-dir=./outdir
  ```

### CI / GitHub Actions

GitHub runners run Ubuntu, so the build launches a **privileged**
`fedora:latest` container (KIWI needs loop devices and must build the squashfs
filesystem). The workflow lives in `.github/workflows/build.yml`.

It also runs a lightweight **config integrity** job (`validate-config`, no
privileged container needed) before the ISO build:

```bash
sudo apt-get update && sudo apt-get install -y python3-yaml
python3 scripts/check_file_integrity.py
```

[`scripts/check_file_integrity.py`](scripts/check_file_integrity.py) walks the
repo and confirms every configuration file is well-formed — XML/KIWI
(`.xml`, `.kiwi`) with the standard library, YAML (`.yaml`, `.yml`, `.fmf`)
with PyYAML, and TOML (`.toml`) with `tomllib`. Folders whose contents are a
single, extension-agnostic format are validated against that format no matter
the file name: today only the `tmt/` folder, where every FMF definition is
YAML even when a file is named e.g. `tiny-disk.xml`. It exits non-zero on any
parse error, so a corrupted or half-edited config fails CI before a broken
ISO is ever built. The `build-iso` job declares `needs: validate-config`, so it
waits for that job and GitHub Actions skips it automatically if
`validate-config` fails.

The `build-iso` job then:

1. Builds the **dummy** `llamora-base` RPM from [`dummy.spec`](dummy.spec)
   (version `0.0.1`, no files, no scripts) with `rpmbuild -bb` and drops it at
   `root/llamora-base-dummy.rpm` so KIWI copies it into the image.
2. Runs `./kiwi-build` (see profile above).
3. Verifies the ISO is < 2 GB and fails the job if not.
4. Verifies required packages (e.g. `iwlwifi-mld-firmware`) are in the
   generated `*.packages` manifest.
5. Boots the ISO in QEMU (UEFI, serial console) and fails on `[FAILED]`
   systemd units or a boot that never reaches the graphical target.
6. Splits the ISO into ≤1.95 GB zip parts **only if** it exceeds 2 GB, and
   uploads everything to a GitHub Release via `softprops/action-gh-release@v3`.

Note on the release gate: the `if: github.event_name == 'push'` condition on the
"Upload to GitHub Releases" step is **commented out** in `build.yml`, so a
release is currently created for pull requests and pushes alike. Non-`main`
pushes and PR builds are marked `prerelease: true`. Re-enabling the gate means
uncommenting that line.

## Repository structure

```text
├── Llamora.kiwi            # Root image description; pulls in components + teams
├── config.sh              # Runs inside the image chroot after overlaying root/
├── kiwi-build             # Wrapper that calls `kiwi-ng` correctly
├── dummy.spec             # Dummy llamora-base RPM (0.0.1 placeholder) — see below
├── components/
│   ├── common.xml         # Upstream base/hardware profiles (BaseCommon, HardwareCommon)
│   └── agentic.xml        # Agentic live profiles (HardwareMinimal, LiveInstallMinimal,
│                          #   NetworkExtras, AgenticCommon, DesktopCommonMinimal) + ISO type
├── teams/
│   └── agentic-kde.xml    # Llamora-Live profile: KDE spin packages, trims, sensor stack
├── repositories/          # RPM repositories (mirrors, RPM Fusion, COPRs)
├── root/                  # Overlay directory; files copied verbatim into the image
│   ├── etc/fstab.script
│   ├── etc/hostname
│   ├── etc/anaconda/conf.d/99-agentic.conf    # Anaconda btrfs scheme + partitioning
│   ├── etc/dracut.conf.d/99-erofs.conf
│   ├── etc/skel/.config/kwinrulesrc           # Removed by the anaconda post-script
│   ├── etc/systemd/system/agentic-firstboot.service
│   ├── etc/xdg/PlasmaDiscoverUpdates          # Automatic/immediate updates system-wide
│   ├── etc/xdg/autostart/agentic-firstboot-ui.desktop
│   ├── usr/local/bin/agentic-firstboot-ui.sh  # zenity progress watcher
│   ├── usr/local/libexec/agentic-firstboot.sh # Installed-system first-boot worker
│   └── usr/share/anaconda/post-scripts/agentic.ks
├── scripts/               # Config integrity checker + KIWI format generators
├── tmt/                   # Upstream tmt plans (mostly inherited, not agentic-specific)
├── Makefile               # e.g. `make generate-zuul-config`
└── VARIANTS.md            # Supported image types/profiles
```

## The dummy → real llamora-base handoff

The image ships a **dummy** `llamora-base` RPM built from
[`dummy.spec`](dummy.spec) — version `0.0.1`, empty `%files`, no scripts. Its
only job is to occupy the package name so that the first `dnf upgrade` (which
runs during the anaconda post-install and/or the installed-system first boot)
replaces it with the **real** `llamora-base` from the Copr repo
`beefandpoultry/llamora-base`.

The wiring lives in [`config.sh`](config.sh) (tail of the script, which runs
inside the chroot):

```bash
dnf install -y dnf-plugins-core dnf5-plugins
# install dummy rpm for llamora-base
dnf install --nogpgcheck -y /llamora-base-dummy.rpm
rm -rf /llamora-base-dummy.rpm
dnf copr enable -y beefandpoultry/llamora-base
dnf clean all
```

It also installs the RPM Fusion release RPMs, appends
`%include /usr/share/anaconda/post-scripts/agentic.ks` to anaconda's
`interactive-defaults.ks` (so installed systems run the same post-install
upgrade), logs the 100 largest packages to `/var/log/largest-packages.txt`, and
enables `agentic-firstboot.service`.

Consequences for contributors:

- Anything the agentic layer needs at runtime (llama-server, pi config sync,
  plugins, scripts) belongs in the **llamora-base** repo, not here. Changes to
  the ISO alone should not touch those.
- If you need a different dummy version or extra placeholder packages, edit
  `dummy.spec` — but keep it empty and scriptless.
- The dummy RPM is version-pinned at `0.0.1`; the real RPM from Copr is always
  newer, which is what makes the upgrade replace it.

## Customizing an image

There are two main areas to customize, both committed via the PR workflow:

### 1. Package lists

Edit the package XML — [`teams/agentic-kde.xml`](teams/agentic-kde.xml) (the
`Llamora-Live` profile: KDE spin packages and the agentic trims) and, where
relevant, [`components/agentic.xml`](components/agentic.xml) (shared live-image
profiles) or `Llamora.kiwi`'s `<packages type="image">` block — to add or remove
RPM packages, group packages, and third-party repositories (RPM Fusion or
COPRs). To pull llama.cpp into the image:

```xml
<package name="llama-cpp"/>
```

For GPU-accelerated Vulkan builds, add a COPR repository instead of the default
CPU-focused package:

```xml
<repository type="rpm-md">https://copr.fedorainfracloud.org/coprs/sneed/llama-cpp-vulkan/repo/</repository>
```

Note: the heavy `Requires` of the real `llamora-base` RPM (GPU firmware,
wireless firmware, printing, media apps, `plasma-systemmonitor`, …) are pulled
in **at first upgrade**, not baked into the ISO. The ISO itself stays slim.

### 2. System configs and scripts

- Place custom files (dotfiles, `/etc` tweaks) under `root/`; KIWI copies them
  into the image verbatim before running `config.sh`.
- Add post-install shell commands to `config.sh`, which runs inside the image
  chroot after `root/` is overlaid.
- System-wide KDE defaults land in `/etc/xdg/` under `root/` because KDE reads
  that path as the base layer of its KConfig cascade before any user's
  `~/.config/`. [`root/etc/xdg/PlasmaDiscoverUpdates`](root/etc/xdg/PlasmaDiscoverUpdates)
  ships with automatic, immediate updates system-wide (issue #45):
  `UseUnattendedUpdates=true` and `UseOfflineUpdates=false`, so the Software
  Update KCM defaults to *Automatically* / *Immediately* instead of the
  manual/offline defaults. A user can still override it in
  `~/.config/PlasmaDiscoverUpdates`.
- [`root/etc/anaconda/conf.d/99-agentic.conf`](root/etc/anaconda/conf.d/99-agentic.conf)
  preselects the btrfs partitioning scheme (including a `/swap` subvolume used
  by llamora-base's zswap setup); `root/etc/fstab.script` and
  `root/etc/dracut.conf.d/99-erofs.conf` tune the live filesystem.

## The agentic stack in detail

The full runtime stack is documented in the **llamora-base** repo's
`AGENTS.md`. What lives in *this* repo is the ISO-side glue: the live ISO's
first-boot orchestration, the anaconda post-install, and the PlasmaDiscover
defaults.

### First boot on an installed system — `agentic-firstboot`

[`root/etc/systemd/system/agentic-firstboot.service`](root/etc/systemd/system/agentic-firstboot.service)
runs on installed systems only (`ConditionKernelCommandLine=!rd.live.image`),
as a oneshot that waits for `network-online.target` (and `RestartSec=5min` so a
failed run retries). It executes
[`root/usr/local/libexec/agentic-firstboot.sh`](root/usr/local/libexec/agentic-firstboot.sh),
which:

1. Waits for network connectivity, then runs `dnf upgrade` — this is where the
   dummy `llamora-base` is replaced by the **real** RPM from Copr, whose `%post`
   then performs the first-time setup (snapper, zswap, API key, llama-server
   enablement, pi config sync, desktop shortcuts — see llamora-base's
   `AGENTS.md`).
2. Writes progress atomically to `/run/agentic-firstboot-progress` via
   `set_progress <percent> "message"` (temp file + `chmod` + `mv`), with an
   `EXIT` trap removing the file so reboots never show a stale popup.
3. Drops a completion marker at `/var/lib/agentic/firstboot-complete`.

The same `agentic.ks` anaconda post-script (installed via the
`%include` appended in `config.sh`) performs the equivalent upgrade during the
installer's post-install phase.

### First-boot progress UI

While `agentic-firstboot.service` runs its (slow) first-boot setup, a progress
bar gives users live visibility. The root service and the user's graphical
session are decoupled through the atomic status file in `/run/`:

* **Producer** (`root/usr/local/libexec/agentic-firstboot.sh`): writes
  percentage (line 1) + message (line 2) to `/run/agentic-firstboot-progress`
  (`0644`) via temp-file + `chmod` + `mv`. It is called before each major setup
  stage (5→100).
* **Watcher** (`root/usr/local/bin/agentic-firstboot-ui.sh`, `0755`):
  on KDE login it exits immediately if the status file is absent (~2 ms
  overhead). Otherwise it opens a **zenity** progress window and polls the file
  every 0.5 s, updating bar and label. Closing the window breaks the loop
  cleanly without disturbing the producer.
* **Autostart** (`root/etc/xdg/autostart/agentic-firstboot-ui.desktop`,
  `0644`): launches the watcher, `OnlyShowIn=KDE;`.

Using `/run/` (not `/tmp/`) avoids systemd `PrivateTmp` isolation and survives
logouts, user switches and concurrent sessions, so logging out and back in
mid-setup re-attaches to the active progress.

### Where the llama-server pieces live (llamora-base)

For reference, the pieces contributors used to find in this repo now live in
the **llamora-base** repo and are installed by its RPM:

- `llama-server.service` + `/etc/sysconfig/llama-server` (host `127.0.0.1`,
  port **9931**, `LLAMA_PRESET=/var/lib/llama-cpp/models.ini`,
  `LLAMA_ARGS="--metrics --slots --models-max 1"`; `DynamicUser=yes`,
  `StateDirectory=llama-cpp`, `Nice=19`).
- `llama-cpp-launcher.sh` — refuses to start without a populated
  `models.ini`, adds `--api-key-file /etc/llama-cpp/apikey` when the key
  exists, and `exec`s `llama-server` on loopback.
- `llama-cpp-populate-models.py` — picks a model tier from detected RAM/VRAM
  (with `/etc/llamora/models-override.conf` overrides) and writes
  `/var/lib/llama-cpp/models.ini`; run as the service's `ExecStartPre`.
- `pi-config-sync.py` — writes `~/.pi/agent/{auth,models,settings}.json` from
  the apikey + sysconfig + models.ini; run as root via `ExecStartPre=+` and
  re-run per KDE login via the `pi-config-sync.desktop` autostart entry
  (`Exec=/usr/bin/python3 /usr/libexec/llamora/pi-config-sync.py`).
- `generate_key.py` — the API key generator, installed to
  `/usr/libexec/llamora/generate_key.py`; the key lands in
  `/etc/llama-cpp/apikey` (world-readable; the server binds loopback only).
- The `ksystemstats` native sensor plugin
  (`plugins/ksystemstats-llamacpp/`, built by llamora-base's spec via CMake
  into `/usr/lib64/qt6/plugins/ksystemstats/`) plus its
  `llama-monitor.page` skeleton.
- `kwin-bridge` (KWin/Script, issue #49) — installed to
  `/usr/share/kwin-scripts/kwin-bridge/` but **opt-in** via
  `install-kwin-bridge.sh`; never auto-enabled.

## Keeping the ISO under 2 GB

GitHub Releases caps uploads at 2 GB per file. A default Fedora KDE live ISO
exceeds this (≈2.5+ GB), so:

- The `Llamora-Live` profile trims heavy default apps from the KDE spin
  (see the `<ignore>`/package list in [`teams/agentic-kde.xml`](teams/agentic-kde.xml))
  and uses `generic-logos`.
- `config.sh` removes a large share of `/usr/share`, `/usr/bin` and friends in
  the chroot (see the long `find … -exec rm -rf` block), and `dnf clean all`
  strips metadata so it doesn't add 100+ MB to the squashfs.
- The CI **fails the build** if the ISO reaches 2 GB (`Verify ISO file size`
  step), and otherwise splits it into ≤1.95 GB zip parts only when needed
  (`Zip ISO into <2GB parts` step).
- Note: several apps stripped from the ISO (`dragon`, `elisa-player`,
  `hplip`, `gwenview`, `plasma-discover-offline-updates`, …) are pulled back in
  by the real `llamora-base` RPM's `Requires` at first upgrade — that is by
  design (ISO small, installed system complete), but be aware of the tension
  when changing either list.

## Contribution workflow

- All changes are made via the **PR workflow** — never by committing directly to
  `main` or a release branch.
- Keep each PR focused on a single concern.
- When adding or removing a Zuul CI plan, regenerate the config:

  ```bash
  make generate-zuul-config
  ```

- Before pushing, run the same integrity check CI uses:

  ```bash
  python3 scripts/check_file_integrity.py
  ```

## References

- KIWI NG documentation: https://osinside.github.io/kiwi/
- Upstream image descriptions: t2linux/fedora-kiwi-descriptions
- Fedora package for llama.cpp: packages.fedoraproject.org/pkgs/llama-cpp/
- Remix branding rules: Fedora Remix documentation
- llamora-base RPM repo (runtime stack): https://github.com/BeefAndPoultry/llamora-base