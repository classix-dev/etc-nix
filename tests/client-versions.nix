# The flags each module renders for client builds of different versions, and the capabilities
# behind them, checked at evaluation time (`nix flake check`). The client packages here are never
# built: their hashes are placeholders and their start scripts are only read as text. The hosts
# are x86_64-linux, the one platform every client package supports, whatever system runs the
# check.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;
  capabilities = import ../pkgs/lib/capabilities.nix { inherit lib; };
  fake = lib.fakeHash;

  # One instance on a minimal host; returns its start script's text.
  startScript =
    {
      module,
      option,
      unit,
      instance,
    }:
    let
      system = nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          module
          {
            boot.isContainer = true;
            system.stateVersion = "25.11";
            etc.${option}.instances.t = instance;
          }
        ];
      };
      exec = system.config.systemd.services.${unit}.serviceConfig.ExecStart;
    in
    if lib.isDerivation exec then exec.text else exec;

  nethermind =
    package: extra:
    startScript {
      module = self.nixosModules.nethermind;
      option = "nethermind";
      unit = "nethermind-t";
      instance = lib.recursiveUpdate {
        inherit package;
        mining = {
          enable = true;
          coinbaseKeyFile = "/run/coinbase";
        };
      } extra;
    };
  nethermindBin =
    version:
    linux.callPackage ../pkgs/nethermind-etc-bin.nix {
      inherit version;
      hash = fake;
    };
  nethermindSrc =
    baseVersion:
    linux.callPackage ../pkgs/nethermind-etc.nix {
      version = "my-branch";
      pluginRev = "my-branch";
      pluginHash = fake;
      inherit baseVersion;
      baseHash = fake;
    };

  geth =
    package:
    startScript {
      module = self.nixosModules.coreGeth;
      option = "coreGeth";
      unit = "core-geth-t";
      instance = {
        inherit package;
        mining = {
          enable = true;
          etherbaseKeyFile = "/run/coinbase";
        };
      };
    };
  getcBin =
    version:
    linux.callPackage ../pkgs/getc-bin.nix {
      inherit version;
      gitCommit = "00000000";
      hash = fake;
    };
  getcSrc =
    version:
    linux.callPackage ../pkgs/getc.nix {
      inherit version;
      rev = "0000000";
      srcHash = fake;
      vendorHash = fake;
    };
  coreGethBin =
    version:
    linux.callPackage ../pkgs/core-geth-bin.nix {
      inherit version;
      hash = fake;
    };

  has = lib.hasInfix;

  nm139 = nethermind (nethermindBin "1.39.1.1") { };
  nm230 = nethermind (nethermindBin "2.3.0.2") { };
  nm230keystore = nethermind (nethermindBin "2.3.0.2") {
    mining.coinbaseFlag = "KeyStore.BlockAuthorAccount";
    configsDir = null;
  };
  nmSrc230 = nethermind (nethermindSrc "2.3.0") { };
  nm230threads = nethermind (nethermindBin "2.3.0.2") { mining.threads = 1; };
  nmSrc1381 = nethermind (nethermindSrc "1.38.1") { };
  getc1174 = geth (getcBin "1.17.4-etc.1");
  getc1170 = geth (getcBin "1.17.0");
  getcBranch = geth (getcSrc "my-branch");
  coreGeth = geth (coreGethBin "1.12.22");

  hashtree = ./fixtures/go-hashtree;
  plain = ./fixtures/go-plain;

  cases = {
    # Nethermind before 2.2.0: keystore coinbase, configs next to the binary.
    nethermind-1_39-keystore = has "--KeyStore.BlockAuthorAccount" nm139;
    nethermind-1_39-no-etc-coinbase = !(has "--EtcMining.Coinbase" nm139);
    nethermind-1_39-no-configs-dir = !(has "--configs-dir" nm139);
    # Nethermind 2.3.0: EtcMining.Coinbase and --configs-dir, from the package alone.
    nethermind-2_3-etc-coinbase = has "--EtcMining.Coinbase" nm230;
    nethermind-2_3-no-keystore = !(has "--KeyStore.BlockAuthorAccount" nm230);
    nethermind-2_3-configs-dir = has "--configs-dir" nm230;
    # The source builder decides by baseVersion.
    nethermind-src-2_3-etc-coinbase = has "--EtcMining.Coinbase" nmSrc230;
    nethermind-src-2_3-configs-dir = has "--configs-dir" nmSrc230;
    nethermind-src-1_38-keystore = has "--KeyStore.BlockAuthorAccount" nmSrc1381;
    nethermind-src-1_38-no-configs-dir = !(has "--configs-dir" nmSrc1381);
    nethermind-threads = has "--EtcMining.Threads 1" nm230threads;
    nethermind-no-threads-by-default = !(has "--EtcMining.Threads" nm230);
    # An explicit setting beats the package's default.
    nethermind-override-keystore = has "--KeyStore.BlockAuthorAccount" nm230keystore;
    nethermind-override-no-configs-dir = !(has "--configs-dir" nm230keystore);

    # getc 1.17.4 and later: feeRecipient, no --metrics.expensive.
    getc-1_17_4-fee-recipient = has "--miner.pending.feeRecipient" getc1174;
    getc-1_17_4-no-expensive = !(has "--metrics.expensive" getc1174);
    # getc before 1.17.4, a getc of unknown version, and core-geth: what the module always did.
    getc-1_17_0-etherbase = has "--miner.etherbase" getc1170;
    getc-1_17_0-expensive = has "--metrics.expensive" getc1170;
    getc-branch-etherbase = has "--miner.etherbase" getcBranch;
    getc-branch-expensive = has "--metrics.expensive" getcBranch;
    core-geth-etherbase = has "--miner.etherbase" coreGeth;
    core-geth-expensive = has "--metrics.expensive" coreGeth;

    # Versions: three numbers, with an optional v and any suffix; anything else is unknown.
    version-plain = capabilities.numericVersion "2.3.0" == "2.3.0";
    version-v = capabilities.numericVersion "v2.3.0" == "2.3.0";
    version-four-parts = capabilities.numericVersion "1.38.1.1" == "1.38.1";
    version-suffix = capabilities.numericVersion "1.17.4-etc.1" == "1.17.4";
    version-two-parts = capabilities.numericVersion "2.3" == null;
    version-commit = capabilities.numericVersion "9c708f6" == null;
    version-branch = capabilities.numericVersion "my-branch" == null;
    version-unstable = capabilities.numericVersion "0-unstable-2026-10-01" == null;
    unknown-nethermind = capabilities.nethermind "my-branch" == { };
    unknown-getc = capabilities.getc "my-branch" == { };

    # proxyVendor from a tree's go.mod: read from a path or a string with only store-path context,
    # never from a derivation's output.
    proxy-vendor-path = capabilities.goNeedsProxyVendor hashtree;
    proxy-vendor-string = capabilities.goNeedsProxyVendor "${hashtree}";
    proxy-vendor-plain = !(capabilities.goNeedsProxyVendor plain);
    proxy-vendor-null = !(capabilities.goNeedsProxyVendor null);
    proxy-vendor-derivation = !(capabilities.goNeedsProxyVendor (linux.writeTextDir "go.mod" ""));
    proxy-vendor-derivation-string =
      !(capabilities.goNeedsProxyVendor "${linux.writeTextDir "go.mod" ""}");
    proxy-vendor-derivation-outpath =
      !(capabilities.goNeedsProxyVendor {
        outPath = "${linux.writeTextDir "go.mod" ""}/sub";
      });
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
pkgs.runCommand "client-versions" { inherit failed; } ''
  if [ -n "$failed" ]; then
    echo "client-versions failed: $failed" >&2
    exit 1
  fi
  touch $out
''
