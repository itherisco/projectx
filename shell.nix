{ pkgs ? import <nixpkgs> {} }:

pkgs.mkShell {
  buildInputs = with pkgs; [
    gcc
    cargo
    rustup
  ];
  
  # Add Rust toolchain to PATH
  RUST_TOOLCHAIN = "stable";
  
  # This ensures we have the linker available
  CC = "gcc";
}
