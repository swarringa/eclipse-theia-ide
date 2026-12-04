# Impurity audit of the Theia IDE Linux binaries

This document records what the official Theia IDE AppImage expects from the
host system and how `pkgs/theia-ide/package.nix` deals with each finding.

Audited releases:

| Version  | Electron | Node    | Bundled plugins | Bundled JRE (redhat.java) |
| -------- | -------- | ------- | --------------- | ------------------------- |
| 1.77.0   | 44.9.1   | 24.22.0 | 97              | Temurin 25.0.5            |
| 1.72.300 | 39.8.7   | 22.22.1 | 97              | Temurin 21.0.11           |

Method:

- The AppImages were extracted, and every file was classified with `file`.
  `patchelf --print-needed` / `--print-rpath` was run on every ELF object.
- `resources/app.asar` was unpacked. Its webpacked JavaScript and the bundled
  plugins were searched for absolute paths (`/usr`, `/opt`, `/bin`, `/sbin`,
  `/etc`, `/lib`, `/snap`), `APPIMAGE` and `electron-updater`.
- The packaged result was started with a throwaway `$HOME` under Xvfb (X11),
  under a headless Weston (Wayland, `NIXOS_OZONE_WL=1`), and inside
  `bwrap --disable-userns` (no user namespaces). Process arguments, the
  plugin host environment, files written to `$HOME`, and outbound connections
  were inspected. DevTools was used to confirm that the workbench rendered.

## Release and download layout

| Finding | Consequence |
| ------- | ----------- |
| The GitHub releases of `eclipse-theia/theia-ide` are not per version. There are only a few rolling releases (`next`, `pre-release`, `review-preview`, `v0.0.1`). Tags are inconsistent: some have a `v` prefix, some don't, and some have no binaries (e.g. `v1.47.0`). | Versions are discovered from the directory listing of `https://download.eclipse.org/theia/ide/` instead. The listing has entries like `/theia/ide/1.77.0/` plus the moving `latest/` alias, which is ignored. |
| Binaries: `https://download.eclipse.org/theia/ide/<version>/linux/TheiaIDE.AppImage`. Every release from 1.44.0 on uses this name. Older "Theia Blueprint" builds aren't listed anymore. | URL template in `scripts/update-versions.py`. `MIN_VERSION` is 1.47.0. The oldest pinned release is 1.47.100. |
| Each release directory contains `latest-linux.yml` (electron-builder update manifest). It has the base64 `sha512` of the AppImage. This was checked against the real file for 1.77.0 and 1.72.300. | `versions.json` stores `sha512-…` SRI hashes taken from the manifest, so no download is needed to add a version. `--verify` downloads everything again and compares. If the manifest is missing, the fallback is `nix store prefetch-file`. |
| `https://archive.eclipse.org/theia/ide/` currently returns 404. | It is still tried as a fallback listing and mirror. A 404 is ignored silently. |

## AppImage layout (1.77.0)

```
AppRun                           AppImage entry point (sandbox heuristic, see below)
theia-ide-electron-app           bash launcher, always adds --no-sandbox
theia-ide-electron-app.bin       Electron main binary
theia-ide-electron-app.desktop   Exec=AppRun --no-sandbox %U
chrome-sandbox                   setuid sandbox helper
chrome_crashpad_handler
libffmpeg.so libvulkan.so.1 libvk_swiftshader.so   (1.72.300 also libEGL.so libGLESv2.so)
usr/lib/                         libXss, libXtst, libnotify, libappindicator, libindicator, libgconf-2
usr/share/icons/hicolor/512x512/apps/theia-ide-electron-app.png
resources/app.asar               webpacked frontend/backend/electron-main bundles
resources/app.asar.unpacked/lib/ native modules + ripgrep
resources/app/plugins/           97 bundled VS Code extensions
resources/app-update.yml         electron-updater feed
resources/default_app.asar       Electron default app (unused)
```

## ELF objects

| Object | Needs | Handling |
| ------ | ----- | -------- |
| `theia-ide-electron-app.bin` | alsa, atk, atk-bridge, atspi, cairo, cups, dbus, expat, gbm, gio/glib/gobject, gtk3, nspr, nss/nssutil/smime, pango, udev, X11, xcb, Xcomposite, Xdamage, Xext, Xfixes, xkbcommon, Xrandr. RPATH `$ORIGIN`. | **Patched** by `autoPatchelfHook` with these libraries in `buildInputs`. Libraries that are `dlopen()`ed (libudev, libGL/libEGL, libsecret, libwayland-client) are added through `runtimeDependencies`. |
| `chrome_crashpad_handler`, `libffmpeg.so`, `libvulkan.so.1`, `libvk_swiftshader.so`, `libEGL.so`, `libGLESv2.so` | glibc, libstdc++, X11/xcb | **Patched** (autoPatchelf). The bundled copies are kept because they are Electron-version specific. |
| `chrome-sandbox` | must be setuid root | **Removed**. A store path can't be setuid. See [Sandbox](#sandbox). |
| `usr/lib/*.so` | AppImage compatibility libraries for old distributions | **Removed**. No binary in the AppImage lists them as `NEEDED`. |
| `…/native/pty.node` (`lib/prebuilds/linux-x64`), `drivelist.node`, `watcher.node` | libstdc++, libgcc_s | **Patched**. They load in the smoke test. |
| `…/native/keytar.node` | libsecret, glib | **Patched**. It loads in the smoke test. |
| `…/native/keymapping.node` | libX11, libxkbfile | **Patched**. It loads in the smoke test. |
| `…/native/sshcrypto.node`, `…/native/cpufeatures.node` | libstdc++ | **Patched**. They link fine, but Electron's Node rejects them ("did not self-register" / wrong Node ABI). The unmodified upstream AppImage behaves the same way. Both are optional for `ssh2`, which falls back to its JavaScript implementation. **Ignored**, and the smoke test accepts this specific failure. |
| `…/native/rg` (static ripgrep) | none | **Replaced** by a symlink to nixpkgs `ripgrep`. The bundle resolves it as `__dirname/native/rg` with `app.asar` → `app.asar.unpacked`. |
| `plugins/redhat.java/extension/jre/<ver>-linux-x86_64/**` | alsa, libX11, libXext, libXi, libXrender, libXtst. Its own libjvm/libjava/libfreetype through `$ORIGIN`. | **Patched**. The smoke test runs `java -version`. |
| Anything else in `resources/app/plugins` | No other Linux ELF objects | — |

Shell scripts with `#!/bin/sh` or `#!/usr/bin/env bash` interpreter lines in
plugins (git askpass/editor helpers, `mvnw`, Gradle and Java debug helpers)
are **patched** by `patchShebangs` during fixup.

## Hardcoded absolute paths in JavaScript

`app.asar` is a single archive of webpacked bundles. None of the paths below
need source patching, so no `substituteInPlace` is applied. Any future patch
would have to unpack and repack the archive.

| Path | Where / purpose | Effect on NixOS | Handling |
| ---- | --------------- | --------------- | -------- |
| `/usr/bin/git` | `vscode.git` uses it only for the macOS Xcode-stub check. Git is otherwise found on `PATH`. | none | **Wrapped**: nixpkgs `git` is appended to `PATH`, so a user's git still wins. |
| `xdg-open` (no absolute path) | Electron `shell.openExternal`, "Open in browser" | needs `xdg-open` on `PATH` | **Wrapped**: `xdg-utils` is appended to `PATH`. |
| `/bin/bash`, `/bin/sh`, `/bin/zsh` | Terminal default-shell fallbacks | `$SHELL` is used first, and `/bin/sh` exists on NixOS | Ignored |
| `/usr/bin/ldd` | `detect-libc` | Falls back to `process.report` | Ignored |
| `/etc/vscode/policy.json` | Optional enterprise policy file | Absent means no policy | Ignored |
| `/usr/bin/pkexec`, `/usr/bin/kdesudo`, `/usr/bin/unzip`, `/bin/rm` | `sudo-prompt`, used for "save as administrator" | That elevated save fails with an error (pkexec lives in `/run/wrappers/bin`). Nothing else is affected. | Ignored (documented limitation) |
| `/usr/local/bin/<scheme>` (written through pkexec) | Theia launcher extension installs a CLI shim | Only runs when `APPIMAGE` is set | Inert, because `APPIMAGE` is unset |
| `/usr/local/share:/usr/share`, `/etc/xdg` | XDG base-dir defaults | Used only if `XDG_DATA_DIRS`/`XDG_CONFIG_DIRS` are unset. The wrapper sets `XDG_DATA_DIRS`. | Ignored |
| `/etc/ssl/certs/*` | CA bundle lookup | These exist on NixOS | Ignored |
| `/etc/debian_version` | Choice of external terminal | Not Debian, so it uses the generic path | Ignored |
| `/opt/google/chrome*` | JS debugger browser discovery (also searches `PATH`) | none | Ignored |
| `/sbin/ifconfig`, `/usr/bin/open`, `/usr/bin/security`, `/usr/bin/defaults` | macOS-only branches | Unreachable on Linux | Ignored |
| `/usr/bin`, `/usr/bin/node` (frontend bundle) | Browser `process` polyfill | Not executed | Ignored |
| `/opt/TheiaIDE` | — | Not referenced anywhere | — |

## Auto-update

The `theia-ide-updater-ext` extension runs in the Electron main process. It
uses electron-updater's `AppImageUpdater`, and its feed comes from
`resources/app-update.yml` (generic provider,
`https://download.eclipse.org/theia/ide/latest/linux`). Preferences:
`updates.checkForUpdates` (default `true`), `updates.checkInterval`,
`updates.channel`.

`AppImageUpdater.isUpdaterActive()` returns `false` when `APPIMAGE` is unset,
and `checkForUpdates()` then returns before it touches the network.

Handling:
- The wrapper sets `--unset APPIMAGE --unset APPDIR --set ELECTRON_IS_DEV 0`.
  This matters in practice. When `theia-ide` is started from a terminal inside
  an AppImage Theia, `APPIMAGE` is inherited. Without the unset,
  electron-updater would try to replace *that* AppImage. This happened in the
  test environment: `APPIMAGE` pointed to `~/Applications/theia-ide/TheiaIDE.AppImage`,
  and the packaged plugin host did not see it.
- `resources/app-update.yml` is removed, so there is no feed even if the
  updater were activated.
- Verified: during startup no process connected to `download.eclipse.org`.

## Runtime-writable paths

| Path | Content |
| ---- | ------- |
| `~/.theia-ide/` | user settings, `plugins/`, `deployedPlugins/` (extensions installed from Open VSX), localization cache |
| `~/.config/Theia IDE/` | Electron user data: caches, local storage, logs, spell-check dictionaries |

Nothing is written below the installation directory. Bundled plugins are
deployed straight from the read-only `resources/app/plugins`.

## Sandbox

- Upstream: the launcher script and the `.desktop` file **always** pass
  `--no-sandbox`. AppRun (from 1.77) also adds it when `unshare -Ur true`
  fails. 1.72.300's AppRun has no such check.
- `chrome-sandbox` is removed, so Chromium uses its user-namespace sandbox.
- The wrapper runs the same probe (`unshare -Ur true`, from util-linux) and
  adds `--no-sandbox` **only** when unprivileged user namespaces are
  unavailable. This is stricter than upstream.
- Verified:
  - With user namespaces, the main process has no `--no-sandbox` and the
    zygote processes are sandboxed.
  - Under `bwrap --disable-userns`, the probe fails, `--no-sandbox` is added,
    and the workbench loads.
  - Independently of the wrapper, one renderer always runs with
    `--no-sandbox --no-zygote` because of the app's own `webPreferences`
    (upstream).

## Other observations (upstream behaviour, unchanged)

- At startup the backend contacts `ai.open-vsx.org` (Theia AI features).
  Chromium downloads its spell-check dictionary from Google servers.
- GPU: `libGL` (libglvnd) loads drivers from `/run/opengl-driver`, which
  NixOS provides through `hardware.graphics`. On other distributions this path
  doesn't exist, so Chromium logs `MESA-LOADER: failed to open dri` and falls
  back to software rendering. Use nixGL there if GPU acceleration is needed.
- Electron ≥ 38 picks Wayland by itself when `XDG_SESSION_TYPE=wayland`.
  `NIXOS_OZONE_WL=1` (with `WAYLAND_DISPLAY` set) also adds
  `--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations --enable-wayland-ime=true`.

## Verification summary

| Check | Result |
| ----- | ------ |
| `nix build .#default` (1.77.0), `nix build .#theia-ide_1_72_300` | builds; `auto-patchelf: 0 dependencies could not be satisfied` |
| `checks.x86_64-linux.smoke`: `ldd` on every ELF, Electron-as-Node `dlopen` of every native module, nixpkgs `rg --version`, bundled `java -version`, removed files absent, wrapper unsets `APPIMAGE` | passes |
| `nix flake check` | passes |
| X11 (Xvfb) start | workbench rendered (`Welcome - <workspace> - Theia IDE`) |
| Wayland (headless Weston, `NIXOS_OZONE_WL=1`) start | child processes use `--ozone-platform=wayland`; workbench rendered |
| Plugin host environment | no `APPIMAGE`/`APPDIR`, `ELECTRON_IS_DEV=0`, nixpkgs git and xdg-utils at the end of `PATH` |
| No user namespaces (`bwrap --disable-userns`) | `--no-sandbox` added automatically; workbench rendered |
