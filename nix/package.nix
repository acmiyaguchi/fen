# Reusable runtime; uses the caller's package set, not flake inputs.
# Linux builds are fully static (musl); macOS links libSystem dynamically and
# bundles the other dependencies as static archives.
{ pkgs
, version ? "v${pkgs.lib.fileContents ../VERSION}"
, versionInfo ? {
    inherit version;
    gitRev = "";
    gitShortRev = "";
    dirty = false;
    source = "nix";
    lastModified = "";
    buildSystem = pkgs.stdenv.buildPlatform.system;
  }
}:
let
  targetSystem = pkgs.stdenv.hostPlatform.system;
  supported = [ "x86_64-linux" "aarch64-linux" "armv7l-linux" "aarch64-darwin" "x86_64-darwin" ];
  artifacts = import ./artifacts.nix ({
    inherit pkgs version versionInfo targetSystem;
    targetPkgs = if pkgs.stdenv.hostPlatform.isDarwin then pkgs else pkgs.pkgsStatic;
  } // import ./lib.nix { inherit (pkgs) lib; });
in
assert pkgs.lib.assertMsg (builtins.elem targetSystem supported)
  "fen supports x86_64-linux, aarch64-linux, armv7l-linux, aarch64-darwin, and x86_64-darwin only";
artifacts.fenBinary
