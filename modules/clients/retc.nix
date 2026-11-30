# "live" Retc nodes (Ethereum Classic PoW on unmodified Reth).
#
# Multi-instance, like the other client modules: each entry in `etc.retc.instances.<name>` is an
# independent retc-<name> systemd service. Retc has no CL/Engine API, so there is no jwt or authrpc.
#
# `package` has no default: Retc has no releases yet and its build needs a pinned rustPlatform, so the
# consumer builds it with pkgs/retc.nix (see that file) and passes it here.
{
  config,
  lib,
  ...
}:
let
  cfg = config.etc.retc;
  inherit (cfg) instances;
  instanceList = lib.attrValues instances;

  instanceOpts =
    { name, ... }:
    {
      options = {
        package = lib.mkOption {
          type = lib.types.package;
          description = "The retc package. No default: build it with pkgs/retc.nix.";
        };
        network = lib.mkOption {
          type = lib.types.enum [
            "classic"
            "mordor"
          ];
          default = "classic";
          description = "ETC network (--chain).";
        };
        pruning = lib.mkOption {
          type = lib.types.enum [
            "archive"
            "full"
            "minimal"
          ];
          default = "archive";
          description = "Storage mode. Switching an archive datadir to full/minimal prunes it irreversibly.";
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "retc";
          description = "System user the service runs as.";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = "retc";
          description = "System group the service runs as.";
        };
        datadir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/retc/${name}";
          defaultText = lib.literalExpression ''"/var/lib/retc/<name>"'';
          description = "Data directory (the chain lives under <datadir>/<chain id>). May be on another mount.";
        };
        maxPeers = lib.mkOption {
          type = lib.types.ints.positive;
          default = 30;
          description = "Maximum peers (--max-peers).";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 30303;
          description = "p2p port (TCP for RLPx, UDP for discv4).";
        };
        openFirewall = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Open the p2p port (TCP+UDP) in the firewall.";
        };
        logFormat = lib.mkOption {
          type = lib.types.enum [
            "terminal"
            "log-fmt"
            "json"
          ];
          default = "log-fmt";
          description = "Stdout log format (--log.stdout.format).";
        };
        metrics = {
          enable = (lib.mkEnableOption "the Prometheus metrics endpoint") // {
            default = true;
          };
          addr = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = "Bind address of the metrics endpoint.";
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = 9001;
            description = "Port of the metrics endpoint.";
          };
        };
        http = {
          enable = lib.mkEnableOption "the HTTP-RPC server (--http)";
          addr = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = "Bind address of the HTTP-RPC server. Keep it on localhost unless a proxy fronts it.";
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = 8545;
            description = "Port of the HTTP-RPC server.";
          };
          api = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [
              "eth"
              "net"
              "web3"
            ];
            description = "RPC namespaces served over HTTP.";
          };
        };
        ws = {
          enable = lib.mkEnableOption "the WS-RPC server (--ws)";
          addr = lib.mkOption {
            type = lib.types.str;
            default = "127.0.0.1";
            description = "Bind address of the WS-RPC server. Keep it on localhost unless a proxy fronts it.";
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = 8546;
            description = "Port of the WS-RPC server.";
          };
          api = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [
              "eth"
              "net"
              "web3"
            ];
            description = "RPC namespaces served over WS.";
          };
        };
        extraArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra flags for `retc node` (escaped).";
        };
      };
    };

  extraFlags =
    icfg:
    [
      "--chain"
      icfg.network
      "--datadir"
      icfg.datadir
      "--port"
      (toString icfg.port)
      "--discovery.port"
      (toString icfg.port)
      "--max-peers"
      (toString icfg.maxPeers)
      # discv5 would need its own UDP port (9200); discv4 + DNS discovery is enough.
      "--disable-discv5-discovery"
      # The default IPC path is /tmp/retc.ipc, which PrivateTmp hides.
      "--ipcdisable"
      # Etchash datasets stay on the data mount (outside the default ~/.etchash).
      "--ethash.dagdir"
      "${icfg.datadir}/etchash"
      "--log.stdout.format"
      icfg.logFormat
      # journald has stdout; skip the default file log under ~/.cache.
      "--log.file.max-files"
      "0"
    ]
    ++ lib.optional (icfg.pruning == "full") "--full"
    ++ lib.optional (icfg.pruning == "minimal") "--minimal"
    ++ lib.optionals icfg.metrics.enable [
      "--metrics"
      "${icfg.metrics.addr}:${toString icfg.metrics.port}"
    ]
    ++ lib.optionals icfg.http.enable [
      "--http"
      "--http.addr"
      icfg.http.addr
      "--http.port"
      (toString icfg.http.port)
      "--http.api"
      (lib.concatStringsSep "," icfg.http.api)
    ]
    ++ lib.optionals icfg.ws.enable [
      "--ws"
      "--ws.addr"
      icfg.ws.addr
      "--ws.port"
      (toString icfg.ws.port)
      "--ws.api"
      (lib.concatStringsSep "," icfg.ws.api)
    ];

  mkService = name: icfg: {
    description = "retc [${name}] (${icfg.network}) — ETC live node";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # The datadir may be a separate mount (e.g. /data).
    unitConfig.RequiresMountsFor = icfg.datadir;
    environment.HOME = icfg.datadir;
    serviceConfig = {
      User = icfg.user;
      Group = icfg.group;
      ExecStart = "${lib.getExe icfg.package} node ${
        lib.escapeShellArgs (extraFlags icfg ++ icfg.extraArgs)
      }";
      Restart = "on-failure";
      RestartSec = "30s";
      TimeoutStopSec = "5min"; # graceful DB flush
      FinalKillSignal = "SIGABRT";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ReadWritePaths = [ icfg.datadir ];
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LimitNOFILE = 1048576; # MDBX + RocksDB
    };
  };

  p2pPorts = map (i: i.port) instanceList;
  metricsPorts = map (i: i.metrics.port) (lib.filter (i: i.metrics.enable) instanceList);
  httpPorts = map (i: i.http.port) (lib.filter (i: i.http.enable) instanceList);
  wsPorts = map (i: i.ws.port) (lib.filter (i: i.ws.enable) instanceList);
  rpcPorts = httpPorts ++ wsPorts;
  usedUsers = lib.unique (map (i: i.user) instanceList);
  usedGroups = lib.unique (map (i: i.group) instanceList);
in
{
  options.etc.retc.instances = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule instanceOpts);
    default = { };
    description = "Retc node instances to run on this host.";
  };

  config = lib.mkIf (instances != { }) {
    assertions = [
      {
        assertion = lib.length p2pPorts == lib.length (lib.unique p2pPorts);
        message = "etc.retc: there are instances with the same p2p port on the same machine.";
      }
      {
        assertion = lib.length metricsPorts == lib.length (lib.unique metricsPorts);
        message = "etc.retc: there are instances with the same metrics.port on the same machine.";
      }
      {
        assertion = lib.length rpcPorts == lib.length (lib.unique rpcPorts);
        message = "etc.retc: there are instances with the same http/ws port on the same machine.";
      }
    ];

    users.users = lib.genAttrs usedUsers (user: {
      isSystemUser = true;
      group = user;
      home = "/var/lib/retc";
      createHome = false;
      description = "Retc nodes";
    });
    users.groups = lib.genAttrs usedGroups (_group: { });

    systemd.tmpfiles.rules = lib.mapAttrsToList (
      _name: icfg: "d ${icfg.datadir} 0750 ${icfg.user} ${icfg.group} - -"
    ) instances;

    networking.firewall.allowedTCPPorts = lib.concatMap (
      i: lib.optional i.openFirewall i.port
    ) instanceList;
    networking.firewall.allowedUDPPorts = lib.concatMap (
      i: lib.optional i.openFirewall i.port
    ) instanceList;

    systemd.services = lib.mapAttrs' (
      name: icfg: lib.nameValuePair "retc-${name}" (mkService name icfg)
    ) instances;
  };
}
