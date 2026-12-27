# Publishes a core-geth node's new Era1 epochs; era1-export.nix sets the variables.
#
#   era1-export run      export and upload what the destination lacks
#   era1-export restore  start the node again if a run left it stopped (ExecStopPost)
#
# The destination is the only state. Line N+1 of its checksums.txt is the sha256 of epoch N, which
# is what `geth import-history` and Nethermind's Era import read, so the two must stay in step.
# Everything that can fail without the node is checked before stopping it.
set -euo pipefail
export LC_ALL=C

STEP=8192
stopped=$RUNTIME_DIRECTORY/node-stopped

log() { echo "[era1-export:$NETWORK] $*"; }
die() {
  log "$*" >&2
  exit 1
}

if [[ ${1:-run} == restore ]]; then
  if [[ -e $stopped ]]; then
    systemctl start --no-block "$SERVICE"
    rm -f "$stopped"
  fi
  exit 0
fi

RCLONE_CONFIG_R2_ACCESS_KEY_ID=$(<"$R2_KEY_ID_FILE")
RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=$(<"$R2_SECRET_FILE")
export RCLONE_CONFIG_R2_ACCESS_KEY_ID RCLONE_CONFIG_R2_SECRET_ACCESS_KEY

head=$(geth attach --exec 'eth.blockNumber' "$DATADIR/geth.ipc" | tr -d '[:space:]') ||
  die "cannot reach the node at $DATADIR/geth.ipc"
[[ $head =~ ^[0-9]+$ ]] || die "unexpected head: $head"
# An archive is never rewritten, so an epoch is exported only once its last block is buried.
complete=$(((head + 1 - CONFIRMATIONS) / STEP))
if ((complete <= 0)); then
  log "no complete epoch yet (head $head)"
  exit 0
fi

# A failed listing must not pass for an empty destination: that would export the whole chain again.
listing=$(rclone lsf --files-only "$DEST") || die "cannot list $DEST"
declare -A files=()
published=0
while IFS= read -r f; do
  [[ $f =~ ^$NETWORK-([0-9]+)-[0-9a-f]+\.era1$ ]] || continue
  epoch=$((10#${BASH_REMATCH[1]}))
  [[ -z ${files[$epoch]:-} ]] || die "two files for epoch $epoch: ${files[$epoch]} and $f"
  files[$epoch]=$f
  published=$((published + 1))
done <<<"$listing"
for ((e = 0; e < published; e++)); do
  [[ -n ${files[$e]:-} ]] || die "$DEST has $published epochs but not epoch $e"
done

rm -rf "$STAGING"
install -d -m 0770 -o "$GETH_USER" -g "$GETH_GROUP" "$STAGING"
work=$RUNTIME_DIRECTORY/checksums.txt
: >"$work"
if grep -qxF checksums.txt <<<"$listing"; then
  rclone cat "$DEST/checksums.txt" >"$work" || die "cannot read $DEST/checksums.txt"
  # geth writes the file without a trailing newline.
  [[ ! -s $work || -z $(tail -c1 "$work") ]] || echo >>"$work"
fi

remote_sum() {
  local sum
  sum=$(rclone cat "$DEST/$1" | sha256sum) || die "cannot read $DEST/$1"
  echo "0x${sum%% *}"
}
# geth has the format too: no newline after the last line.
publish_checksums() {
  printf %s "$(<"$work")" | rclone rcat "$DEST/checksums.txt"
}

lines=$(wc -l <"$work")
((lines <= published)) || die "checksums.txt has $lines lines for $published epochs"
if ((lines > 0)) && [[ $(tail -n1 "$work") != "$(remote_sum "${files[$((lines - 1))]}")" ]]; then
  die "line $lines of checksums.txt is not the checksum of ${files[$((lines - 1))]}; rebuild the file"
fi
# A run cut between an upload and its checksum leaves lines missing at the end.
if ((lines < published)); then
  log "adding the checksums of epochs $lines..$((published - 1))"
  for ((e = lines; e < published; e++)); do
    remote_sum "${files[$e]}" >>"$work"
  done
  publish_checksums
fi

if ((published >= complete)); then
  log "up to date: epochs 0..$((published - 1)) (head $head)"
  exit 0
fi

# Uploads finished epochs in order. geth writes an epoch as <name>-<epoch>-00000000.era1 and renames
# it with its root when done; core-geth doesn't know the name of chains 61 and 63 and uses `unknown`.
next=$published
listed=$published # epochs in the published checksums.txt
drain() {
  local f sum base
  while :; do
    f=$(find "$STAGING" -name "*-$(printf %05d "$next")-*.era1" ! -name '*-00000000.era1')
    [[ -n $f ]] || break
    base=${f##*/}
    sum=$(sha256sum "$f") || return 1
    rclone copyto "$f" "$DEST/$NETWORK-${base#*-}" || return 1
    echo "0x${sum%% *}" >>"$work"
    rm -f "$f"
    next=$((next + 1))
  done
  if ((next > listed)); then
    publish_checksums || return 1
    listed=$next
  fi
}

log "exporting epochs $published..$((complete - 1)) (head $head), $SERVICE stops meanwhile"
touch "$stopped"
systemctl stop "$SERVICE"

# As the node's user, so that whatever geth touches in the datadir keeps its owner.
runuser -u "$GETH_USER" -- geth --datadir "$DATADIR" export-history \
  "$STAGING" $((published * STEP)) $((complete * STEP - 1)) &
export_pid=$!
while kill -0 "$export_pid" 2>/dev/null; do
  drain || log "upload failed, retrying"
  sleep "${POLL:-5}"
done
wait "$export_pid" || die "geth export-history failed"

# The database is free again; the last uploads don't need the node down.
systemctl start --no-block "$SERVICE"
rm -f "$stopped"

drain || die "upload failed"
((next == complete)) || die "geth left epoch $next out"
rm -rf "$STAGING"
log "done: epochs 0..$((complete - 1))"
