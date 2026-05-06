{
  description = "Development shell for the fff-emacs Rust helper and Emacs Lisp package";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      flake-utils,
      rust-overlay,
      ...
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ (import rust-overlay) ];
        };
      in
      {
        devShells =
          let
            rustToolchain = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;

            darwinLibraries = pkgs.lib.optionals pkgs.stdenv.isDarwin [
              pkgs.libiconv
            ];
          in
          {
            default = pkgs.mkShell {
              packages = [
                rustToolchain
                pkgs.emacs
                pkgs.pkg-config
              ];

              buildInputs = [
                pkgs.libgit2
                pkgs.openssl
                pkgs.zlib
              ]
              ++ darwinLibraries;

              env = {
                RUST_BACKTRACE = "1";
              };
            };
          };

        formatter = pkgs.nixfmt;
      }
    );
}
