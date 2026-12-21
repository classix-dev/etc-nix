# "live" Retc nodes (Ethereum Classic PoW on unmodified Reth).
#
# Multi-instance, like the other client modules: each entry in `etc.retc.instances.<name>` is an
# independent retc-<name> systemd service. Retc has no CL/Engine API, so there is no jwt or authrpc.
#
# `package` has no default: Retc has no releases yet and its build needs a pinned rustPlatform, so the
# consumer builds it with pkgs/retc.nix (see that file) and passes it here.
#
# A private chain (a devnet) takes `customGenesis`, `bootnodes` and `mining`, named as in core-geth.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.etc.retc;
  inherit (cfg) instances;
  instanceList = lib.attrValues instances;

  # Derives the miner etherbase ADDRESS from a private-key file at service start, as core-geth.nix
  # does (same script), so --miner.etherbase always matches the sops-provisioned key.
  deriveEtherbase = import ./derive-etherbase.nix { inherit pkgs; };
  normalizeNodekey = import ./normalize-nodekey.nix { inherit pkgs; };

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
          description = "ETC network (--chain). Ignored when customGenesis is set.";
        };
        customGenesis = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = ''
            Genesis file for a PRIVATE chain, passed as --chain <path> INSTEAD of `network`. Retc
            reads the Ethereum Classic genesis format (chain id, network id and fork blocks) and
            writes the genesis on the first start, so there is no init step or networkId option.
            null → the public network selected by `network`.
          '';
        };
        discovery = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "discv4 and DNS discovery. false → --disable-discovery (no peer discovery at all).";
        };
        bootnodes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "enode://<id>@203.0.113.10:30303" ];
          description = "enode URLs to bootstrap peering (--bootnodes).";
        };
        netrestrict = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "10.0.0.0/8";
          description = "Restrict peering to a CIDR (--netrestrict).";
        };
        externalIp = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "[0-9a-fA-F.:]+");
          default = null;
          example = "203.0.113.10";
          description = ''
            Public IP address (IPv4 or IPv6) the node announces in its enode (--nat extip:<ip>).
            null → the client's own NAT detection, which on a cloud box with the public address on
            its interface and no UPnP may settle on 127.0.0.1. Leave --nat out of extraArgs when
            it is set; for another --nat mode, use extraArgs instead.
          '';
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
        nodekeyFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = ''
            File with the 64-hex devp2p node private key (sops-provisioned) — the enode identity, as
            the core-geth module's nodekeyFile. When set, the identity is decoupled from the datadir
            and survives volume loss; null → the client keeps the one it generates in the datadir.
            Read at runtime, never copied to the store. Readable by the service user.
            It is normalized into $RUNTIME_DIRECTORY at every start (whitespace and 0x stripped,
            64 hex characters required) and passed as --p2p-secret-key: Reth parses the file
            verbatim, and writes a fresh key to a path that does not exist. null →
            <datadir>/discovery-secret.
          '';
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
        mining = {
          enable = lib.mkEnableOption "PoW mining (--mine)";
          etherbaseKeyFile = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = ''
              File with the coinbase private key (hex, sops-provisioned). The etherbase ADDRESS
              is derived from it at service start, as in core-geth.nix. Required when mining:
              Retc refuses --mine without --miner.etherbase. Readable by the service user.
            '';
          };
          extraData = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              --miner.extradata: block tag identifying the sealing client. Max 32 bytes; Retc
              warns and leaves it empty when longer. null → omit (client default tag).
            '';
          };
          threads = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = ''
              --miner.threads: CPU miner threads. null → omit, which in Retc means no CPU miner
              (work is only served to external miners over eth_getWork).
            '';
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
      (if icfg.customGenesis != null then "${icfg.customGenesis}" else icfg.network)
      "--datadir"
      icfg.datadir
      "--port"
      (toString icfg.port)
      "--discovery.port"
      (toString icfg.port)
      "--max-peers"
      (toString icfg.maxPeers)
      # discv5 would need its own UDP port (9200); discv4 + DNS discovery is enough. Reth refuses this
      # flag next to --disable-discovery, which already turns discv5 off.
      (if icfg.discovery then "--disable-discv5-discovery" else "--disable-discovery")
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
    ]
    ++ lib.optionals (icfg.bootnodes != [ ]) [
      "--bootnodes"
      (lib.concatStringsSep "," icfg.bootnodes)
    ]
    ++ lib.optionals (icfg.netrestrict != null) [
      "--netrestrict"
      icfg.netrestrict
    ]
    ++ lib.optionals (icfg.externalIp != null) [
      "--nat"
      "extip:${icfg.externalIp}"
    ]
    ++ lib.optionals icfg.mining.enable (
      [ "--mine" ]
      ++ lib.optionals (icfg.mining.threads != null) [
        "--miner.threads"
        (toString icfg.mining.threads)
      ]
      ++ lib.optionals (icfg.mining.extraData != null) [
        "--miner.extradata"
        icfg.mining.extraData
      ]
    );

  command =
    icfg: "${lib.getExe icfg.package} node ${lib.escapeShellArgs (extraFlags icfg ++ icfg.extraArgs)}";

  # A mining instance, or one with a node key, starts through a wrapper that first derives the
  # etherbase and normalizes the key; any other instance keeps its plain ExecStart, and a mining
  # one without a node key renders the same wrapper as before.
  execStart =
    name: icfg:
    let
      withKey = icfg.nodekeyFile != null;
    in
    if icfg.mining.enable || withKey then
      pkgs.writeShellScript "retc-${name}-start" (
        lib.optionalString withKey ''
          ${normalizeNodekey} ${lib.escapeShellArg (toString icfg.nodekeyFile)} "$RUNTIME_DIRECTORY/nodekey" hex || exit 1
        ''
        + lib.optionalString icfg.mining.enable ''
          MINER_ETHERBASE="$(${deriveEtherbase} ${toString icfg.mining.etherbaseKeyFile})"
        ''
        + "exec ${command icfg}"
        + lib.optionalString icfg.mining.enable " --miner.etherbase \"$MINER_ETHERBASE\""
        + lib.optionalString withKey " --p2p-secret-key \"$RUNTIME_DIRECTORY/nodekey\""
        + "\n"
      )
    else
      command icfg;

  mkService = name: icfg: {
    description = "retc [${name}] (${
      if icfg.customGenesis != null then "custom genesis" else icfg.network
    }) — ETC live node";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # The datadir may be a separate mount (e.g. /data).
    unitConfig.RequiresMountsFor = icfg.datadir;
    environment.HOME = icfg.datadir;
    serviceConfig = {
      User = icfg.user;
      Group = icfg.group;
      ExecStart = execStart name icfg;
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
    }
    // lib.optionalAttrs (icfg.nodekeyFile != null) {
      # /run/retc-<name>, 0700: the normalized node key never lands in the datadir.
      RuntimeDirectory = "retc-${name}";
      RuntimeDirectoryMode = "0700";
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
    ]
    ++ lib.mapAttrsToList (name: icfg: {
      assertion = icfg.mining.enable -> icfg.mining.etherbaseKeyFile != null;
      message = "etc.retc.instances.${name}: mining.enable requires mining.etherbaseKeyFile (Retc refuses --mine without an etherbase).";
    }) instances;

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
