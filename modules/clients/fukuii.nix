# "live" fukuii nodes (the Scala/JVM Ethereum Classic client, chippr-robotics/fukuii).
#
# Multi-instance, like the other client modules: each entry in `etc.fukuii.instances.<name>` is an
# independent fukuii-<name> systemd service with its own config file, datadir and ports.
#
# How a setting reaches fukuii. Its configuration is HOCON (Typesafe Config), and the launcher
# points the JVM at one file with -Dconfig.file. This module writes two files per instance:
#   fukuii-<name>.conf           include classpath("conf/<etc|mordor>.conf")   ← the built-in profile
#                                include file("…-settings.json")              ← ours, merged on top
#   fukuii-<name>-settings.json  the typed options below, then `settings` over them
# and passes `-Dconfig.file=fukuii-<name>.conf`, which wins over the launcher's own
# -Dconfig.file=conf/app.conf because it comes later on the java command line. JSON is valid HOCON,
# and substitutions such as db.rocksdb.path = ${fukuii.datadir}"/rocksdb/" resolve after the merge,
# so setting fukuii.datadir here moves everything under it.
#
# The network is NOT passed as the launcher's positional argument (`fukuii etc`). App.scala's
# setNetworkConfig answers that argument by clearing config.file and loading the built-in
# conf/etc.conf resource instead, which would drop this file. Including the same profile from our
# file selects the same chain with our settings kept.
#
# Sync tiers (syncMode):
#   snap    — fukuii.sync.do-snap-sync = true, pruning.mode = basic. The ETC default. A node that
#             still holds only its genesis state waits up to sync.snap-sync.pow-snap-peer-wait (10 min)
#             for snap-capable peers, and with none it imports every block from genesis instead.
#   full    — do-snap-sync = false, pruning.mode = basic: imports and executes every block from
#             genesis, keeping recent state only (state.retention, 512 blocks on ETC).
#   archive — do-snap-sync = false, pruning.mode = archive: every block from genesis, with the state
#             of each one readable. do-snap-sync has to be false before the first start: an archive
#             that starts with SNAP has its history from the block the sync ended at, not from
#             genesis. NOT `--role archive`: that role is a follower that binds no p2p and runs no
#             sync (nodebuilder/RoleProfile.scala), so the instance runs the default role, ingest.
# Changing syncMode on an existing datadir: basic to archive starts a history at the current head,
# and archive to basic is refused at start unless state.archive.drop-history gives the history up
# (conf/base/pruning.conf).
#
# 1.0.0 changed the state layout. It refuses a datadir from 0.16 or earlier at start and leaves it
# unchanged: delete <datadir>/rocksdb (keep node.key and keystore/) and the node syncs again.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.etc.fukuii;
  inherit (cfg) instances;
  instanceList = lib.attrValues instances;

  jsonFormat = pkgs.formats.json { };

  # Upstream's BindPolicy refuses to start a plaintext listener on a non-loopback interface unless
  # its allow-insecure-bind is set. This is only the default of that opt-out: an address outside
  # these is taken as the operator's deliberate choice.
  isLoopback =
    addr:
    lib.elem addr [
      "127.0.0.1"
      "::1"
      "localhost"
    ];

  listenerOpts =
    {
      what,
      port,
      enableDefault,
    }:
    { config, ... }:
    {
      options = {
        enable = (lib.mkEnableOption what) // {
          default = enableDefault;
        };
        addr = lib.mkOption {
          type = lib.types.str;
          default = "127.0.0.1";
          description = "Bind address of the ${what}. Keep it on localhost unless a proxy fronts it.";
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = port;
          description = "Port of the ${what}.";
        };
        allowInsecureBind = lib.mkOption {
          type = lib.types.bool;
          default = !(isLoopback config.addr);
          defaultText = lib.literalExpression "addr is not 127.0.0.1, ::1 or localhost";
          description = ''
            allow-insecure-bind: serve plaintext on a non-loopback address. fukuii refuses to start
            without it (or TLS) when `addr` is not loopback; set false to get that refusal back.
          '';
        };
      };
    };

  instanceOpts =
    { name, ... }:
    {
      options = {
        package = lib.mkOption {
          type = lib.types.package;
          default = pkgs.callPackage ../../pkgs/fukuii-bin.nix {
            version = "1.0.1";
            hash = "sha256-G3lf2TvNsSuWXr/x2EzUqjjTGqUI5i/cE2ezmdnhd6g=";
          };
          defaultText = lib.literalExpression "pkgs.callPackage ../../pkgs/fukuii-bin.nix { version = …; hash = …; }";
          description = "The fukuii distribution to run (pkgs/fukuii-bin.nix).";
        };
        network = lib.mkOption {
          type = lib.types.enum [
            "classic"
            "mordor"
          ];
          default = "classic";
          description = "ETC network: the built-in profile conf/etc.conf (classic) or conf/mordor.conf.";
        };
        syncMode = lib.mkOption {
          type = lib.types.enum [
            "snap"
            "full"
            "archive"
          ];
          default = "snap";
          description = ''
            snap: SNAP sync, then follow (fukuii's ETC default). full: execute every block from genesis,
            pruned state. archive: execute every block from genesis and keep the state of each one. Choose
            it before the first start: an existing snap or full datadir switched to archive has old
            state only from that point on, and an archive is refused as snap or full.
          '';
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "fukuii";
          description = "System user the service runs as.";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = "fukuii";
          description = "System group the service runs as.";
        };
        datadir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/fukuii/${name}";
          defaultText = lib.literalExpression ''"/var/lib/fukuii/<name>"'';
          description = ''
            fukuii.datadir: RocksDB, node.key, logs/ and static-nodes.json live under it. May be on
            another mount.
          '';
        };
        port = lib.mkOption {
          type = lib.types.port;
          default = 30303;
          description = "p2p port (TCP for RLPx, UDP for discv4): server-address.port and discovery.port.";
        };
        openFirewall = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Open the p2p port (TCP+UDP) in the firewall.";
        };
        externalAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "203.0.113.7";
          description = ''
            Address advertised in the enode and to discovery (server-address.advertised-address and
            discovery.host). Setting it turns external-IP detection off. Upstream's detection has
            failed at start and advertised 127.0.0.1 (their B-562), so set it on any public node.
          '';
        };
        externalIpDetection = lib.mkOption {
          type = lib.types.enum [
            "none"
            "upnp"
            "full"
          ];
          default = "upnp";
          description = ''
            server-address.external-ip-detection when externalAddress is null. upnp asks the gateway;
            full adds STUN and HTTPS probes to third parties. Ignored when externalAddress is set.
          '';
        };
        upnpPortForwarding = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            network.automatic-port-forwarding (UPnP). Upstream defaults it on; off here, since
            openFirewall opens the port on a server and there is no gateway to ask.
          '';
        };
        maxOutgoingPeers = lib.mkOption {
          type = lib.types.ints.positive;
          default = 50;
          description = "network.peer.max-outgoing-peers. min-outgoing-peers (20) is lowered to it when smaller.";
        };
        maxIncomingPeers = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 30;
          description = "network.peer.max-incoming-peers.";
        };
        bootnodes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            enode URLs that REPLACE the profile's blockchains.<network>.bootstrap-nodes. Empty keeps
            the shipped list. DNS discovery (EIP-1459) runs either way.
          '';
        };
        staticNodes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "enode://<id>@127.0.0.1:30303" ];
          description = ''
            Always-connect peers. fukuii reads them only from <datadir>/static-nodes.json, so the unit
            writes that file before each start. An empty list leaves an existing file alone.
          '';
        };
        http = lib.mkOption {
          type = lib.types.submodule (listenerOpts {
            what = "the HTTP JSON-RPC server";
            port = 8546;
            enableDefault = false;
          });
          default = { };
          description = "network.rpc.http. 8546 is fukuii's own default HTTP port (WebSocket is 8552).";
        };
        httpApi = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "eth"
            "net"
            "web3"
            "fukuii"
          ];
          description = "network.rpc.http.apis: JSON-RPC namespaces served over HTTP (upstream's default set).";
        };
        metrics = lib.mkOption {
          type = lib.types.submodule (listenerOpts {
            what = "the Prometheus metrics endpoint (/metrics)";
            port = 13798;
            enableDefault = true;
          });
          default = { };
          description = "fukuii.metrics. Upstream defaults it off; on here, on localhost, like the other client modules.";
        };
        admin = lib.mkOption {
          type = lib.types.submodule (listenerOpts {
            what = "the admin endpoint (/health, /ready)";
            port = 8560;
            enableDefault = true;
          });
          default = { };
          description = "fukuii.admin. GET /health reports the node; /ready says ready once the head advances with peers and the sync lags the best peer by at most admin.ready-lag-blocks (64).";
        };
        logLevel = lib.mkOption {
          type = lib.types.nullOr (
            lib.types.enum [
              "ERROR"
              "WARN"
              "INFO"
              "DEBUG"
            ]
          );
          default = null;
          description = ''
            logging.logs-level (root logger). null keeps upstream's ERROR, under which logback.xml
            still logs lifecycle and sync status at INFO. Per-peer lines are DEBUG (upstream B-415).
          '';
        };
        jvm = {
          heapSize = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            example = "8g";
            description = "-Xmx. null keeps the launcher's 3g (conf/application.ini).";
          };
          options = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            example = [ "-XX:MaxDirectMemorySize=1g" ];
            description = "Extra JVM options, passed to the launcher as -J<option> after its own.";
          };
        };
        settings = lib.mkOption {
          inherit (jsonFormat) type;
          default = { };
          example = lib.literalExpression ''
            { fukuii.sync.snap-sync.snap-server-peers = [ "enode://…@10.0.0.2:30303" ]; }
          '';
          description = ''
            Free-form HOCON, rooted at the top (so fukuii keys go under `fukuii`, logging under
            `logging`), merged over what the typed options set. Wins over them, so do not use it for
            something a typed option covers: the unit's datadir and firewall follow the typed option.
          '';
        };
        extraArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Extra launcher arguments (escaped), e.g. -Dfukuii.<key>=<value>.";
        };
      };
    };

  chainKey = icfg: if icfg.network == "classic" then "etc" else icfg.network;

  listenerSettings = l: {
    enabled = l.enable;
    interface = l.addr;
    inherit (l) port;
    allow-insecure-bind = l.allowInsecureBind;
  };

  generatedSettings =
    icfg:
    {
      fukuii = {
        inherit (icfg) datadir;
        sync.do-snap-sync = icfg.syncMode == "snap";
        pruning.mode = if icfg.syncMode == "archive" then "archive" else "basic";
        network = {
          server-address = {
            inherit (icfg) port;
            advertised-address = icfg.externalAddress;
            external-ip-detection = if icfg.externalAddress != null then "none" else icfg.externalIpDetection;
          };
          automatic-port-forwarding = icfg.upnpPortForwarding;
          discovery = {
            inherit (icfg) port;
            host = icfg.externalAddress;
          };
          peer = {
            max-outgoing-peers = icfg.maxOutgoingPeers;
            max-incoming-peers = icfg.maxIncomingPeers;
            min-outgoing-peers = lib.min 20 icfg.maxOutgoingPeers;
          };
          rpc.http = listenerSettings icfg.http // {
            apis = lib.concatStringsSep "," icfg.httpApi;
          };
        };
        metrics = listenerSettings icfg.metrics;
        admin = listenerSettings icfg.admin;
      }
      // lib.optionalAttrs (icfg.bootnodes != [ ]) {
        blockchains.${chainKey icfg}.bootstrap-nodes = icfg.bootnodes;
      };
    }
    // lib.optionalAttrs (icfg.logLevel != null) { logging.logs-level = icfg.logLevel; };

  mkSettingsFile =
    name: icfg:
    jsonFormat.generate "fukuii-${name}-settings.json" (
      lib.recursiveUpdate (generatedSettings icfg) icfg.settings
    );

  mkConfigFile =
    name: icfg:
    pkgs.writeText "fukuii-${name}.conf" ''
      include classpath("conf/${chainKey icfg}.conf")
      include file("${mkSettingsFile name icfg}")
    '';

  mkStaticNodesFile =
    name: icfg: pkgs.writeText "fukuii-${name}-static-nodes.json" (builtins.toJSON icfg.staticNodes);

  launcherArgs =
    name: icfg:
    [
      "-Dconfig.file=${mkConfigFile name icfg}"
      # application.ini dumps the heap to /app/data/logs, a Docker path; one fixed file in the
      # datadir instead (the JVM does not overwrite it, so an OOM loop cannot fill the disk).
      "-J-XX:HeapDumpPath=${icfg.datadir}/logs/heapdump.hprof"
    ]
    ++ lib.optional (icfg.jvm.heapSize != null) "-J-Xmx${icfg.jvm.heapSize}"
    ++ map (o: "-J${o}") icfg.jvm.options
    ++ icfg.extraArgs;

  mkService = name: icfg: {
    description = "fukuii [${name}] (${icfg.network}, ${icfg.syncMode}) — ETC live node";
    wantedBy = [ "multi-user.target" ];
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    # The datadir may be a separate mount (e.g. /data).
    unitConfig.RequiresMountsFor = icfg.datadir;
    environment.HOME = icfg.datadir;
    preStart = lib.optionalString (icfg.staticNodes != [ ]) ''
      install -m 0640 ${mkStaticNodesFile name icfg} ${icfg.datadir}/static-nodes.json
    '';
    serviceConfig = {
      User = icfg.user;
      Group = icfg.group;
      ExecStart = "${lib.getExe icfg.package} ${lib.escapeShellArgs (launcherArgs name icfg)}";
      Restart = "on-failure";
      RestartSec = "30s";
      # fukuii catches SIGTERM and exits 0 after its shutdown sequence (about 16 s in a smoke run);
      # 143 is the JVM default should the signal land before that handler is installed.
      SuccessExitStatus = 143;
      TimeoutStopSec = "5min"; # graceful DB flush
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      # RocksDB and netty extract their JNI libraries to java.io.tmpdir (/tmp).
      PrivateTmp = true;
      ReadWritePaths = [ icfg.datadir ];
      ProtectKernelTunables = true;
      ProtectControlGroups = true;
      RestrictSUIDSGID = true;
      LimitNOFILE = 65536;
    };
  };

  p2pPorts = map (i: i.port) instanceList;
  tcpPortsOf =
    i:
    map (l: l.port) (
      lib.filter (l: l.enable) [
        i.http
        i.metrics
        i.admin
      ]
    );
  servicePorts = lib.concatMap tcpPortsOf instanceList;
  usedUsers = lib.unique (map (i: i.user) instanceList);
  usedGroups = lib.unique (map (i: i.group) instanceList);
in
{
  options.etc.fukuii.instances = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule instanceOpts);
    default = { };
    description = "fukuii node instances to run on this host.";
  };

  config = lib.mkIf (instances != { }) {
    assertions = [
      {
        assertion = lib.length p2pPorts == lib.length (lib.unique p2pPorts);
        message = "etc.fukuii: there are instances with the same p2p port on the same machine.";
      }
      {
        assertion = lib.length servicePorts == lib.length (lib.unique servicePorts);
        message = "etc.fukuii: there are instances (or listeners of one instance) with the same http/metrics/admin port on the same machine.";
      }
    ]
    ++ lib.mapAttrsToList (name: icfg: {
      # conf/base/txpool.conf: the node refuses to start below this.
      assertion = icfg.maxOutgoingPeers + icfg.maxIncomingPeers <= 1024;
      message = "etc.fukuii.instances.${name}: maxOutgoingPeers + maxIncomingPeers must not exceed txPool.flood-control.max-tracked-peers (1024).";
    }) instances;

    users.users = lib.genAttrs usedUsers (user: {
      isSystemUser = true;
      group = user;
      home = "/var/lib/fukuii";
      createHome = false;
      description = "fukuii nodes";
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
      name: icfg: lib.nameValuePair "fukuii-${name}" (mkService name icfg)
    ) instances;
  };
}
