# A private chain's genesis must reach the box: the start scripts have to name the genesis file
# itself in the store (so it is in the system's closure), not a path into this flake's source,
# and core-geth must stop when its one-time init fails instead of falling back to mainnet's
# genesis. Checked at evaluation time on x86_64-linux hosts; the clients are never built.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;
  fake = lib.fakeHash;
  genesis = ./fixtures/genesis.json;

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
    in
    system.config.systemd.services.${unit}.serviceConfig.ExecStart.text;

  coreGeth = startScript {
    module = self.nixosModules.coreGeth;
    option = "coreGeth";
    unit = "core-geth-t";
    instance = {
      package = linux.callPackage ../pkgs/core-geth-bin.nix {
        version = "1.12.22";
        hash = fake;
      };
      customGenesis = genesis;
      networkId = 1337001;
    };
  };
  nethermind = startScript {
    module = self.nixosModules.nethermind;
    option = "nethermind";
    unit = "nethermind-t";
    instance = {
      package = linux.callPackage ../pkgs/nethermind-etc-bin.nix {
        version = "1.39.1.1";
        hash = fake;
      };
      customChainspec = genesis;
    };
  };

  # The genesis file as it is copied to the store on its own. Compared as text without its context
  # (a regex may not carry a store path's), and looked up in the scripts' context, which is what
  # puts it in the system's closure.
  inStore = builtins.unsafeDiscardStringContext "${genesis}";
  inClosure = text: builtins.getContext text ? ${inStore};

  cases = {
    core-geth-genesis-in-store = lib.hasInfix "init \"${inStore}\"" coreGeth;
    core-geth-genesis-in-closure = inClosure coreGeth;
    core-geth-not-flake-source = !(lib.hasInfix "/tests/fixtures/genesis.json" coreGeth);
    core-geth-init-failure-stops = lib.hasInfix "|| { echo \"geth init with ${inStore} failed\" >&2; exit 1; }" coreGeth;
    core-geth-init-marker = lib.hasInfix "touch /var/lib/core-geth/t/.genesis-initialized" coreGeth;
    # Either a missing marker (half-done init) or missing chaindata (a reset that kept the
    # marker) runs the init again.
    core-geth-init-gate = lib.hasInfix "if [ ! -e /var/lib/core-geth/t/.genesis-initialized ] || [ ! -d /var/lib/core-geth/t/geth/chaindata ]; then" coreGeth;
    nethermind-chainspec-in-store = lib.hasInfix "--Init.ChainSpecPath ${inStore}" nethermind;
    nethermind-chainspec-in-closure = inClosure nethermind;
    nethermind-not-flake-source = !(lib.hasInfix "/tests/fixtures/genesis.json" nethermind);
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
pkgs.runCommand "private-chain" { inherit failed; } ''
  if [ -n "$failed" ]; then
    echo "private-chain failed: $failed" >&2
    exit 1
  fi
  touch $out
''
