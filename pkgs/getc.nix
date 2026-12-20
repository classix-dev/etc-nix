# getc = go-ethereum-classic compiled FROM SOURCE — the
# counterpart of pkgs/core-geth.nix for the getc fork. Use this to run a branch/PR/commit
# that does NOT yet have a published release (the "test-getc" node runs whatever ref you
# point it at). To run an already-published release tarball without compiling, use
# pkgs/getc-bin.nix instead.
#
# getc is a straight geth fork: it keeps the upstream Go module path
# (github.com/ethereum/go-ethereum), so the commit is injected into `geth version` via the
# same internal/version.gitCommit symbol core-geth uses. Only the `geth` binary is built.
#
# Parameterized: callPackage can override version/rev/hashes to point at another ref, e.g.
#   pkgs.callPackage ./pkgs/getc.nix {
#     version = "my-branch"; rev = "abc1234"; srcHash = "..."; vendorHash = "...";
#   }
# The module picks flags that changed between getc releases from `version` (passthru.etc,
# pkgs/lib/capabilities.nix). A version that is not a release number, like "my-branch" above,
# carries none, so the module falls back to the pre-1.17.4 flags: give a branch build the
# release it is based on (version/version.go), e.g. "1.17.11-my-branch".
#
# Bumping: change version/rev and refresh the two hashes:
#   1. srcHash    → `nix run nixpkgs#nix-prefetch-github -- go-ethereum-classic go-ethereum-classic --rev <rev>`
#   2. vendorHash → leave lib.fakeHash, `nix build .#getc`, paste the hash from the error.
# To build a tree that is not a commit of the repo above — a fork, or a local checkout —
# pass `srcOverride`; it replaces the fetch below and makes srcHash unused. (It cannot be
# called `src`: nixpkgs has a `pkgs.src` alias that throws, and callPackage would fill the
# argument with it whenever a caller omits it.)
{
  lib,
  buildGoModule,
  fetchFromGitHub,
  version,
  rev ? "v${version}",
  srcHash ? null,
  vendorHash,
  srcOverride ? null,
  # Vendor through the module cache instead of vendor/. Trees on go-ethereum from 2026-10-15 on
  # (d5e796d22) link pk910/hashtree-bindings, whose prebuilt libhashtree.a `go mod vendor` drops,
  # so they fail at link time with "cannot find -lhashtree" without it. It changes vendorHash.
  # null → on when srcOverride's go.mod links it, off otherwise: a fetched tree is not read at
  # evaluation, so pass true for one.
  proxyVendor ? null,
}:
assert lib.assertMsg (srcOverride != null || srcHash != null)
  "getc: pass srcHash to fetch a commit of go-ethereum-classic/go-ethereum-classic, or srcOverride to build a fork or local tree.";
let
  capabilities = import ./lib/capabilities.nix { inherit lib; };
in
buildGoModule {
  pname = "getc";
  inherit version vendorHash;
  proxyVendor =
    if proxyVendor != null then proxyVendor else capabilities.goNeedsProxyVendor srcOverride;

  src =
    if srcOverride != null then
      srcOverride
    else
      fetchFromGitHub {
        owner = "go-ethereum-classic";
        repo = "go-ethereum-classic";
        inherit rev;
        hash = srcHash;
      };

  # Only the `geth` binary. The rest of cmd/* (clef, faucet, devp2p, abigen…) is not used
  # on these nodes; building them only adds time and closure size.
  subPackages = [ "cmd/geth" ];

  # getc keeps the upstream module path (github.com/ethereum/go-ethereum), so the commit
  # is injected into `geth version` via this symbol (same as core-geth).
  ldflags = [
    "-s"
    "-w"
    "-X github.com/ethereum/go-ethereum/internal/version.gitCommit=${rev}"
  ];

  # The tree's consensus suites are long and require network access; the binary doesn't need them.
  doCheck = false;

  passthru.etc = capabilities.getc version;

  meta = {
    description = "go-ethereum-classic (getc) — geth fork for ETC, build from source";
    homepage = "https://github.com/go-ethereum-classic/go-ethereum-classic";
    license = lib.licenses.gpl3Plus;
    mainProgram = "geth";
    platforms = lib.platforms.linux;
  };
}
