# era1-export: the script against a local destination (what it uploads, when it stops the node, that
# checksums.txt stays in step), and the unit the module renders.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;
  inherit
    (nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        self.nixosModules.coreGeth
        self.nixosModules.era1Export
        {
          boot.isContainer = true;
          system.stateVersion = "25.11";
          etc.coreGeth.instances.t = {
            package = linux.hello;
            network = "mordor";
            datadir = "/data/t";
          };
          etc.era1Export.instances.t.r2 = {
            bucket = "archive";
            endpoint = "https://s3.example.org";
            accessKeyIdFile = "/run/id";
            secretAccessKeyFile = "/run/key";
          };
        }
      ];
    })
    config
    ;
  unit = config.systemd.services.era1-export-t;
  tests = {
    defaults = unit.environment.DATADIR == "/data/t" && unit.environment.NETWORK == "mordor";
    dest = unit.environment.DEST == "r2:archive";
    node = config.systemd.services ? "core-geth-t" && unit.environment.SERVICE == "core-geth-t.service";
    timer = config.systemd.timers.era1-export-t.timerConfig.OnCalendar == "weekly";
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) tests);
in
pkgs.runCommand "era1-export-test"
  {
    nativeBuildInputs = [ pkgs.rclone ];
    passthru = { inherit failed; };
  }
  ''
    ${lib.optionalString (failed != [ ]) "echo failed: ${toString failed} >&2; exit 1"}
    export HOME=$TMPDIR
    bash ${./era1-export.sh} ${../modules/archive/era1-export.sh}
    touch $out
  ''
