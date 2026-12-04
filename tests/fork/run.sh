#!/bin/bash -eu
# shellcheck disable=SC2034,SC2317  # read or called only by code loaded with eval
#
# Tests for the fork's changes. No root, no Pi: functions are pulled out of
# the scripts and run against fake files. Run: bash tests/fork/run.sh

cd "$(dirname "$0")/../.."
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0

function check () {
  local name=$1 want=$2 got=$3
  if [ "$want" = "$got" ]
  then
    echo "ok    $name"
  else
    echo "FAIL  $name: want '$want', got '$got'"
    fails=$((fails + 1))
  fi
}

# Pull one function out of a script, with paths moved into $T.
function extract () {
  sed -n "/^function $2 /,/^}/p" "$1" | sed "s#/tmp/#$T/#g; s#/backingfiles/snapshots#$T/snapshots#g; s#/proc/uptime#$T/uptime#g"
}

function log () { echo "$*" >> "$T/log"; }

for f in sortfile prunefile hold_unsettled_files cam_clean_wanted wait_for_archive_to_be_unreachable
do
  eval "$(extract run/archiveloop "$f")"
done
eval "$(sed -n '/^function readable/,/^}/p' run/temperature_monitor)"
FREE_CRITICAL=10000000000
FREE_EMERGENCY=5000000000

# --- temperature display
check "readable 45050" "45.0°C" "$(readable 45050)"
check "readable 45678" "45.6°C" "$(readable 45678)"

# --- hold_unsettled_files: new or changed files since the previous snapshot are held
mkdir -p "$T/snapshots/snap-000001" "$T/snapshots/snap-000002"
printf '%s\n' "100 TeslaCam/SavedClips/E1/a.mp4" "200 TeslaCam/RecentClips/2026-11-28_10-00-00-front.mp4" \
  > "$T/snapshots/snap-000001/snap.bin.toc"
printf '%s\n' "100 TeslaCam/SavedClips/E1/a.mp4" "200 TeslaCam/RecentClips/2026-11-28_10-00-00-front.mp4" \
  "300 TeslaCam/SentryClips/E2/b.mp4" "400 TeslaCam/RecentClips/2026-11-28_11-00-00-front.mp4" \
  > "$T/snapshots/snap-000002/snap.bin.toc"
printf '%s\n' "SavedClips/E1/a.mp4" "SentryClips/E2/b.mp4" "RecentClips/2026-11-28/2026-11-28_10-00-00-front.mp4" \
  "RecentClips/2026-11-28/2026-11-28_11-00-00-front.mp4" > "$T/list"
RECHECK_SOON=false
hold_unsettled_files "$T/list"
check "settled files stay" "RecentClips/2026-11-28/2026-11-28_10-00-00-front.mp4 SavedClips/E1/a.mp4" "$(tr '\n' ' ' < "$T/list" | sed 's/ $//')"
check "event held, re-check soon" "true" "$RECHECK_SOON"

printf '%s\n' "RecentClips/2026-11-28/2026-11-28_11-00-00-front.mp4" > "$T/list"
RECHECK_SOON=false
hold_unsettled_files "$T/list"
check "recent clip held, no early re-check" "0 false" "$(wc -l < "$T/list") $RECHECK_SOON"

# --- the hold runs on arrival cycles too (SETTLE_CHECK=true, RECHECK=false)
# shellcheck disable=SC2016  # a sed pattern, $ is literal
gate_block=$(sed -n '/^  if \[ "\$SETTLE_CHECK" = true \]/,/^  fi/p' run/archiveloop)
printf '%s\n' "SentryClips/E2/b.mp4" "SavedClips/E1/a.mp4" > "$T/list"
sentrylist=$T/list RECHECK=false SETTLE_CHECK=true RECHECK_SOON=false
eval "$gate_block"
check "arrival cycle holds" "SavedClips/E1/a.mp4 true" "$(tr '\n' ' ' < "$T/list" | sed 's/ $//') $RECHECK_SOON"

# --- baseline: a snapshot only seconds older than the newest is skipped
mkdir -p "$T/snapshots/snap-000003"
cp "$T/snapshots/snap-000002/snap.bin.toc" "$T/snapshots/snap-000003/snap.bin.toc"
touch -d '600 seconds ago' "$T/snapshots/snap-000001/snap.bin.toc"
touch -d '10 seconds ago' "$T/snapshots/snap-000002/snap.bin.toc"
printf '%s\n' "SentryClips/E2/b.mp4" > "$T/list"
RECHECK_SOON=false
hold_unsettled_files "$T/list"
check "baseline skips a snapshot seconds older" "0 true" "$(wc -l < "$T/list") $RECHECK_SOON"
mkdir -p "$T/snapshots/snap-000004"
cp "$T/snapshots/snap-000002/snap.bin.toc" "$T/snapshots/snap-000004/snap.bin.toc"
touch -d '900 seconds ago' "$T/snapshots/snap-000001/snap.bin.toc"
touch -d '600 seconds ago' "$T/snapshots/snap-000002/snap.bin.toc"
touch -d '10 seconds ago' "$T/snapshots/snap-000003/snap.bin.toc"
printf '%s\n' "SentryClips/E2/b.mp4" > "$T/list"
RECHECK_SOON=false
hold_unsettled_files "$T/list"
check "baseline is the newest one old enough" "1 false" "$(wc -l < "$T/list") $RECHECK_SOON"
for s in 1:30 2:20 3:10; do touch -d "${s#*:} seconds ago" "$T/snapshots/snap-00000${s%:*}/snap.bin.toc"; done
hold_unsettled_files "$T/list"
check "none old enough: the oldest is the baseline" "0" "$(wc -l < "$T/list")"
rm -rf "$T/snapshots/snap-000003" "$T/snapshots/snap-000004"

# --- cam_clean_wanted decision table
function newest_snapshot_toc () { echo "$T/snapshots/snap-000002/snap.bin.toc"; }
function cam_free_bytes_in_snapshot () { echo "$FREE"; }
function car_is_recording () { [ "$RECORDING" = true ]; }
function gate () {
  FREE=$1 RECORDING=$2 RECHECK=$3 BOOT_CYCLE=$4
  if cam_clean_wanted; then echo clean; else echo skip; fi
}
echo 0.00 > "$T/uptime"
rm -f "$T/last_clean_time" "$T/last_clean_snapshot"
check "very low space cleans while recording" clean "$(gate 4000000000 true true false)"
check "low space waits while recording" skip "$(gate 8000000000 true true false)"
check "low space cleans when the car is idle" clean "$(gate 8000000000 false true false)"
check "low space on arrival cleans while recording" clean "$(gate 8000000000 true false false)"
check "re-check skips" skip "$(gate 30000000000 false true false)"
check "boot cycle skips" skip "$(gate 30000000000 false false true)"
check "recording skips" skip "$(gate 30000000000 true false false)"
check "arrival, car idle, cleans" clean "$(gate 30000000000 false false false)"
echo 100.00 > "$T/last_clean_time"
echo 200.00 > "$T/uptime"
check "cleaned 100 s ago skips" skip "$(gate 30000000000 false false false)"
newest_snapshot_toc > "$T/last_clean_snapshot"
check "no new snapshot since clean skips" skip "$(gate 5000000000 false false false)"

# --- wait_for_archive_to_be_unreachable: periodic re-check deadline
function retry () { true; }
function sleep () { local u; read -r -d . u < "$T/uptime" || true; echo "$((u + 1)).00" > "$T/uptime"; }
echo 1000.00 > "$T/uptime"
ARCHIVE_RECHECK_MINUTES=2 RECHECK_SOON=false
wait_for_archive_to_be_unreachable
check "re-check after 2 min" "true 1120" "$RECHECK $(cut -d. -f1 "$T/uptime")"
echo 1000.00 > "$T/uptime"
ARCHIVE_RECHECK_MINUTES=60 RECHECK_SOON=true
wait_for_archive_to_be_unreachable
check "re-check soon after 5 min" "true 1300" "$RECHECK $(cut -d. -f1 "$T/uptime")"
echo 1000.00 > "$T/uptime"
touch "$T/archive_recheck_now"
ARCHIVE_RECHECK_MINUTES=60 RECHECK_SOON=false
wait_for_archive_to_be_unreachable
check "web request: re-check at once, flag gone" "true 1000 no" "$RECHECK $(cut -d. -f1 "$T/uptime") $([ -e "$T/archive_recheck_now" ] && echo yes || echo no)"
echo 1000.00 > "$T/uptime"
touch "$T/archive_recheck_now"
ARCHIVE_RECHECK_MINUTES=0
wait_for_archive_to_be_unreachable
check "web request works with the timer off" "true 1000" "$RECHECK $(cut -d. -f1 "$T/uptime")"
echo 1000.00 > "$T/uptime"
ARCHIVE_RECHECK_MINUTES=0 RECHECK_SOON=true
wait_for_archive_to_be_unreachable
check "held clips followed up in 5 min with the timer off" "true 1300" "$RECHECK $(cut -d. -f1 "$T/uptime")"
echo 1000.00 > "$T/uptime"
touch "$T/archive_recheck_now" "$T/archive_is_unreachable"
ARCHIVE_RECHECK_MINUTES=60
wait_for_archive_to_be_unreachable
check "forced full cycle wins over a web request" "false yes" "$RECHECK $([ -e "$T/archive_recheck_now" ] && echo yes || echo no)"
rm -f "$T/archive_recheck_now"
probes=0
function retry () { probes=$((probes + 1)); }
echo 1000.00 > "$T/uptime"
ARCHIVE_RECHECK_MINUTES=2 RECHECK_SOON=false
wait_for_archive_to_be_unreachable
check "archive probed every 30 s" "5" "$probes"
function retry () { true; }
unset -f sleep

# --- send-push-message: returns at once, logs the failure, token not on argv
export LOG_FILE=$T/push.log
function log () { echo "$*" >> "$LOG_FILE"; }
export -f log
start=$SECONDS
NTFY_ENABLED=true NTFY_URL=http://10.255.255.1:2586/t NTFY_TOKEN=tk_fakefaketoken \
  bash run/send-push-message "title" "message" start
check "push returns at once" 1 $((SECONDS - start <= 1))
command sleep 1
check "token not on any command line" 0 "$(pgrep -fc tk_fakefaketoken || true)"
for _ in $(seq 1 15); do grep -q "ntfy message failed" "$LOG_FILE" && break; command sleep 1; done
check "push failure logged" "ntfy message failed (HTTP 000)." "$(grep -o 'ntfy message failed.*' "$LOG_FILE")"

# --- cifs archive-clips.sh: an rsync error doesn't leave the connection monitor running
mkdir -p "$T/bin" "$T/arch"
printf '#!/bin/sh\nexit 0\n' > "$T/reach"
printf '#!/bin/sh\nexit 23\n' > "$T/bin/rsync"
chmod +x "$T/reach" "$T/bin/rsync"
sed "s#/tmp/#$T/#g; s#/root/bin/archive-is-reachable.sh#$T/reach#" run/cifs_archive/archive-clips.sh > "$T/archive-clips.sh"
rc=0
PATH="$T/bin:$PATH" ARCHIVE_SERVER=nas ARCHIVE_MOUNT=$T/arch bash "$T/archive-clips.sh" "$T" "$T/list" 2> /dev/null || rc=$?
command sleep 1
check "rsync error: exit 1, monitor gone" "1 0" "$rc $(pgrep -fc "$T/archive-clips.sh" || true)"
pkill -f "$T/archive-clips.sh" || true

echo
if [ "$fails" -eq 0 ]
then
  echo "all passed"
else
  echo "$fails failed"
  exit 1
fi
