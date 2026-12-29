"""Verify and unpack the owner's 95b disk locally. No writes to physical media."""
import argparse
import hashlib
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
NAME = "Windows95b_p9x-0.9.91.img"
DIR = ROOT / "build/win95"
IMAGE = DIR / NAME
PACKED = "cfb4db91e6013f9b5260d41946c9da6e4d32e2bd319f1de43d29b02c7bb9e2c9"
RAW = "259c9987e9d5e3470c5891ecb110413f2461702a9fcd3aadb72e111eaf65e9c8"


def verify(path, expected):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024**2), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"Unexpected SHA-256, keeping file untouched: {path}")


def prepare(archive):
    verify(archive, PACKED)
    DIR.mkdir(parents=True, exist_ok=True)
    if not IMAGE.exists():
        tool = shutil.which("7z") or r"C:\Program Files\7-Zip\7z.exe"
        with tempfile.TemporaryDirectory(dir=DIR) as tmp:
            subprocess.run([tool, "e", "-o"+tmp, str(archive), NAME], check=True)
            disk = Path(tmp) / NAME
            verify(disk, RAW)
            with disk.open("rb") as src, IMAGE.open("xb") as dst:
                shutil.copyfileobj(src, dst)
    verify(IMAGE, RAW)
    with IMAGE.open("rb") as f:
        mbr = f.read(512)
        first, count = struct.unpack_from("<II", mbr, 454)
        f.seek(first*512)
        boot = f.read(512)
    if (mbr[446]!=128 or mbr[450]!=6 or first!=63 or
            first+count>IMAGE.stat().st_size//512 or
            struct.unpack_from("<HH",boot,24)!=(63,16) or
            mbr[-2:]!=b"\x55\xaa" or boot[-2:]!=b"\x55\xaa"):
        raise ValueError("Unexpected partition table or geometry")
    print(f"{IMAGE}: 256 MiB FAT16, start={first}, sectors={count}, SHA-256 OK")



def make_lba():
    """Patch only the verified local working copy, within existing FAT16 clusters."""
    disk = bytearray(IMAGE.read_bytes())
    if hashlib.sha256(disk).hexdigest() != RAW:
        raise ValueError("Source changed")
    # The pinned hash fixes both FAT16 geometry and names. All edits fit
    # inside the first 4 KiB cluster of each existing file.
    def edit(index, name, change):
        off = 576*512 + index*32
        cluster, size = struct.unpack_from("<HI", disk, off+26)
        if disk[off:off+11] != name or cluster < 2 or size > 4096:
            raise ValueError(name)
        start = (608 + (cluster-2)*8)*512
        new = change(bytes(disk[start:start+size]))
        if not 0 < len(new) <= 4096:
            raise ValueError(name)
        disk[start:start+len(new)] = new
        struct.pack_into("<I", disk, off+28, len(new))

    edit(3, b"MSDOS   SYS", lambda x: x.replace(b"BootGUI=1", b"BootGUI=0\r\nLogo=0"))
    edit(0, b"AUTOEXECBAT", lambda _: (
        b"@echo off\r\necho Ti486: DOS startup OK, launching WIN.COM\r\n"
        b"c:\\windows\\win.com /B /D:FSVX\r\n"
        b"echo Ti486: WIN.COM returned to DOS\r\n"))
    # The p9x entry stub tests the EFLAGS ID bit and assumes CR4 exists.
    # ao486 has CPUID but lacks CR4. Take its existing pre-CPUID path
    # before toggling ID, keeping the original restore and return target.
    win = 30296*512
    entry = 17624*512 + 12*32
    if (disk[entry:entry+11] != b"WIN     COM" or
            disk[win:win+3] != bytes.fromhex("e9 03 43") or
            disk[win+0x4317:win+0x431b] != bytes.fromhex("0f 85 96 00") or
            disk[win+0x43b1:win+0x43bb] != bytes.fromhex("66 5b 66 5a 66 58 66 58 eb 22")):
        raise ValueError("Unexpected WIN.COM stub")
    disk[win+0x4317:win+0x4319] = bytes.fromhex("90 e9")
    # The pinned MSWIN4.1 boot sector checks the MBR partition type
    # to choose INT 13h extended reads. Leave the volume itself intact.
    if disk[450] != 6:
        raise ValueError("Expected primary FAT16 partition")
    disk[450] = 0x0e
    target = DIR / "W95LBA.IMG"
    if not target.exists():
        with target.open("xb") as f:
            f.write(disk)
    digest = hashlib.sha256(disk).hexdigest()
    verify(target, "64ec6137f1210b83fba5ea1163f44c16fe5d13334a9e2d591daf34c4de3e3b7a")
    print(f"{target} SHA-256 {digest}")
    return target



if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path, help="directory containing the p9x .img.7z archive")
    parser.add_argument("--games", action="store_true", help="add two local game ISOs")
    args = parser.parse_args()
    prepare(args.inputs / (NAME + ".7z"))
    base = make_lba()
    if args.games:
        from games import add_games
        add_games(args.inputs)
    else:
        dest = ROOT / "build/images/win95/RW486.IMG"
        dest.parent.mkdir(parents=True, exist_ok=True)
        with dest.open("xb") as f:
            f.write(base.read_bytes())
        print(dest)
