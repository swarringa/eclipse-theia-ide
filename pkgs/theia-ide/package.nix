{
  lib,
  stdenv,
  fetchurl,
  appimageTools,
  autoPatchelfHook,
  makeWrapper,
  copyDesktopItems,
  makeDesktopItem,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-atk,
  cairo,
  cups,
  dbus,
  expat,
  glib,
  gsettings-desktop-schemas,
  gtk3,
  libdrm,
  libgbm,
  libGL,
  libsecret,
  libxkbcommon,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxi,
  libxkbfile,
  libxrandr,
  libxrender,
  libxtst,
  nspr,
  nss,
  pango,
  systemd,
  wayland,
  git,
  ripgrep,
  util-linux,
  xdg-utils,
  version,
  url,
  hash,
}:

let
  pname = "theia-ide";
  exe = "theia-ide-electron-app.bin";

  src = appimageTools.extract {
    inherit pname version;
    src = fetchurl {
      name = "${pname}-${version}.AppImage";
      inherit url hash;
    };
  };
in
stdenv.mkDerivation {
  inherit pname version src;

  nativeBuildInputs = [
    autoPatchelfHook
    makeWrapper
    copyDesktopItems
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-atk
    cairo
    cups
    dbus
    expat
    glib
    gsettings-desktop-schemas
    gtk3
    libdrm
    libgbm
    libsecret
    libxkbcommon
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxi
    libxkbfile
    libxrandr
    libxrender
    libxtst
    nspr
    nss
    pango
    (lib.getLib systemd)
    (lib.getLib stdenv.cc.cc)
  ];

  # dlopen()ed at runtime by Electron/Chromium and keytar.
  runtimeDependencies = [
    (lib.getLib systemd)
    libGL
    libsecret
    wayland
  ];

  dontConfigure = true;
  dontBuild = true;
  dontWrapGApps = true;

  installPhase = ''
    runHook preInstall

    appdir=$out/share/theia-ide
    mkdir -p $appdir $out/bin
    cp -r --no-preserve=ownership . $appdir
    chmod -R u+w $appdir

    # AppImage plumbing, the upstream launcher script that always forces
    # --no-sandbox, the setuid sandbox helper (cannot be setuid in the store),
    # the electron-updater feed and libraries bundled for old distributions.
    rm -rf \
      $appdir/AppRun \
      $appdir/.DirIcon \
      $appdir/theia-ide-electron-app \
      $appdir/theia-ide-electron-app.desktop \
      $appdir/theia-ide-electron-app.png \
      $appdir/chrome-sandbox \
      $appdir/resources/app-update.yml \
      $appdir/usr/lib

    install -Dm644 $appdir/usr/share/icons/hicolor/512x512/apps/theia-ide-electron-app.png \
      $out/share/icons/hicolor/512x512/apps/theia-ide.png
    rm -rf $appdir/usr

    ln -sf ${lib.getExe ripgrep} $appdir/resources/app.asar.unpacked/lib/backend/native/rg

    runHook postInstall
  '';

  # Wrapping happens after autoPatchelfHook ran in fixupPhase. A shell wrapper
  # is required for --run (wrapGAppsHook3 makes makeWrapper a binary wrapper).
  postFixup = ''
    makeShellWrapper $out/share/theia-ide/${exe} $out/bin/theia-ide \
      "''${gappsWrapperArgs[@]}" \
      --unset APPIMAGE \
      --unset APPDIR \
      --set ELECTRON_IS_DEV 0 \
      --suffix PATH : ${
        lib.makeBinPath [
          git
          xdg-utils
        ]
      } \
      --run 'unshare_flags=; ${lib.getExe' util-linux "unshare"} -Ur true 2>/dev/null || unshare_flags=--no-sandbox' \
      --add-flags '$unshare_flags' \
      --add-flags "\''${NIXOS_OZONE_WL:+\''${WAYLAND_DISPLAY:+--ozone-platform-hint=auto --enable-features=WaylandWindowDecorations --enable-wayland-ime=true}}"
  '';

  desktopItems = [
    (makeDesktopItem {
      name = "theia-ide";
      desktopName = "Theia IDE";
      comment = "Eclipse Theia IDE";
      genericName = "Integrated Development Environment";
      exec = "theia-ide %U";
      icon = "theia-ide";
      startupWMClass = "TheiaIDE";
      mimeTypes = [ "inode/directory" ];
      categories = [
        "Development"
        "IDE"
      ];
      startupNotify = true;
    })
  ];

  passthru = {
    inherit url;
  };

  meta = {
    description = "Eclipse Theia IDE, an extensible open-source IDE built on the Theia platform";
    homepage = "https://theia-ide.org";
    changelog = "https://github.com/eclipse-theia/theia-ide/releases";
    license = with lib.licenses; [
      mit
      epl20
    ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = "theia-ide";
  };
}
