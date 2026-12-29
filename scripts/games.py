"""Create an independent FAT16 Win95 game disk from the three pinned local inputs."""
from pathlib import Path
import hashlib
import re
import shutil
import struct
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / "build/win95"
SOURCE = WORK / "W95LBA.IMG"
TARGET = ROOT / "build/images/win95/RW486.IMG"
ISOS = {
    "25 Win 95 Games.iso": ("CD1", "210618662ca005041b5da50a36a30afd43360a017a2cf6cd2c8bfec1150feaa2", 283),
    "Best of Win '95 Games Volume 2 (Canada).iso": ("CD2", "156e7e875e049384171602f42d72edc7bd0d247909620afab09c926078eb4cee", 1595),
}
BASE_HASH = "64ec6137f1210b83fba5ea1163f44c16fe5d13334a9e2d591daf34c4de3e3b7a"
CL = 4096
FAT = 64*512
FAT_SIZE = 256*512
DATA = 608*512
LIMIT = 2+(524097+63-608)//8


def check(ok, what):
    if not ok:
        raise ValueError(what)


def short(name):
    name = name.upper()
    check(re.fullmatch(r"[A-Z0-9_~!#$%&'()@^{}+-]{1,8}(?:[.][A-Z0-9_~!#$%&'()@^{}+-]{1,3})?", name), name)
    n, _, ext = name.partition(".")
    return (n.ljust(8)+ext.ljust(3)).encode("ascii")


def entry(name, cl, size=0, directory=True):
    e = bytearray(32)
    e[:11] = name
    e[11] = 16 if directory else 32
    struct.pack_into("<HHHI", e, 22, 0, (1996-1980)*512+8*32+24, cl, size)
    return e


def offset(c):
    return DATA+(c-2)*CL


def files(folder):
    items = sorted(folder.iterdir(), key=lambda p: short(p.name))
    check(len(set(short(p.name) for p in items)) == len(items), folder)
    return items


def build(folder, output):
    img = bytearray(SOURCE.read_bytes())
    check(hashlib.sha256(img).hexdigest() == BASE_HASH, "Need verified W95LBA.IMG")
    fat = list(struct.unpack_from("<65536H", img, FAT))
    check(img[FAT:FAT+FAT_SIZE] == img[FAT+FAT_SIZE:DATA-16384], "FAT mismatch")
    free = [c for c in range(2, LIMIT) if fat[c] == 0]
    used = set()

    def alloc(n):
        check(n <= len(free), "Disk full")
        chain = free[:n]
        del free[:n]
        used.update(chain)
        for c, nxt in zip(chain, chain[1:]+[65535]):
            fat[c] = nxt
        return chain

    def put(chain, data):
        for i,c in enumerate(chain):
            img[offset(c):offset(c)+CL] = data[i*CL:(i+1)*CL].ljust(CL, b"\0")

    def add(path, parent):
        if path.is_file():
            raw = path.read_bytes()
            chain = alloc((len(raw)+CL-1)//CL)
            put(chain, raw)
            return entry(short(path.name), chain[0] if chain else 0, len(raw), False)
        names = files(path)
        chain = alloc(((len(names)+3)*32+CL-1)//CL)
        data = entry(b".          ", chain[0])+entry(b"..         ", parent)
        for f in names:
            data += add(f, chain[0])
        put(chain, data)
        return entry(short(path.name), chain[0])

    root = range(576*512, DATA, 32)
    check(all(img[o:o+11] != short("GAMES") for o in root), "Already has GAMES")
    slot = next(o for o in root if img[o] == 0)
    check(img[slot+32] == 0, "Unexpected root contents")
    img[slot:slot+32] = add(folder, 0)
    for start in (FAT, FAT+FAT_SIZE):
        struct.pack_into("<65536H", img, start, *fat)
    check(len(free) >= 20*256, "Insufficient free workspace")
    output.write_bytes(img)
    del img
    # Read FAT links from disk again. Verify all bytes, cross-links and both copies.
    b = output.read_bytes()
    check(b[FAT:FAT+FAT_SIZE] == b[FAT+FAT_SIZE:DATA-16384], "FAT readback")
    seen = set()

    def verify(e, path):
        check(e[:11] == short(path.name) and bool(e[11]&16) == path.is_dir(), path)
        c, length = struct.unpack_from("<HI", e, 26)
        data = bytearray()
        while c and c < 65528:
            check(c in used and c not in seen, path)
            seen.add(c)
            data += b[offset(c):offset(c)+CL]
            c = struct.unpack_from("<H", b, FAT+c*2)[0]
            check(c != 0, "Broken FAT chain")
        if path.is_file():
            check(data[:length] == path.read_bytes() and length == path.stat().st_size, path)
        else:
            for i,f in enumerate(files(path), 2):
                verify(data[i*32:i*32+32], f)
    verify(b[slot:slot+32], folder)
    check(used == seen, "Unreachable clusters")
    print(f"Free {len(free)/256:.2f} MiB, verified {len(seen)} clusters; SHA256 {hashlib.sha256(b).hexdigest()}")


def add_games(inputs):
    TARGET.parent.mkdir(parents=True,exist_ok=True)
    tool = shutil.which("7z") or r"C:\Program Files\7-Zip\7z.exe"
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        folder = Path(tmp)/"GAMES"
        for name,(sub,digest,count) in ISOS.items():
            iso = inputs/name
            check(hashlib.sha256(iso.read_bytes()).hexdigest()==digest, name)
            dest = folder/sub
            proc = subprocess.run([tool, "x", "-o"+str(dest), str(iso)], capture_output=True)
            # The second disc has a known 311296-byte tail outside the ISO volume.
            check(proc.returncode == 0 or (sub=="CD2" and proc.returncode==1 and
                  b"data after the end of archive" in (proc.stdout+proc.stderr).lower()), proc.stderr[-300:])
            check(sum(p.is_file() for p in dest.rglob("*")) == count, name)
            print(sub, count, "files")
        (folder/"README.TXT").write_bytes(
            b"Ti486 - Windows 95 game collections\r\n\r\n"
            b"CD1: 25 Win 95 Games. Browse CD1\\PROGRAMS for games.\r\n"
            b"CD2: Best of Win '95 Games Volume 2. Browse CD2\\WINDOWS\\DISKxxx.\r\n"
            b"These are extracted discs. Some titles need setup or a CD drive.\r\n"
            b"Use x86 versions. Check free space before installing.\r\n")
        output = Path(tmp)/TARGET.name
        build(folder, output)
        check(hashlib.sha256(output.read_bytes()).hexdigest() ==
              "a547a6b428c7b72e7ca9e4eba27be5cdc424bfee68e5ffda7bdeeed21c9b7ddf", "Disk hash mismatch")
        if TARGET.exists():
            check(TARGET.read_bytes()==output.read_bytes(), "Keep the existing disk; move it before rebuilding")
        else:
            with TARGET.open("xb") as out, output.open("rb") as src:
                shutil.copyfileobj(src,out)
            check(TARGET.read_bytes()==output.read_bytes(), "Copy mismatch")
        print(TARGET)
