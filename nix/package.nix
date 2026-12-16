# The t3-sandbox command. Host tools it shells out to come from the system
# first; these are fallbacks. Incus itself comes from the NixOS module.
{
  lib,
  stdenvNoCC,
  makeWrapper,
  coreutils,
  curl,
  gawk,
  gh,
  git,
  gnused,
  jq,
  openssh,
  python3,
  rsync,
  util-linux,
}:
stdenvNoCC.mkDerivation {
  pname = "t3-sandbox";
  version = builtins.head (builtins.match ".*\nversion=([^\n]*)\n.*" (builtins.readFile ../bin/t3-sandbox));
  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Makefile
      ../bin
      ../completions
      ../host
      ../package
      ../sandbox
    ];
  };
  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;
  # sandbox/ scripts run inside the Ubuntu sandbox, where store paths don't
  # exist; /usr/bin/env bash works on NixOS too.
  dontPatchShebangs = true;
  installPhase = ''
    # Stage the files even in an unsandboxed build with a user bus.
    make install PREFIX=$out DESTDIR=/
    wrapProgram $out/bin/heavy --suffix PATH : ${lib.makeBinPath [ git openssh python3 rsync ]}
    wrapProgram $out/bin/t3-sandbox --suffix PATH : ${
      lib.makeBinPath [
        coreutils
        curl
        gawk
        gh
        git
        gnused
        jq
        util-linux
      ]
    }
  '';
  meta = {
    description = "Isolated Incus sandbox for a T3 Code server";
    homepage = "https://github.com/abdulrahman-aj/t3-sandbox";
    license = lib.licenses.mit;
    mainProgram = "t3-sandbox";
    platforms = lib.platforms.linux;
  };
}
