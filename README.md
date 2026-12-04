# Eclipse Theia IDE for Nix

A Nix flake that packages the [Eclipse Theia IDE](https://theia-ide.org)
([source](https://github.com/eclipse-theia/theia-ide)) from the official
prebuilt Linux binaries.

- `packages.x86_64-linux.default` is the latest release. Every release since
  1.47 that is still on download.eclipse.org is pinned in
  [`versions.json`](versions.json) and can be installed too.
- The AppImage is extracted and patched (`autoPatchelfHook`), not run in an
  FHS sandbox. Nothing depends on `/usr`, `/opt` or other FHS paths, and the
  built-in self-updater is disabled. See
  [`docs/impurity-audit.md`](docs/impurity-audit.md) for what was checked.
- A daily GitHub Action finds new releases and opens a pull request that
  updates `versions.json`.

In the examples below, replace `<owner>` with the GitHub account or
organization that hosts this repository.

## Usage

### Run or install from the command line

```sh
# Run the latest version
nix run github:<owner>/eclipse-theia-flake

# Run a specific version (dots become underscores)
nix run github:<owner>/eclipse-theia-flake#theia-ide_1_72_300

# Install into your user profile (`nix profile install` on older Nix versions)
nix profile add github:<owner>/eclipse-theia-flake
```

List the available versions:

```sh
nix eval --json github:<owner>/eclipse-theia-flake#legacyPackages.x86_64-linux.theiaIdeVersions \
  --apply builtins.attrNames
```

### As a flake input

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    theia = {
      url = "github:<owner>/eclipse-theia-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
}
```

Then pick a package:

```nix
# Latest version
theia.packages.x86_64-linux.default

# A specific version, by its exact version string
theia.legacyPackages.x86_64-linux.theiaIdeVersions."1.72.300"

# The same version as a regular package attribute
theia.packages.x86_64-linux.theia-ide_1_72_300
```

### NixOS

With the overlay, `pkgs.theia-ide` is the latest version and
`pkgs.theiaIdeVersions."<version>"` holds every pinned version:

```nix
{
  outputs =
    { nixpkgs, theia, ... }:
    {
      nixosConfigurations.my-host = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          ./configuration.nix
          (
            { pkgs, ... }:
            {
              nixpkgs.overlays = [ theia.overlays.default ];
              environment.systemPackages = [
                pkgs.theia-ide
                # pkgs.theiaIdeVersions."1.72.300"
              ];
            }
          )
        ];
      };
    };
}
```

Without the overlay:

```nix
environment.systemPackages = [ theia.packages.x86_64-linux.default ];
```

With Home Manager, use `home.packages` in the same way.

### Versions that are not pinned yet

`lib.mkTheiaIde` builds any release from its URL and hash, so you don't have to
wait for the update action:

```nix
theia.lib.mkTheiaIde {
  inherit pkgs;
  version = "1.78.0";
  url = "https://download.eclipse.org/theia/ide/1.78.0/linux/TheiaIDE.AppImage";
  hash = "sha512-…";
}
```

Get the hash in one of these ways:

```sh
# Download the AppImage and hash it
nix store prefetch-file --hash-type sha512 \
  https://download.eclipse.org/theia/ide/1.78.0/linux/TheiaIDE.AppImage

# Or read it from the update manifest that is published with every release
curl -fsSL https://download.eclipse.org/theia/ide/1.78.0/linux/latest-linux.yml \
  | grep -m1 'sha512:' | awk '{ print "sha512-" $2 }'
```

### Wayland

The Electron versions of recent releases (Electron 38 and later) use Wayland
on their own when `XDG_SESSION_TYPE=wayland`. As with the nixpkgs Electron
apps, setting `NIXOS_OZONE_WL=1` (with `WAYLAND_DISPLAY` set) adds
`--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations --enable-wayland-ime=true`.
Older pinned versions need `NIXOS_OZONE_WL=1` to run natively on Wayland;
otherwise they use XWayland.

## How versions are updated

[`scripts/update-versions.py`](scripts/update-versions.py) (Python standard
library only) updates `versions.json`:

1. Releases are discovered from the directory listing of
   <https://download.eclipse.org/theia/ide/>. The theia-ide GitHub releases
   are not used, because they are not published per version. The moving
   `latest/` alias is never pinned. `archive.eclipse.org` is tried as a
   fallback listing and mirror. Releases older than `MIN_VERSION` (1.47.0) are
   skipped.
2. Only versions that are not in `versions.json` yet are resolved. Their
   `sha512` comes from the electron-builder manifest (`latest-linux.yml`) next
   to the AppImage, so nothing has to be downloaded. If the manifest is
   missing, the AppImage is downloaded with `nix store prefetch-file`.
3. `latest` is set to the highest version (semver order), and the file is
   written sorted, newest first.

Options:

| Option | Effect |
| ------ | ------ |
| `--verify` | Download every pinned AppImage again and fail if a hash doesn't match (catches upstream re-uploads). Downloads ~400 MB per version. |
| `--summary-file FILE` | Write a Markdown summary of the added versions (used as the PR body). |
| `--file FILE` | Path to `versions.json` (default: `./versions.json`). |

Run it from the repository root with `nix run .#update-versions`. `nix` must
be on `PATH` for the download fallback and for `--verify`.

The [`update-versions`](.github/workflows/update-versions.yml) workflow runs
daily at 04:00 UTC and on demand (with an optional `verify` input). When
`versions.json` changes, it runs `nix flake check`, which builds the new
latest version and runs the smoke test. Only then does it open or update a
pull request from the `auto/update-versions` branch.

Repository setup:

- Enable *Settings → Actions → General → Allow GitHub Actions to create and
  approve pull requests*.
- Pull requests opened with the default `GITHUB_TOKEN` don't trigger other
  workflows, so [`ci.yml`](.github/workflows/ci.yml) doesn't run on them. The
  update workflow has already run `nix flake check`. To get CI on those PRs as
  well, give `peter-evans/create-pull-request` a PAT or GitHub App token.

[`ci.yml`](.github/workflows/ci.yml) checks formatting, runs
`nix flake check` and builds the latest version on every push to `main` and on
every pull request. Once a week (and on demand), it also builds every pinned
version, to catch nixpkgs changes that break older releases.

## Supported systems

Only `x86_64-linux`, because upstream publishes Linux binaries only for
x86_64. Upstream also publishes macOS builds (`.dmg`). Supporting them would
need:

- a new entry in `systems` in `flake.nix`,
- a new entry in `SOURCES` in `scripts/update-versions.py` (`versions.json` is
  already keyed by system),
- a macOS builder, because `pkgs/theia-ide/package.nix` is Linux specific.

## How the package works

[`pkgs/theia-ide/package.nix`](pkgs/theia-ide/package.nix):

- extracts the AppImage with `appimageTools.extract` and patches every ELF
  object, including the native Node modules and the JRE bundled with the Java
  extension, with `autoPatchelfHook`,
- removes the AppImage launcher scripts, the setuid `chrome-sandbox`, the
  electron-updater feed (`app-update.yml`) and the compatibility libraries
  bundled for old distributions,
- replaces the bundled ripgrep with nixpkgs `ripgrep`,
- creates the `theia-ide` wrapper. It unsets `APPIMAGE`/`APPDIR` (which
  disables the self-updater), appends nixpkgs `git` and `xdg-utils` to `PATH`
  (so your own `git` still wins), sets up GTK/GSettings, adds `--no-sandbox`
  only when user namespaces are unavailable, and adds the Wayland flags,
- installs a desktop entry and an icon.

`checks.x86_64-linux.smoke` runs `ldd` on every ELF object, loads every native
Node module with Electron's Node, runs the nixpkgs `rg` and the bundled
`java`, and checks the wrapper.

## Known limitations

- **Sandbox.** The setuid `chrome-sandbox` helper can't work from the Nix
  store, so Chromium uses its user-namespace sandbox. If unprivileged user
  namespaces are disabled (by sysctl or AppArmor), the wrapper falls back to
  `--no-sandbox`, as the upstream AppImage does. Upstream's own launcher
  always passes `--no-sandbox`. One renderer process always runs unsandboxed,
  because of the app's own settings.
- **No self-update.** Updates come from this flake: update the flake input
  (`nix flake update theia`), or upgrade a profile installation with
  `nix profile upgrade`.
- **Extensions with native binaries.** Bundled extensions are patched.
  Extensions that you install later from Open VSX, and tools that they
  download at runtime, are not. If such a binary fails to start on NixOS,
  enable [nix-ld](https://github.com/nix-community/nix-ld)
  (`programs.nix-ld.enable = true;`).
- **GPU acceleration outside NixOS.** `libGL` looks for drivers in
  `/run/opengl-driver`, which only NixOS provides. On other distributions the
  IDE falls back to software rendering. Use
  [nixGL](https://github.com/nix-community/nixGL) if you need the GPU.
- **"Save as administrator"** looks for `/usr/bin/pkexec` and fails on NixOS
  (pkexec is in `/run/wrappers/bin`). Nothing else is affected.
- **SSH crypto addons.** The `sshcrypto.node` and `cpufeatures.node` addons
  don't load (wrong Node ABI). The upstream AppImage has the same problem.
  `ssh2` uses its JavaScript implementation instead.
- **Network activity** is upstream behaviour and unchanged: at startup the IDE
  contacts `ai.open-vsx.org` (Theia AI), and Chromium downloads its
  spell-check dictionary.

## Development

```sh
nix build                       # latest version, result/bin/theia-ide
nix build .#theia-ide_1_72_300  # a pinned version
nix flake check                 # build + smoke test
nix fmt                         # format the Nix files (nixfmt)
nix run .#update-versions       # refresh versions.json
```

Repository layout:

```
flake.nix                    outputs: packages, legacyPackages, lib, overlays, apps, checks, formatter
versions.json                generated: latest version + version -> system -> { url, hash }
pkgs/theia-ide/package.nix   builder for one version
checks/smoke.nix             smoke test
scripts/update-versions.py   updates versions.json
docs/impurity-audit.md       audit of the upstream binaries
.github/workflows/           update-versions.yml, ci.yml
```
