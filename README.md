# teslausb

## About this fork

This is a fork of [marcone/teslausb](https://github.com/marcone/teslausb) (branch `main-dev`, up to its last commit `fb4ed15` of May 2026). Branch `cq` holds the changes below, and `main-dev` here is the same commit. Everything else works as upstream, and the rest of this README is upstream's.

### What's new

Uploads and the USB drive:

- **Periodic upload without disconnecting the drive:** set `ARCHIVE_RECHECK_MINUTES` (for example 10) and teslausb looks for new clips every N minutes while the archive server stays reachable, for example on an always-on phone hotspot. A re-check never disconnects the drive from the car, and it holds back clips the car may still be writing until the next run. 0 (the default) keeps upstream's behavior.
- **Clean-up only when needed:** the clean-up after an upload disconnects the drive from the car for a moment, so it runs only when you arrive at the archive server and the car isn't recording, or when the camera drive has less than 10 GB free; then it frees space up to 40 GB. On a periodic re-check, when the car may be driving, a low-space clean waits while the car is recording (the next re-check tries again) unless less than 5 GB is free, so the car never runs out of space. Periodic re-checks skip it otherwise, and the second clean right after boot is gone, so there's no gap at the start of a drive.
- **Fewer disconnects, safer uploads:** the music sync runs at most once per boot and only while the car isn't recording; the start-up disk check never runs on an image the car is using; a failed upload retries after 5 minutes.
- **Notifications never hold up an upload:** they are sent in the background with timeouts, empty cycles send no temperature message, and the temperature shows correctly.
- **Safer upgrades:** if a step of `setup-teslausb upgrade` fails, the Pi reboots so the car gets its drive back.

Web UI:

- **Restyled dashboard,** with an "Upload new clips now" button that starts a re-check at once.
- **Upload status:** while clips upload, Tools > Status shows a tile with a progress bar, for example "Uploading 38 / 120 clips · 2.1 GB / 6.8 GB · 4.5 MB/s · about 17 min left". It hides when the upload ends. Works with CIFS, NFS and rsync archives. On CIFS the speed counts only what is written to the archive share, so other Wi-Fi traffic doesn't inflate it; on NFS and rsync it is worked out from the finished clips, so it moves in steps of one clip.
- **Viewer:**
  - four layouts (front over rear, four cameras, mobile, six cameras with the pillars), each downloading only the cameras it shows, and a data saver mode that loads one camera at a time for slow links;
  - car status read from the clips' own data: Autopilot state (FSD, Autosteer, TACC or manual), gear, speed, steering angle, blinkers, brake and accelerator;
  - a live map of the drive from the clips' GPS (Leaflet with OpenStreetMap tiles, which your browser loads from the internet);
  - all cameras kept at the same second: a camera that drifts is brought back in line, and one that is buffering holds the others;
  - "Jump to event" plays a Saved or Sentry event from 10 seconds before the moment it was saved.
- **Lighter and safer:** no root diagnostics run when the page loads, and the separate Vue UI is not installed. The login stays optional, as upstream: set `WEB_USERNAME` and `WEB_PASSWORD`, then run `/root/bin/web-login` to turn it on without a full setup run.
- **CI:** ShellCheck and tests on every push.

### Switching from marcone/teslausb

Before you start:

- You need a finished teslausb install with snapshots on (the default). With `SNAPSHOTS_ENABLED=false`, setup uses upstream's `no-snapshots` branch, which this fork doesn't have.
- The upgrade downloads packages and this repo, takes the drive away from the car for a few minutes and reboots the Pi. Do it at home on Wi-Fi, with the car parked and not recording.

On the Pi, as root (`sudo -i`):

```bash
/root/bin/remountfs_rw
cp /root/teslausb_setup_variables.conf /root/teslausb_setup_variables.conf.upstream
printf '%s\n' 'export REPO=rotaerc-maker' 'export BRANCH=cq' >> /root/teslausb_setup_variables.conf
setsid nohup /root/bin/setup-teslausb upgrade > /mutable/upgrade.log 2>&1 < /dev/null &
tail -f /mutable/upgrade.log
```

The upgrade runs detached, so a dropped SSH connection doesn't stop it halfway. It reboots the Pi by itself when it's done (the log stops there). After the reboot, the web page shows the new dashboard (with the upload tile under Tools > Status during an upload), and the Viewer has the layouts, car status and Jump to event. Later upgrades (`/root/bin/setup-teslausb upgrade`) keep pulling from this fork.

If the log ends with an error instead of a reboot, the car has no drive until the Pi restarts: run `reboot`. Your clips and settings are untouched. Fix the cause (usually no internet), then run the `setsid` line again.

Optional, to look for new clips every 10 minutes while the archive server is reachable: add `export ARCHIVE_RECHECK_MINUTES=10` to the same file (after `/root/bin/remountfs_rw`), then reboot or run `systemctl restart teslausb` while the car isn't recording.

### Going back to marcone/teslausb

As root on the Pi, put the old settings file back (or delete the two `export REPO=rotaerc-maker` and `export BRANCH=cq` lines) and upgrade again:

```bash
/root/bin/remountfs_rw
cp /root/teslausb_setup_variables.conf.upstream /root/teslausb_setup_variables.conf
setsid nohup /root/bin/setup-teslausb upgrade > /mutable/upgrade.log 2>&1 < /dev/null &
tail -f /mutable/upgrade.log
```

The Pi then runs upstream's `main-dev` again. Your clips, music and settings are not touched either way. Upstream ignores `ARCHIVE_RECHECK_MINUTES` if you added it. A few harmless leftovers stay: `/root/bin/web-login`, `/etc/nginx/teslausb-web.conf` (no longer read) and `fsck.repair=yes` in the boot command line.

## Intro

Raspberry Pi and other [SBCs](## "Single Board Computers") can emulate a USB drive, so can act as a drive for your Tesla to write dashcam footage to. Because the SBC has full access to the emulated drive, it can:

- automatically copy the recordings to an archive server when you get home
- hold both dashcam recordings and music files
- automatically repair filesystem corruption produced by the Tesla's current failure to properly dismount the USB drives before cutting power to the USB ports
- serve up a web UI to view or download the recordings
- retain more than one hour of RecentClips (assuming large enough storage)

This video (not mine) has a nice overview of teslausb and how to install it:

[![teslausb intro and installation](http://img.youtube.com/vi/ETs6r1vKTO8/0.jpg)](http://www.youtube.com/watch?v=ETs6r1vKTO8 "teslausb intro and installation")

If you are interested in having more detailed information about how TeslaUsb works, have a look into the [wiki](https://github.com/marcone/teslausb/wiki).

## Prerequisites

### Assumptions

- You park in range of your wireless network.
- Your wireless network is configured with WPA2 PSK access.

### Hardware

Required:

- [A Raspberry Pi or other SBC that supports USB OTG](https://github.com/marcone/teslausb/wiki/Hardware).
- A Micro SD card, at least 64 GB in size, and an adapter (if necessary) to connect the card to your computer.
- Cable(s) to connect the SBC to the Tesla (USB A/Micro B cable for the Pi Zero, USB A/C cable for the Pi 4 and 5, other SBCs vary)

Optional:

- A case and/or cooler for the SBC. For the Raspberry Pi 4 I like the ["armor case"](https://www.amazon.com/s?k=Raspberry+Pi+4+Armor+Case) (available with or without fans), which appears to do a good job of protecting the Pi while keeping it cool.
- USB Splitter if you don't want to lose a front USB port. [The Onvian Splitter](https://www.amazon.com/gp/product/B01KX4TKH6) has been reported working by multiple people on reddit. Some SBCs require separate power and data connection, so may require a splitter or a USB hub to connect to the car.

## Installing

To install teslausb on a Raspberry Pi, it is recommended to use the [prebuilt image](https://github.com/marcone/teslausb/releases) and [one step setup instructions](doc/OneStepSetup.md). For other SBCs, start [here](https://github.com/marcone/teslausb/wiki/Installation)

## Contributing

You're welcome to contribute to this repo by submitting pull requests and creating issues.
For pull requests, please split complex changes into multiple pull requests when feasible, and follow the existing code style.

## Meta

This repo contains steps and scripts originally from [this thread on Reddit](https://www.reddit.com/r/teslamotors/comments/9m9gyk/build_a_smart_usb_drive_for_your_tesla_dash_cam/)

Many people in that thread suggested that the scripts be hosted on GitHub but the author didn't seem interested in making that happen, so GitHub user "cimryan" hosted the scripts on GitHub with the Reddit user's permission.
