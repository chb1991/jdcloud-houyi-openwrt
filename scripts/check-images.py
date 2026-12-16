#!/usr/bin/env python3
"""
check-images.py <bin/targets/qualcommax/ipq50xx dir> [--report FILE]

Static, structural checks of the produced RE-CS-03 images. It never trusts a
file name: every image is opened and its layout verified.

  factory.bin   = FIT kernel | pad to 12288 KiB | squashfs | metadata   (Lean)
  recovery.bin  = FIT kernel | pad to  6144 KiB | squashfs | metadata   (Lean)
  factory.bin   = FIT kernel | pad to  6144 KiB | squashfs | metadata   (pmyy/backup)
  sysupgrade.bin= tar(sysupgrade-<board>/{CONTROL,kernel,root}) + fwtool metadata
  initramfs-uImage.itb = FIT (kernel + initramfs), for TFTP RAM boot only

Exit code 1 when a hard error is found.
"""
import hashlib, io, json, os, struct, sys, tarfile, glob

FIT_MAGIC = b"\xd0\x0d\xfe\xed"
SQUASH_MAGIC = b"hsqs"
KIB = 1024
HLOS_STOCK_KIB = 6144  # stock 0:HLOS size reported by the community; confirm with houyi-probe

errors, warns, lines = [], [], []


def out(s=""):
    lines.append(s)
    print(s)


def fit_size(buf, off=0):
    if buf[off:off + 4] != FIT_MAGIC:
        return None
    return struct.unpack(">I", buf[off + 4:off + 8])[0]


def find_metadata(buf):
    """fwtool trailer (16 B, big endian): magic 'FWx0', crc32, type(1B)+pad(3B),
    size (block length incl. trailer). type 1 = metadata JSON, 0 = signature.
    A signature block, when present, is appended after the metadata block."""
    end = len(buf)
    for _ in range(4):
        if end < 16:
            return None
        t = buf[end - 16:end]
        if t[:4] != b"FWx0":
            return None
        typ = t[8]
        size = struct.unpack(">I", t[12:16])[0]
        if size < 16 or size > end:
            return None
        start = end - size
        if typ == 1:
            txt = buf[start:end - 16].decode("utf-8", "replace")
            try:
                return json.loads(txt[txt.index("{"):txt.rindex("}") + 1])
            except ValueError:
                return None
        end = start
    return None


def check_raw(path, pad_kib):
    buf = open(path, "rb").read()
    name = os.path.basename(path)
    out(f"[{name}] size={len(buf)} bytes ({len(buf) / KIB / KIB:.2f} MiB)")
    fs = fit_size(buf)
    if fs is None:
        errors.append(f"{name}: does not start with a FIT image (d00dfeed)")
        return
    out(f"  FIT kernel size  : {fs} bytes ({fs / KIB:.0f} KiB)")
    if fs > pad_kib * KIB:
        errors.append(f"{name}: FIT kernel ({fs} B) is larger than its pad ({pad_kib} KiB)")
    if fs > HLOS_STOCK_KIB * KIB:
        warns.append(f"{name}: kernel {fs // KIB} KiB > {HLOS_STOCK_KIB} KiB; must not be written into a 6 MiB 0:HLOS")
    sq = buf[pad_kib * KIB: pad_kib * KIB + 4]
    if sq != SQUASH_MAGIC:
        errors.append(f"{name}: no squashfs magic at pad offset {pad_kib} KiB (found {sq!r})")
    else:
        sq_bytes = struct.unpack("<Q", buf[pad_kib * KIB + 40: pad_kib * KIB + 48])[0]
        out(f"  squashfs @ {pad_kib} KiB : {sq_bytes} bytes ({sq_bytes / KIB / KIB:.2f} MiB)")
    md = find_metadata(buf)
    if md:
        devs = md.get("supported_devices", [])
        out(f"  metadata devices : {devs}")
        if not any("re-cs-03" in d for d in devs):
            errors.append(f"{name}: metadata does not list jdcloud,re-cs-03")
    else:
        warns.append(f"{name}: no fwtool metadata trailer found")


def check_sysupgrade(path):
    name = os.path.basename(path)
    buf = open(path, "rb").read()
    out(f"[{name}] size={len(buf)} bytes ({len(buf) / KIB / KIB:.2f} MiB)")
    try:
        tf = tarfile.open(fileobj=io.BytesIO(buf), mode="r:")
    except tarfile.TarError as e:
        errors.append(f"{name}: not a tar archive ({e})")
        return
    members = {m.name: m for m in tf.getmembers()}
    out(f"  tar members      : {sorted(members)}")
    boards = {n.split("/")[0] for n in members if n.startswith("sysupgrade-")}
    if boards != {"sysupgrade-jdcloud_re-cs-03"}:
        errors.append(f"{name}: unexpected board dir(s) {boards}")
    for need in ("CONTROL", "kernel", "root"):
        if not any(n.endswith("/" + need) for n in members):
            errors.append(f"{name}: missing member {need}")
    k = [m for n, m in members.items() if n.endswith("/kernel")]
    if k:
        kb = tf.extractfile(k[0]).read()
        if kb[:4] != FIT_MAGIC:
            errors.append(f"{name}: kernel member is not a FIT image")
        out(f"  kernel (FIT)     : {len(kb)} bytes ({len(kb) / KIB:.0f} KiB)")
        if len(kb) > HLOS_STOCK_KIB * KIB:
            warns.append(f"{name}: kernel {len(kb) // KIB} KiB exceeds a 6 MiB 0:HLOS partition")
    r = [m for n, m in members.items() if n.endswith("/root")]
    if r:
        rb = tf.extractfile(r[0]).read(4)
        out(f"  root magic       : {rb!r} size={r[0].size} bytes ({r[0].size / KIB / KIB:.2f} MiB)")
        if rb != SQUASH_MAGIC:
            errors.append(f"{name}: root member is not squashfs")
    md = find_metadata(buf)
    if md:
        out(f"  metadata devices : {md.get('supported_devices')}  version: {md.get('version', {}).get('dist')} {md.get('version', {}).get('version')}")
        if not any("re-cs-03" in d for d in md.get("supported_devices", [])):
            errors.append(f"{name}: metadata does not list jdcloud,re-cs-03")
    else:
        errors.append(f"{name}: sysupgrade image has no metadata (sysupgrade would need -F; refused by policy)")


def main():
    d = sys.argv[1]
    report = None
    if "--report" in sys.argv:
        report = sys.argv[sys.argv.index("--report") + 1]
    imgs = sorted(glob.glob(os.path.join(d, "*jdcloud_re-cs-03*")))
    if not imgs:
        print("no RE-CS-03 images found"); sys.exit(1)
    lean_layout = any(p.endswith("-recovery.bin") for p in imgs)
    for p in imgs:
        if p.endswith("-factory.bin"):
            check_raw(p, 12288 if lean_layout else 6144)
        elif p.endswith("-recovery.bin"):
            check_raw(p, 6144)
        elif p.endswith("-sysupgrade.bin"):
            check_sysupgrade(p)
        elif p.endswith(".itb"):
            b = open(p, "rb").read(8)
            out(f"[{os.path.basename(p)}] FIT={'yes' if b[:4] == FIT_MAGIC else 'NO'} size={os.path.getsize(p)}")
            if b[:4] != FIT_MAGIC:
                errors.append(f"{os.path.basename(p)}: not a FIT image")
    # identical images under different names would be a "renamed" image
    seen = {}
    for p in imgs:
        if p.endswith((".bin", ".itb")):
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            if h in seen:
                errors.append(f"{os.path.basename(p)} is byte-identical to {os.path.basename(seen[h])}")
            seen[h] = p
    out("")
    for w in warns:
        out("WARNING: " + w)
    for e in errors:
        out("ERROR:   " + e)
    out("RESULT: " + ("FAIL" if errors else "PASS (static structure only - NOT a hardware test)"))
    if report:
        open(report, "w").write("\n".join(lines) + "\n")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
