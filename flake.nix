{
  description = "Isolated sandbox for a T3 Code server";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { nixpkgs, ... }:
    let
      forAll = nixpkgs.lib.genAttrs [ "x86_64-linux" ];
    in
    {
      nixosModules.default = import ./nix/module.nix;

      packages = forAll (system: {
        default = nixpkgs.legacyPackages.${system}.callPackage ./nix/package.nix { };
      });

      devShells = forAll (system: {
        default = nixpkgs.legacyPackages.${system}.mkShell {
          packages = with nixpkgs.legacyPackages.${system}; [
            gnumake
            shellcheck
            # make check's tests
            curl
            python3
            jq
            util-linux
            git
            rsync
            # make packages, and the release workflow's signing and repos
            nfpm
            apt
            createrepo_c
            gnupg
            pacman
            rpm
          ];
        };
      });
    };
}
