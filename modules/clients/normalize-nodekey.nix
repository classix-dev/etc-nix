# Normalizes a node key file for a client at service start: strips whitespace and an 0x prefix,
# requires exactly 64 hex characters, and writes the key owner-only (umask 077) as hex or as the 32
# raw bytes. A missing or malformed file fails the start, so a client never falls back to a key of
# its own. Shared by the Nethermind and Retc modules (nodekeyFile).
#
# Usage: normalize-nodekey <key file> <output> <hex|binary>
{ pkgs }:
pkgs.writeShellScript "normalize-nodekey" ''
  set -eu
  in=$1
  out=$2
  format=$3
  key=$(${pkgs.coreutils}/bin/tr -d ' \t\r\n' < "$in")
  key=''${key#0[xX]}
  case "$key" in
    *[!0-9a-fA-F]*)
      echo "nodekeyFile $in: not a hex key" >&2
      exit 1
      ;;
  esac
  if [ ''${#key} -ne 64 ]; then
    echo "nodekeyFile $in: want 64 hex characters, found ''${#key}" >&2
    exit 1
  fi
  umask 077
  case "$format" in
    binary) printf '%s' "$key" | ${pkgs.xxd}/bin/xxd -r -p > "$out" ;;
    hex) printf '%s' "$key" > "$out" ;;
    *)
      echo "normalize-nodekey: unknown format $format" >&2
      exit 1
      ;;
  esac
''
