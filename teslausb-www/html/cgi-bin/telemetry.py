#!/usr/bin/env python3
"""Car status for the Viewer: reads the telemetry Tesla embeds in each video
frame (H.264 SEI, firmware 2025.44.25+, documented in teslamotors/dashcam's
dashcam.proto) and returns it as compact JSON, about 10 samples a second.

Only the first few hundred bytes of each frame are read, so a 1-minute clip
costs well under 1 MB of reads and about 15 KB of output. Written from the
published format; no code was copied.

GET cgi-bin/telemetry.py?f=<group>/<folder>/<file>.mp4
  t  sample time in ms, decode order from the clip's own frame timing (stts)
  sp speed m/s x10   st steering wheel angle deg x10 (positive = right)
  ac accelerator %   b brake   bl/br blinkers   g gear (0 P,1 D,2 R,3 N)
  ap autopilot (0 none, 1 FSD, 2 Autosteer, 3 TACC)
Position for the Viewer's map, about once a second while the car has a fix:
  gt sample time in ms   la/lo latitude/longitude, 5 decimals (~1 m)
  hd heading deg (0 north, clockwise)   gn number of position samples
{"n":0} means no telemetry (or a bad request).
"""
import json
import math
import os
import re
import struct
import sys
import urllib.parse

ROOT = "/mutable/TeslaCam"
NAME = re.compile(r"(RecentClips|SavedClips|SentryClips)/[0-9A-Za-z_-]+/[0-9A-Za-z_-]+\.mp4")
STEP = 0.09          # keep a sample at most every 90 ms (frames are ~36/s)
GPS_STEP = 1.0       # and a position at most once a second
MAX_SAMPLES = 20000  # a 1-minute clip has ~2,200 frames


def boxes(f, start, end):
    pos = start
    while pos + 8 <= end:
        f.seek(pos)
        head = f.read(16)
        if len(head) < 8:
            return
        size, typ = struct.unpack(">I4s", head[:8])
        hdr = 8
        if size == 1:
            if len(head) < 16:
                return
            size = struct.unpack(">Q", head[8:16])[0]
            hdr = 16
        elif size == 0:
            size = end - pos
        if size < hdr:
            return
        yield typ, pos + hdr, min(pos + size, end)
        pos += size


def child(f, start, end, typ):
    for t, s, e in boxes(f, start, end):
        if t == typ:
            return s, e
    return None


def read(f, s, e):
    f.seek(s)
    return f.read(e - s)


def video_track(f, moov):
    for t, s, e in boxes(f, *moov):
        if t != b"trak":
            continue
        mdia = child(f, s, e, b"mdia")
        hdlr = mdia and child(f, *mdia, b"hdlr")
        if not hdlr or read(f, *hdlr)[8:12] != b"vide":
            continue
        mdhd = read(f, *child(f, *mdia, b"mdhd"))
        scale = struct.unpack(">I", mdhd[20:24] if mdhd[0] == 1 else mdhd[12:16])[0]
        stbl = child(f, *child(f, *mdia, b"minf"), b"stbl")
        return scale, {t: read(f, s2, e2) for t, s2, e2 in boxes(f, *stbl)}
    return None, None


def sample_table(stbl):
    stsd = stbl[b"stsd"]
    if stsd[12:16] != b"avc1":
        return None
    avcc = stsd.find(b"avcC")
    nal_len = (stsd[avcc + 8] & 3) + 1 if avcc > 0 else 4

    stsz = stbl[b"stsz"]
    fixed, count = struct.unpack(">II", stsz[4:12])
    count = min(count, MAX_SAMPLES)
    sizes = [fixed] * count if fixed else list(struct.unpack(">%dI" % count, stsz[12:12 + 4 * count]))

    if b"stco" in stbl:
        n = struct.unpack(">I", stbl[b"stco"][4:8])[0]
        chunks = struct.unpack(">%dI" % n, stbl[b"stco"][8:8 + 4 * n])
    else:
        n = struct.unpack(">I", stbl[b"co64"][4:8])[0]
        chunks = struct.unpack(">%dQ" % n, stbl[b"co64"][8:8 + 8 * n])
    stsc = stbl[b"stsc"]
    nruns = min(struct.unpack(">I", stsc[4:8])[0], (len(stsc) - 8) // 12)
    runs = [struct.unpack(">III", stsc[8 + 12 * i:20 + 12 * i]) for i in range(nruns)]
    offsets = []
    prev = 0
    for r, (first, per, _) in enumerate(runs):
        if first <= prev or first > len(chunks):  # runs must move forward
            break
        prev = first
        last = min(runs[r + 1][0] - 1 if r + 1 < len(runs) else len(chunks), len(chunks))
        for c in range(first - 1, last):
            o = chunks[c]
            for _ in range(per):
                if len(offsets) == count:
                    break
                offsets.append(o)
                o += sizes[len(offsets) - 1]
            if len(offsets) == count:
                break
        if len(offsets) == count:
            break

    stts = stbl[b"stts"]
    times, t = [], 0
    for i in range(struct.unpack(">I", stts[4:8])[0]):
        n, d = struct.unpack(">II", stts[8 + 8 * i:16 + 8 * i])
        for _ in range(n):
            if len(times) == count:
                break
            times.append(t)
            t += d
    return nal_len, offsets, sizes, times


def unescape(b):
    return b.replace(b"\x00\x00\x03", b"\x00\x00")


def varint(b, p):
    v = s = 0
    while s < 70:  # at most 10 bytes (64 bits)
        x = b[p]
        p += 1
        v |= (x & 0x7F) << s
        s += 7
        if not x & 0x80:
            return v, p
    raise ValueError("varint too long")


def decode(b):
    """proto3 SeiMetadata; omitted fields keep their defaults."""
    d = {}
    p = 0
    while p < len(b):
        key, p = varint(b, p)
        num, wire = key >> 3, key & 7
        if wire == 0:
            v, p = varint(b, p)
        elif wire == 5:
            v = struct.unpack("<f", b[p:p + 4])[0]
            p += 4
        elif wire == 1:
            v = struct.unpack("<d", b[p:p + 8])[0]
            p += 8
        elif wire == 2:
            n, p = varint(b, p)
            p += n
            continue
        else:
            break
        d[num] = v
    return d


def sei(nal):
    """The SeiMetadata bytes in an H.264 SEI NAL, or None."""
    b = unescape(nal[1:])
    p = 0
    while p + 2 < len(b):
        ptype = 0
        while b[p] == 0xFF:
            ptype += 255
            p += 1
        ptype += b[p]
        p += 1
        size = 0
        while b[p] == 0xFF:
            size += 255
            p += 1
        size += b[p]
        p += 1
        body = b[p:p + size]
        if ptype == 5:
            q = 0
            while q < len(body) and body[q] == 0x42:
                q += 1
            if q < len(body) and body[q] == 0x69:
                return body[q + 1:]
        p += size
    return None


def frame_sei(f, offset, size, nal_len):
    for want in (512, 4096):
        f.seek(offset)
        data = f.read(min(size, want))
        p = 0
        while p + nal_len < len(data):
            n = int.from_bytes(data[p:p + nal_len], "big")
            nal = data[p + nal_len:p + nal_len + n]
            if not nal:
                break
            kind = nal[0] & 0x1F
            if kind == 6 and len(nal) == n:
                meta = sei(nal)
                if meta is not None:
                    return meta
            if kind in (1, 5):  # first slice: no SEI in this frame
                return None
            p += nal_len + n
        if size <= want:
            return None
    return None


def number(v, scale):
    """A float field as a rounded int; missing, NaN or absurd values give 0."""
    if v is None or not math.isfinite(v) or abs(v) > 1e6:
        return 0
    return round(v * scale)


def position(d):
    """(lat, lon, heading) from a decoded frame, or None without a fix."""
    lat, lon = d.get(11), d.get(12)
    if not isinstance(lat, float) or not isinstance(lon, float):
        return None
    if not (math.isfinite(lat) and math.isfinite(lon)) or not (abs(lat) <= 90 and abs(lon) <= 180):
        return None
    if lat == 0 and lon == 0:
        return None
    hd = d.get(13)
    hd = round(hd) % 360 if isinstance(hd, float) and math.isfinite(hd) else 0
    return round(lat, 5), round(lon, 5), hd


def telemetry(path):
    out = {k: [] for k in ("t", "sp", "st", "ac", "b", "bl", "br", "g", "ap", "gt", "la", "lo", "hd")}
    last_gps = -GPS_STEP
    with open(path, "rb") as f:
        f.seek(0, 2)
        moov = child(f, 0, f.tell(), b"moov")
        if not moov:
            return {"n": 0}
        scale, stbl = video_track(f, moov)
        table = stbl and sample_table(stbl)
        if not table or not scale:
            return {"n": 0}
        nal_len, offsets, sizes, times = table
        last = -1.0
        for i in range(min(len(offsets), len(times))):
            try:  # one damaged frame only loses that frame
                raw = frame_sei(f, offsets[i], sizes[i], nal_len)
                if raw is None:
                    continue
                d = decode(raw)
                flags = [int(bool(d.get(n))) for n in (9, 7, 8)]
                t = times[i] / scale
                pos = position(d) if t - last_gps >= GPS_STEP else None
                if pos:
                    last_gps = t
                    out["gt"].append(round(t * 1000))
                    for key, v in zip(("la", "lo", "hd"), pos):
                        out[key].append(v)
                if t - last < STEP:
                    # a skipped frame's brake and blinkers count for the
                    # sample on screen at that moment
                    if out["t"]:
                        for key, v in zip(("b", "bl", "br"), flags):
                            out[key][-1] |= v
                    continue
                row = (round(t * 1000), number(d.get(4), 10), number(d.get(6), 10),
                       number(d.get(5), 100), min(int(d.get(2, 0)), 9), min(int(d.get(10, 0)), 9))
            except (ValueError, IndexError, struct.error, OverflowError):
                continue
            last = t
            for key, v in zip(("t", "sp", "st", "ac", "g", "ap"), row):
                out[key].append(v)
            for key, v in zip(("b", "bl", "br"), flags):
                out[key].append(v)
    out["v"] = 2
    out["gn"] = len(out["gt"])
    out["n"] = len(out["t"])
    return out if out["n"] else {"n": 0}


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else ROOT  # argument only for local tests
    q = urllib.parse.parse_qs(os.environ.get("QUERY_STRING", ""))
    name = (q.get("f") or [""])[0]
    body = '{"n":0}'
    if NAME.fullmatch(name) and ".." not in name:
        try:
            body = json.dumps(telemetry(os.path.join(root, name)), separators=(",", ":"))
        except Exception:  # a clip being written, or not a Tesla clip
            body = '{"n":0}'
    sys.stdout.write("HTTP/1.0 200 OK\r\nContent-type: application/json\r\n"
                     "Cache-Control: no-store\r\n\r\n" + body)


if __name__ == "__main__":
    main()
