# nodekeyFile: the node's p2p key, from a hex file outside the store, in every client module that
# took it from the datadir only. Retc and Nethermind normalize it at start into $RUNTIME_DIRECTORY
# (normalize-nodekey.nix; hex for Retc's --p2p-secret-key, raw bytes for Nethermind's
# --KeyStore.EnodeKeyFile); Besu forwards it to nodePrivateKeyFile; core-geth already had it.
# The key is never copied to the store, and unset nothing changes. Checked at evaluation time on
# x86_64-linux hosts; the clients are never built.
{
  pkgs,
  nixpkgs,
  self,
}:
let
  inherit (nixpkgs) lib;
  linux = nixpkgs.legacyPackages.x86_64-linux;
  # A path literal, as a deployment may pass one: it must reach the script as a path string, not
  # as a copy in the store.
  key = ./fixtures/genesis.json;
  keyText = toString key;

  host =
    module: option: instance:
    (nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        module
        {
          boot.isContainer = true;
          system.stateVersion = "25.11";
          etc.${option}.instances.t = instance;
        }
      ];
    }).config;
  service = config: unit: config.systemd.services.${unit}.serviceConfig;
  # The start script's text, with its string context kept.
  script =
    config: unit:
    let
      exec = (service config unit).ExecStart;
    in
    if lib.isDerivation exec then exec.text else exec;
  # True when the script carries a store copy of the key file.
  copiesKey =
    text: lib.any (p: lib.hasSuffix "-genesis.json" p) (lib.attrNames (builtins.getContext text));

  mining = {
    enable = true;
    etherbaseKeyFile = "/run/coinbase";
  };
  retc = extra: host self.nixosModules.retc "retc" ({ package = linux.hello; } // extra);
  nmPkg = linux.callPackage ../pkgs/nethermind-etc-bin.nix {
    version = "1.39.1.1";
    hash = lib.fakeHash;
  };
  nethermind = extra: host self.nixosModules.nethermind "nethermind" ({ package = nmPkg; } // extra);
  besu =
    extra:
    host self.nixosModules.besu "besu" (
      {
        package = linux.hello;
        p2pHost = "127.0.0.1";
      }
      // extra
    );

  retcKey = retc { nodekeyFile = key; };
  retcKeyMining = retc {
    nodekeyFile = key;
    inherit mining;
  };
  nmKey = nethermind { nodekeyFile = key; };
  nmKeyMining = nethermind {
    nodekeyFile = key;
    mining = {
      enable = true;
      coinbaseKeyFile = "/run/coinbase";
    };
  };
  nmUnset = nethermind { };
  besuKey = besu { nodekeyFile = key; };

  has = needle: text: lib.hasInfix needle (builtins.unsafeDiscardStringContext text);
  retcText = script retcKey "retc-t";
  retcMiningText = script retcKeyMining "retc-t";
  nmText = script nmKey "nethermind-t";
  nmMiningText = script nmKeyMining "nethermind-t";

  cases = {
    retc-normalizes = has "normalize-nodekey ${lib.escapeShellArg keyText} \"$RUNTIME_DIRECTORY/nodekey\" hex" retcText;
    retc-flag = has "--p2p-secret-key \"$RUNTIME_DIRECTORY/nodekey\"" retcText;
    retc-runtime-dir =
      (service retcKey "retc-t").RuntimeDirectory or null == "retc-t"
      && (service retcKey "retc-t").RuntimeDirectoryMode or null == "0700";
    retc-no-store-copy = !(copiesKey retcText);
    retc-mining-both = has "--miner.etherbase" retcMiningText && has "--p2p-secret-key" retcMiningText;
    retc-unset = !(has "--p2p-secret-key" (script (retc { }) "retc-t"));
    retc-unset-no-runtime-dir = !((service (retc { }) "retc-t") ? RuntimeDirectory);

    nethermind-normalizes = has "normalize-nodekey ${lib.escapeShellArg keyText} \"$RUNTIME_DIRECTORY/node.key\" binary" nmText;
    nethermind-flag = has "--KeyStore.EnodeKeyFile \"$RUNTIME_DIRECTORY/node.key\"" nmText;
    nethermind-runtime-dir =
      (service nmKey "nethermind-t").RuntimeDirectory or null == "nethermind-t"
      && (service nmKey "nethermind-t").RuntimeDirectoryMode or null == "0700";
    nethermind-no-store-copy = !(copiesKey nmText);
    nethermind-mining-both =
      has "COINBASE_ADDRESS" nmMiningText && has "--KeyStore.EnodeKeyFile" nmMiningText;
    nethermind-unset = !(has "normalize-nodekey" (script nmUnset "nethermind-t"));
    nethermind-unset-no-runtime-dir = !((service nmUnset "nethermind-t") ? RuntimeDirectory);

    besu-forwards = besuKey.etc.besu.instances.t.nodePrivateKeyFile == keyText;
    besu-renders = has "--config-file=" (script besuKey "besu-t");
    # The key reaches Besu through nodePrivateKeyFile, so that is the value to check.
    besu-no-store-copy = !(copiesKey besuKey.etc.besu.instances.t.nodePrivateKeyFile);
    besu-default-unchanged =
      (besu { }).etc.besu.instances.t.nodePrivateKeyFile == "/var/lib/besu/t/key";
  };

  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) cases);
in
pkgs.runCommand "nodekey-file" { inherit failed; } ''
  if [ -n "$failed" ]; then
    echo "nodekey-file failed: $failed" >&2
    exit 1
  fi
  touch $out
''
