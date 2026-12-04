{
  description = "Eclipse Theia IDE, packaged from the official prebuilt binaries";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;

      versionsData = lib.importJSON ./versions.json;

      systems = [ "x86_64-linux" ];
      forAllSystems = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      mkTheiaIde =
        {
          pkgs,
          version,
          url,
          hash,
        }:
        pkgs.callPackage ./pkgs/theia-ide/package.nix { inherit version url hash; };

      theiaIdeVersionsFor =
        pkgs:
        let
          inherit (pkgs.stdenv.hostPlatform) system;
        in
        lib.mapAttrs (
          version: sources:
          mkTheiaIde {
            inherit pkgs version;
            inherit (sources.${system}) url hash;
          }
        ) (lib.filterAttrs (_: sources: sources ? ${system}) versionsData.versions);

      attrNameFor = version: "theia-ide_${lib.replaceStrings [ "." ] [ "_" ] version}";
    in
    {
      lib = { inherit mkTheiaIde; };

      overlays.default =
        final: _prev:
        let
          theiaIdeVersions = theiaIdeVersionsFor final;
        in
        {
          inherit theiaIdeVersions;
          theia-ide = theiaIdeVersions.${versionsData.latest};
        };

      packages = forAllSystems (
        pkgs:
        let
          theiaIdeVersions = theiaIdeVersionsFor pkgs;
          latest = theiaIdeVersions.${versionsData.latest};
        in
        {
          default = latest;
          theia-ide = latest;
        }
        // lib.mapAttrs' (version: lib.nameValuePair (attrNameFor version)) theiaIdeVersions
      );

      legacyPackages = forAllSystems (pkgs: {
        theiaIdeVersions = theiaIdeVersionsFor pkgs;
      });

      apps = forAllSystems (
        pkgs:
        let
          inherit (pkgs.stdenv.hostPlatform) system;
          updateVersions = pkgs.writeShellApplication {
            name = "update-versions";
            runtimeInputs = [ pkgs.python3 ];
            text = ''exec python3 ${./scripts/update-versions.py} "$@"'';
          };
        in
        {
          default = {
            type = "app";
            program = lib.getExe self.packages.${system}.default;
            meta.description = "Run the latest Eclipse Theia IDE";
          };
          update-versions = {
            type = "app";
            program = lib.getExe updateVersions;
            meta.description = "Refresh versions.json from the Theia IDE releases";
          };
        }
      );

      checks = forAllSystems (
        pkgs:
        let
          theia-ide = self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        in
        {
          inherit theia-ide;
          smoke = pkgs.callPackage ./checks/smoke.nix { inherit theia-ide; };
        }
      );

      formatter = forAllSystems (pkgs: pkgs.nixfmt-tree);
    };
}
