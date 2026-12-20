# A mining core-geth keeps its Etchash datasets in a directory the service may write (its datadir
# by default), so geth maps them to files instead of building them on the heap; a node that does
# not mine is unchanged. Checked at evaluation time on x86_64-linux hosts; the client is never
# built.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;

  host =
    instance:
    (nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        self.nixosModules.coreGeth
        {
          boot.isContainer = true;
          system.stateVersion = "25.11";
          etc.coreGeth.instances.t = {
            package = linux.callPackage ../pkgs/core-geth-bin.nix {
              version = "1.12.22";
              hash = lib.fakeHash;
            };
          }
          // instance;
        }
      ];
    }).config;
  script = config: config.systemd.services.core-geth-t.serviceConfig.ExecStart.text;
  writable = config: config.systemd.services.core-geth-t.serviceConfig.ReadWritePaths;

  mining = {
    enable = true;
    etherbaseKeyFile = "/run/coinbase";
  };
  miner = host { inherit mining; };
  custom = host {
    mining = mining // {
      dagDir = "/data/dags";
    };
  };
  idle = host { };
  # getc before 1.17.4 rejects --ethash.dagdir.
  oldGetc = host {
    package = linux.callPackage ../pkgs/getc-bin.nix {
      version = "1.17.0";
      gitCommit = "00000000";
      hash = lib.fakeHash;
    };
    inherit mining;
  };
  dir = "/var/lib/core-geth/t/etchash";

  cases = {
    miner-flag = lib.hasInfix "--ethash.dagdir ${dir}" (script miner);
    miner-writable = lib.elem dir (writable miner);
    miner-created = lib.elem "d ${dir} 0750 geth geth - -" miner.systemd.tmpfiles.rules;
    custom-flag = lib.hasInfix "--ethash.dagdir /data/dags" (script custom);
    custom-writable = lib.elem "/data/dags" (writable custom);
    idle-no-flag = !(lib.hasInfix "--ethash.dagdir" (script idle));
    idle-writable-datadir-only = writable idle == [ "/var/lib/core-geth/t" ];
    old-getc-no-flag = !(lib.hasInfix "--ethash.dagdir" (script oldGetc));
    old-getc-writable-datadir-only = writable oldGetc == [ "/var/lib/core-geth/t" ];
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
pkgs.runCommand "ethash-dagdir" { inherit failed; } ''
  if [ -n "$failed" ]; then
    echo "ethash-dagdir failed: $failed" >&2
    exit 1
  fi
  touch $out
''
