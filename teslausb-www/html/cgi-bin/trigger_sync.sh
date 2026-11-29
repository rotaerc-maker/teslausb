#!/bin/bash

# Ask archiveloop for a re-check now: same as the periodic one (a clip still
# being written is held back, the drive stays connected to the car). As root,
# so archiveloop (root) can remove the file under fs.protected_regular.
# /tmp/archive_is_unreachable (run/force_sync.sh) still forces a full cycle.
sudo -n touch /tmp/archive_recheck_now

"$(dirname "$0")/reload.sh" "Checking for new clips"
