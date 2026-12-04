{
  runCommand,
  file,
  glibc,
  theia-ide,
}:

runCommand "theia-ide-smoke-${theia-ide.version}"
  {
    nativeBuildInputs = [
      file
      glibc.bin
    ];
  }
  ''
    app=${theia-ide}/share/theia-ide

    echo "checking for unresolved shared libraries"
    missing=0
    while IFS= read -r -d "" f; do
      if file -b "$f" | grep -q '^ELF.*dynamically linked'; then
        if ldd "$f" 2>&1 | grep -q 'not found'; then
          echo "unresolved libraries in $f:"
          ldd "$f" | grep 'not found'
          missing=1
        fi
      fi
    done < <(find -L $app -type f -print0)
    [ "$missing" = 0 ]

    export HOME=$TMPDIR

    echo "loading the Electron runtime and every native Node module"
    modules=()
    while IFS= read -r -d "" f; do
      if file -b "$f" | grep -q '^ELF 64-bit.*x86-64'; then
        modules+=("$f")
      fi
    done < <(find $app/resources/app.asar.unpacked -name '*.node' -print0)
    [ "''${#modules[@]}" -gt 0 ]
    # Only linking errors are failures. Some optional modules (sshcrypto,
    # cpufeatures) are built for a different Node ABI upstream and are expected
    # to be rejected; their callers fall back to JavaScript implementations.
    ELECTRON_RUN_AS_NODE=1 $app/theia-ide-electron-app.bin -e '
      console.log(`electron ''${process.versions.electron}, node ''${process.versions.node}`);
      let failed = false;
      for (const f of process.argv.slice(1)) {
        try {
          process.dlopen({ exports: {} }, f);
          console.log(`loaded ''${f}`);
        } catch (e) {
          const linking = /cannot open shared object|GLIBC_|not found \(required by/.test(e.message);
          failed ||= linking;
          console.log(`''${linking ? "FAILED" : "ignored"} ''${f}: ''${e.message.split("\n")[0]}`);
        }
      }
      process.exit(failed ? 1 : 0);
    ' "''${modules[@]}"

    echo "checking ripgrep replacement"
    $app/resources/app.asar.unpacked/lib/backend/native/rg --version

    echo "checking bundled JREs"
    for java in $app/resources/app/plugins/*/extension/jre/*/bin/java; do
      if [ -x "$java" ]; then
        "$java" -version
      fi
    done

    echo "checking that the auto-update feed and AppImage plumbing are gone"
    for f in AppRun chrome-sandbox resources/app-update.yml theia-ide-electron-app usr; do
      if [ -e "$app/$f" ]; then
        echo "unexpected file: $f"
        exit 1
      fi
    done

    echo "checking the wrapper"
    grep -q -- '--unset APPIMAGE\|unset APPIMAGE' ${theia-ide}/bin/theia-ide

    touch $out
  ''
