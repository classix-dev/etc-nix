# retc = Ethereum Classic proof-of-work node on unmodified Reth, built FROM SOURCE
# (github.com/reth-etc/retc). There is no default rev: Retc has no release tags yet.
#
# Toolchain: Retc needs rustc >= 1.96, newer than nixos-25.11 ships, so the caller passes a
# `rustPlatform` made from a pinned toolchain (see `mkRustPlatform` in flake.nix, rust-overlay).
#
# Cargo deps: `cargoLock.lockFile` + `allowBuiltinFetchGit`, so the git deps (reth, reth-core, evm2,
# all pinned by rev in Cargo.lock) need no per-crate hashes.
#
# Bumping: change version/rev and refresh srcHash:
#   srcHash → `nix run nixpkgs#nix-prefetch-github -- reth-etc retc --rev <rev>`
#
#   pkgs.callPackage ./pkgs/retc.nix { inherit rustPlatform; version = "0.1.0"; rev = "a4dc3e99..."; srcHash = "..."; }
#
# `srcOverride` replaces the fetch (a fork, a local checkout, a flake input with `flake = false`);
# srcHash is then unused and `rev` only feeds the version string. (Not called `src`: `pkgs.src` is
# a nixpkgs alias that throws under callPackage.)
{
  lib,
  rustPlatform,
  fetchFromGitHub,
  pkg-config,
  cmake,
  perl,
  version,
  rev,
  srcHash ? null,
  srcOverride ? null,
}:
assert lib.assertMsg (srcOverride != null || srcHash != null)
  "retc: pass srcHash to fetch a commit of reth-etc/retc, or srcOverride to build a fork or local tree.";
let
  src =
    if srcOverride != null then
      srcOverride
    else
      fetchFromGitHub {
        owner = "reth-etc";
        repo = "retc";
        inherit rev;
        hash = srcHash;
      };
in
rustPlatform.buildRustPackage {
  pname = "retc";
  inherit version src;

  cargoLock = {
    lockFile = src + "/Cargo.lock";
    allowBuiltinFetchGit = true;
  };

  # Only the node binary; the workspace has many more crates.
  cargoBuildFlags = [
    "--bin"
    "retc"
  ];

  # librocksdb-sys needs libclang (bindgen); the other -sys crates vendor their C sources.
  nativeBuildInputs = [
    rustPlatform.bindgenHook
    pkg-config
    cmake
    perl
  ];

  # reth-node-core's build.rs reads these and there is no git in the sandbox.
  env = {
    VERGEN_GIT_DIRTY = "false";
    VERGEN_GIT_DESCRIBE = "unknown";
  }
  # Shown in `retc --version`; build.rs cannot read .git in the sandbox.
  // lib.optionalAttrs (builtins.match "[0-9a-f]{40}" rev != null) { VERGEN_GIT_SHA = rev; };

  # Heavy suites (e2e spawns nodes, Etchash builds epoch caches).
  doCheck = false;

  meta = {
    description = "Ethereum Classic proof-of-work node on unmodified Reth";
    homepage = "https://github.com/reth-etc/retc";
    license = with lib.licenses; [
      mit
      asl20
    ];
    mainProgram = "retc";
    platforms = [ "x86_64-linux" ];
  };
}
