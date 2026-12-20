# externalIp: the address a node announces in its enode. Each module renders its client's flag
# when it is set and nothing when it is not. Checked at evaluation time on x86_64-linux hosts; the
# clients are never built.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;
  fake = lib.fakeHash;
  ip = "203.0.113.10";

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

  coreGeth =
    extra:
    startScript {
      module = self.nixosModules.coreGeth;
      option = "coreGeth";
      unit = "core-geth-t";
      instance = {
        package = linux.callPackage ../pkgs/core-geth-bin.nix {
          version = "1.12.22";
          hash = fake;
        };
      }
      // extra;
    };
  nethermind =
    extra:
    startScript {
      module = self.nixosModules.nethermind;
      option = "nethermind";
      unit = "nethermind-t";
      instance = {
        package = linux.callPackage ../pkgs/nethermind-etc-bin.nix {
          version = "1.39.1.1";
          hash = fake;
        };
      }
      // extra;
    };
  retc =
    extra:
    startScript {
      module = self.nixosModules.retc;
      option = "retc";
      unit = "retc-t";
      instance = {
        # Only the rendered command is read, so any package stands in for Retc.
        package = linux.hello;
      }
      // extra;
    };

  has = lib.hasInfix;

  cases = {
    core-geth-set = has "--nat extip:${ip}" (coreGeth {
      externalIp = ip;
    });
    core-geth-unset = !(has "--nat" (coreGeth { }));
    retc-set = has "--nat extip:${ip}" (retc {
      externalIp = ip;
    });
    retc-unset = !(has "--nat" (retc { }));
    nethermind-set = has "--Network.ExternalIp ${ip}" (nethermind {
      externalIp = ip;
    });
    nethermind-unset = !(has "--Network.ExternalIp" (nethermind { }));
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
pkgs.runCommand "external-ip" { inherit failed; } ''
  if [ -n "$failed" ]; then
    echo "external-ip failed: $failed" >&2
    exit 1
  fi
  touch $out
''
