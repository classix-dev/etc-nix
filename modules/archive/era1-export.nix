# Era1 archives of a chain, published from a core-geth node to S3-compatible storage (Cloudflare R2
# by default). A timer exports the epochs the destination lacks; see era1-export.sh.
#
# geth export-history needs the node's database for itself, so the node is stopped while it runs:
# point it at a node nobody depends on. It reads blocks, receipts and total difficulties, never old
# state, so a snap-synced node is enough.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.etc.era1Export;
  gethInstances = config.etc.coreGeth.instances;

  mkService =
    name: icfg:
    let
      script = pkgs.writeShellApplication {
        name = "era1-export-${name}";
        runtimeInputs = [
          icfg.package
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
          pkgs.rclone
          pkgs.util-linux
          config.systemd.package
        ];
        text = builtins.readFile ./era1-export.sh;
      };
    in
    {
      description = "Export ${icfg.network} Era1 archives (${name})";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # A deploy leaves a running export alone.
      restartIfChanged = false;
      stopIfChanged = false;
      environment = {
        DATADIR = icfg.datadir;
        NETWORK = icfg.network;
        SERVICE = icfg.service;
        STAGING = icfg.stagingDir;
        CONFIRMATIONS = toString icfg.confirmations;
        GETH_USER = icfg.user;
        GETH_GROUP = icfg.group;
        DEST = "r2:${icfg.r2.bucket}${lib.optionalString (icfg.r2.path != "") "/${icfg.r2.path}"}";
        R2_KEY_ID_FILE = toString icfg.r2.accessKeyIdFile;
        R2_SECRET_FILE = toString icfg.r2.secretAccessKeyFile;
        # The whole rclone remote; the script adds the two keys.
        RCLONE_CONFIG = "/dev/null";
        RCLONE_CONFIG_R2_TYPE = "s3";
        RCLONE_CONFIG_R2_PROVIDER = icfg.r2.provider;
        RCLONE_CONFIG_R2_ENDPOINT = icfg.r2.endpoint;
        # A token limited to a bucket's objects can neither look up nor create the bucket.
        RCLONE_CONFIG_R2_NO_CHECK_BUCKET = "true";
      };
      serviceConfig = {
        # root: stops and starts the node's unit. The export itself runs as the node's user.
        Type = "oneshot";
        ExecStart = "${lib.getExe script} run";
        # Also after a kill, which no trap in the script would survive.
        ExecStopPost = "${lib.getExe script} restore";
        RuntimeDirectory = "era1-export-${name}";
        RuntimeDirectoryMode = "0700";
        # The first export of a whole chain takes hours.
        TimeoutStartSec = "infinity";
      };
    };
in
{
  options.etc.era1Export.instances = lib.mkOption {
    default = { };
    description = "Era1 exports, keyed by the name of the core-geth instance they read.";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }:
        {
          options = {
            network = lib.mkOption {
              type = lib.types.enum [
                "classic"
                "mordor"
              ];
              default = gethInstances.${name}.network;
              defaultText = lib.literalExpression "config.etc.coreGeth.instances.<name>.network";
              description = "Prefix of the files: <network>-<epoch>-<root>.era1.";
            };
            package = lib.mkOption {
              type = lib.types.package;
              default = gethInstances.${name}.package;
              defaultText = lib.literalExpression "config.etc.coreGeth.instances.<name>.package";
              description = "The core-geth that exports.";
            };
            datadir = lib.mkOption {
              type = lib.types.str;
              default = gethInstances.${name}.datadir;
              defaultText = lib.literalExpression "config.etc.coreGeth.instances.<name>.datadir";
              description = "Datadir to export from.";
            };
            user = lib.mkOption {
              type = lib.types.str;
              default = gethInstances.${name}.user;
              defaultText = lib.literalExpression "config.etc.coreGeth.instances.<name>.user";
              description = "Owner of the datadir; the export runs as this user.";
            };
            group = lib.mkOption {
              type = lib.types.str;
              default = gethInstances.${name}.group;
              defaultText = lib.literalExpression "config.etc.coreGeth.instances.<name>.group";
              description = "Group of the staging directory.";
            };
            service = lib.mkOption {
              type = lib.types.str;
              default = "core-geth-${name}.service";
              description = "The node's unit, stopped during the export.";
            };
            stagingDir = lib.mkOption {
              type = lib.types.str;
              default = "/var/lib/era1-export/${name}";
              description = "Scratch directory, emptied by every run. Holds the epochs not yet uploaded.";
            };
            confirmations = lib.mkOption {
              type = lib.types.ints.unsigned;
              default = 1024;
              description = "Blocks that must follow an epoch's last block before it is exported.";
            };
            schedule = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = "weekly";
              description = "systemd OnCalendar expression; null for no timer (systemctl start only).";
            };
            r2 = {
              bucket = lib.mkOption {
                type = lib.types.str;
                description = "Bucket name.";
              };
              path = lib.mkOption {
                type = lib.types.str;
                default = "";
                description = "Key prefix in the bucket, without slashes around it. Empty: the root.";
              };
              endpoint = lib.mkOption {
                type = lib.types.str;
                example = "https://<account-id>.r2.cloudflarestorage.com";
                description = "S3 endpoint.";
              };
              provider = lib.mkOption {
                type = lib.types.str;
                default = "Cloudflare";
                description = "rclone's name for the S3 provider.";
              };
              accessKeyIdFile = lib.mkOption {
                type = lib.types.path;
                description = "File with the access key id, readable by root.";
              };
              secretAccessKeyFile = lib.mkOption {
                type = lib.types.path;
                description = "File with the secret access key, readable by root.";
              };
            };
          };
        }
      )
    );
  };

  config = lib.mkIf (cfg.instances != { }) {
    systemd.services = lib.mapAttrs' (
      name: icfg: lib.nameValuePair "era1-export-${name}" (mkService name icfg)
    ) cfg.instances;

    systemd.timers = lib.mapAttrs' (
      name: icfg:
      lib.nameValuePair "era1-export-${name}" {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = icfg.schedule;
          Persistent = true;
        };
      }
    ) (lib.filterAttrs (_: icfg: icfg.schedule != null) cfg.instances);
  };
}
