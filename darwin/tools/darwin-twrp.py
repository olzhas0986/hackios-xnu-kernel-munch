#!/usr/bin/env python3
"""Make the directory TWRP writes darwin from: a USB stick's, for darwin-twrp.sh.

usage: darwin/tools/darwin-twrp.py IMAGE OUT_DIR

OUT_DIR gets system.apfs (IMAGE, linked when it is on the same filesystem, else copied),
darwin.env (what darwin is on this phone, from firmware/BOARD/darwin.json, and the image's size
and sha256) and darwin-twrp.sh. Copy OUT_DIR to the stick (exFAT: the image is past FAT32's 4 GB),
start TWRP with it plugged in, and in TWRP's terminal or adb shell:

    sh /usb-otg/OUT_DIR_NAME/darwin-twrp.sh          (checks only)
    sh /usb-otg/OUT_DIR_NAME/darwin-twrp.sh write

(/usb-otg, /usbstorage or /usb_otg, as TWRP mounts the stick.) Writes nothing itself. The
directory holds darwin.json's values and Apple's files: it is never committed or shared.
"""
import hashlib
import os
import shutil
import struct
import sys
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import importlib.util  # noqa: E402

spec = importlib.util.spec_from_file_location('darwin_write', Path(__file__).resolve().parent / 'darwin-write.py')
dw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dw)


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    image, out = Path(sys.argv[1]), Path(sys.argv[2])
    size = image.stat().st_size
    if size % dw.BS or size // dw.BS > dw.SYSTEM_END:
        raise SystemExit(f'darwin-twrp: {image} is {size} bytes: not whole blocks of {dw.BS} inside the system part')
    # darwin's GPT entry as its raw first 48 bytes: type GUID, unique GUID, first and last LBA
    entry = (uuid.UUID(dw.TYPE).bytes_le + uuid.UUID(dw.UNIQUE).bytes_le + struct.pack('<QQ', dw.FIRST, dw.LAST)).hex()
    print(f'darwin-twrp: the sha256 of {image} ...')
    digest = hashlib.sha256()
    with open(image, 'rb') as f:
        for chunk in iter(lambda: f.read(1 << 24), b''):
            digest.update(chunk)
    out.mkdir(parents=True, exist_ok=True)
    target = out / 'system.apfs'
    if target.exists():
        target.unlink()
    try:
        os.link(image, target)
    except OSError:
        shutil.copyfile(image, target)
    env = {'NODE': dw.NODE, 'UNIT': dw.UNIT, 'PARTN': dw.PARTN, 'START': dw.FIRST * dw.BS // 512,
           'SIZE': dw.BLOCKS * dw.BS // 512, 'BS': dw.BS, 'SYSTEM_END': dw.SYSTEM_END, 'ENTRY': entry,
           'IMAGE_BYTES': size, 'IMAGE_SHA256': digest.hexdigest()}
    (out / 'darwin.env').write_text(''.join(f'{k}={v}\n' for k, v in env.items()))
    shutil.copyfile(Path(__file__).resolve().parent / 'darwin-twrp.sh', out / 'darwin-twrp.sh')
    print(f'darwin-twrp: {out}: system.apfs ({size} bytes), darwin.env, darwin-twrp.sh')


if __name__ == '__main__':
    main()
