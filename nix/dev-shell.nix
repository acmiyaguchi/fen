{ targetPkgs, lua, devLuaPackages, testRocks, apalache, lemmaMachines }:

let
  linuxOnly = targetPkgs.lib.optionals targetPkgs.stdenv.isLinux;
in
targetPkgs.mkShell {
  packages = [
    lua
    targetPkgs.curl
    targetPkgs.curl.dev
    targetPkgs.lua54Packages.fennel
    targetPkgs.stylua
    targetPkgs.graphviz
    targetPkgs.gnumake
    # Quint design models under spec/ (make check-spec): quint, and Apalache
    # for `quint verify` (bounded model checking; the default in check-spec).
    targetPkgs.quint
    apalache
  ] ++ linuxOnly [
    # macOS uses the stdenv clang; scripts/build/natives.fnl picks the bundle link flags.
    targetPkgs.gcc
    targetPkgs.libxcrypt
    targetPkgs.xdot
    # Hero demo tooling (issue #141): termtosvg records a real session to
    # asciicast-v2 and renders it to an animated SVG; asciinema-agg (agg) renders
    # it to a GIF for the README, quantized by gifsicle. Used only by the opt-in
    # scripts/docs/record-hero-cast.sh helper.
    targetPkgs.termtosvg
    targetPkgs.asciinema-agg
    targetPkgs.gifsicle
  ] ++ devLuaPackages ++ testRocks;
  shellHook = ''
    # Lua headers for compiling vendored native modules.
    export LUA_INCDIR=${lua}/include
    export CURL_INCDIR=${targetPkgs.curl.dev}/include
    export CURL_LIBDIR=${targetPkgs.curl.out}/lib
    # Compiler and checker for the machines under spec/ (make check-machines).
    export LEMMA_ROOT=${lemmaMachines}
  '' + targetPkgs.lib.optionalString targetPkgs.stdenv.isLinux ''
    export CPATH=${targetPkgs.libxcrypt}/include:$CPATH
    export LIBRARY_PATH=${targetPkgs.libxcrypt}/lib:$LIBRARY_PATH
    export LD_LIBRARY_PATH=${targetPkgs.libxcrypt}/lib:$LD_LIBRARY_PATH
  '' + targetPkgs.lib.optionalString targetPkgs.stdenv.isDarwin ''
    # /tmp is a symlink to /private/tmp on macOS; resolve it so paths the code
    # canonicalizes compare equal to the ones tests build from TMPDIR.
    export TMPDIR=$(cd "''${TMPDIR:-/tmp}" && pwd -P)
  '' + ''
    export PATH="$PWD/bin:$PATH"
  '';
}
