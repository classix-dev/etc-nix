# Derives the miner etherbase ADDRESS from a private-key file at service start, so the coinbase
# flag always matches the sops-provisioned key: single source of truth, no hardcoded address.
# Shared by the core-geth, Nethermind and Retc modules.
{ pkgs }:
pkgs.writeShellScript "derive-etherbase" ''
  exec ${
    pkgs.python3.withPackages (
      ps: with ps; [
        eth-keys
        eth-hash
        pycryptodome
        pydantic
      ]
    )
  }/bin/python3 ${./derive-etherbase.py} "$@"
''
