#!/bin/bash

if [ -e "/sys/kernel/config/usb_gadget/teslausb/" ]
then
  sudo /root/bin/disable_gadget.sh
else
  # Drop this UI's own automounts first, so they don't block the check below.
  # One that is busy (an upload) stays mounted and keeps the button refused.
  sudo -n umount /var/www/html/fs/Music /var/www/html/fs/LightShow /var/www/html/fs/Boombox &> /dev/null
  # Don't give the car an image the Pi still has open (fsck, clean, music sync).
  # Snapshots loop snap.bin, so they don't count here.
  for i in /backingfiles/*_disk.bin
  do
    if sudo -n losetup -j "$i" | grep -q .
    then
      cat << EOF
HTTP/1.0 409 Conflict
Status: 409 Conflict
Content-type: application/json

EOF
      exit 0
    fi
  done
  sudo /root/bin/enable_gadget.sh
fi

cat << EOF
HTTP/1.0 200 OK
Content-type: application/json

EOF
