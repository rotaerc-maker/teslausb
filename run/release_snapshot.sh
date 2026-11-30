#!/bin/bash -eu

# log is a function exported by archiveloop; auto.teslausb calls this without it
type log > /dev/null 2>&1 || log () { echo "$*"; }

NAME=$(basename "$1")

if [[ "$NAME" != snap-* ]]
then
  log "invalid snapshot name"
  exit
fi

log "releasing snapshot $1"
IMAGE="/backingfiles/snapshots/$NAME/snap.bin"
umount "$IMAGE" || true

# Delete the links first, so a power cut can't leave links pointing into a
# snapshot that is gone.
# delete all obsolete links
find /mutable/TeslaCam/ -lname "*/${NAME}/*" -delete || true

# delete all Sentry, saved and recent folders that are now empty
find /mutable/TeslaCam/ -mindepth 2 -depth -type d -empty -exec rmdir "{}" \; || true

sync -f /mutable || true

# delete the snapshot folders
rm -rf "/backingfiles/snapshots/$NAME"
