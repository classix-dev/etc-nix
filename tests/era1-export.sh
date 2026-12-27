# Runs era1-export.sh against a directory as destination, with stubs for geth and systemctl.
set -euo pipefail
script=$1
t=$(mktemp -d)
mkdir -p "$t/bin" "$t/run" "$t/node"
echo id >"$t/id"
echo key >"$t/key"

cat >"$t/bin/geth" <<'S'
#!/usr/bin/env bash
if [[ $1 == attach ]]; then cat "$DATADIR/head"; exit; fi
[[ $(cat "$DATADIR/state") == stop ]] || { echo "database locked" >&2; exit 1; }
[[ ${FAIL_EXPORT:-} ]] && exit 1
dir=$4 first=$5 last=$6
for ((e = first / 8192; e <= last / 8192; e++)); do
  p=$dir/unknown-$(printf %05d "$e")
  echo "epoch $e" >"$p-00000000.era1"
  mv "$p-00000000.era1" "$p-$(printf %08x "$((e + 4096))").era1"
done
S
cat >"$t/bin/systemctl" <<'S'
#!/usr/bin/env bash
echo "$1" >"$DATADIR/state"
echo "$1" >>"$DATADIR/log"
S
cat >"$t/bin/runuser" <<'S'
#!/usr/bin/env bash
shift 3
exec "$@"
S
sed -i "1s|.*|#!$BASH|" "$t"/bin/*
chmod +x "$t"/bin/*
export PATH=$t/bin:$PATH

export DATADIR=$t/node NETWORK=classic SERVICE=node.service STAGING=$t/staging CONFIRMATIONS=100
export RUNTIME_DIRECTORY=$t/run DEST=$t/dest R2_KEY_ID_FILE=$t/id R2_SECRET_FILE=$t/key POLL=0
export RCLONE_CONFIG=/dev/null GETH_USER GETH_GROUP
GETH_USER=$(id -u) GETH_GROUP=$(id -g)

fail() {
  echo "FAIL: $*" >&2
  exit 1
}
# Sets the head, runs an export and says whether it stopped the node.
run() {
  echo "$1" >"$DATADIR/head"
  : >"$DATADIR/log"
  echo start >"$DATADIR/state"
  status=0
  bash "$script" run || status=$?
  bash "$script" restore
  [[ $(cat "$DATADIR/state") == start ]] || fail "the node was left stopped"
  touched=$(grep -c stop "$DATADIR/log" || true)
}
epochs() { find "$t/dest" -name 'classic-*.era1' | wc -l; }
# Line N+1 of checksums.txt is the checksum of epoch N, for every epoch and nothing else.
in_step() {
  local want
  want=$(find "$t/dest" -name 'classic-*.era1' | sort | while read -r f; do
    s=$(sha256sum "$f")
    echo "0x${s%% *}"
  done)
  [[ $(cat "$t/dest/checksums.txt") == "$want" ]] || fail "$1: checksums.txt is out of step"
}

run 40000
((status != 0 && touched == 0)) || fail "a failed listing must stop the run before the node"

mkdir "$t/dest"
run 8200
((status == 0 && touched == 0)) || fail "an epoch without confirmations is not complete"

run 40000
((status == 0 && touched == 1 && $(epochs) == 4)) || fail "first export"
in_step "first export"

run 40000
((status == 0 && touched == 0)) || fail "nothing new must not stop the node"

FAIL_EXPORT=1 run 60000
((status != 0 && $(epochs) == 4)) || fail "a failed geth export must fail the run"

run 60000
((status == 0 && touched == 1 && $(epochs) == 7)) || fail "incremental export"
in_step "incremental export"

printf %s "$(head -n5 "$t/dest/checksums.txt")" >"$t/c" && cp "$t/c" "$t/dest/checksums.txt"
run 60000
((status == 0 && touched == 0)) || fail "missing last checksums"
in_step "missing last checksums"

cp "$t/dest/checksums.txt" "$t/good"
printf %s "$(sed 3d "$t/good")" >"$t/dest/checksums.txt"
run 80000
((status != 0 && touched == 0 && $(epochs) == 7)) || fail "a shifted checksums.txt must stop the run"
cp "$t/good" "$t/dest/checksums.txt"

rm "$t"/dest/classic-00002-*
run 80000
((status != 0 && touched == 0)) || fail "a missing epoch must stop the run"
echo passed
