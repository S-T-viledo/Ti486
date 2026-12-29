"""Create a writable Linux 2.2.20ext3 disk using local tomsrtbt 2.0.103 media."""
import argparse
import bz2
import hashlib
from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/images/linux/RW486.IMG"
RAW_SHA = "bf33219b32b24473a078b7460f93b6b113b7b4a8c3712ddc815da37e7a4bc838"


def extract(raw):
    # This Minix v1 floppy has 1 KiB blocks and 16-bit zone pointers.
    # The kernel's indirect blocks are interleaved with the file contents.
    def pointers(n):
        return [v for v in struct.unpack_from("<512H", raw, n*1024) if v]

    if hashlib.sha256(raw).hexdigest() != RAW_SHA:
        raise ValueError("Expected unmodified tomsrtbt-2.0.103.raw")
    inode = 4096 + 2*32  # bz2bzImage, inode 3
    size = struct.unpack_from("<I", raw, inode+4)[0]
    zones = struct.unpack_from("<9H", raw, inode+14)
    blocks = list(zones[:7]) + pointers(zones[7])
    for indirect in pointers(zones[8]):
        blocks.extend(pointers(indirect))
    bzimage = b"".join(raw[n*1024:(n+1)*1024] for n in blocks)[:size]
    kernel = bz2.decompress(bzimage[bzimage.index(b"BZh9"):])
    root = bytearray(bz2.decompress(raw[867*1024:]))
    if len(kernel) != 1800192 or len(root) != 2380*1024 or b"FPU emulator:" not in kernel:
        raise ValueError("Unexpected kernel or RAM disk")
    return bzimage, kernel, root


def install_init(root):
    # Add one file in free space on a copy of the distribution's Minix v1 disk.
    def alloc(bitmap, limit):
        for i in range(1, limit+1):
            offset = bitmap*1024 + i//8
            mask = 1 << (i%8)
            if not root[offset] & mask:
                root[offset] |= mask
                return i
        raise ValueError("Minix bitmap full")

    script = b"""#!/bin/sh
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
/bin/mount -t proc proc /proc
echo
echo 'Ti486 Linux - RAM disk shell'
/bin/cat /proc/version
echo 'Try: ls /   or   cat /proc/cpuinfo'
exec /bin/sh -i
"""
    ino = alloc(2,640)
    zone = 23 + alloc(3,2380-24)
    root[zone*1024:(zone+1)*1024] = script.ljust(1024, b"\0")
    struct.pack_into("<HHIIBB9H",root,4096+(ino-1)*32,0o100755,0,len(script),1020523473,
                     0,1,zone,*([0]*8))
    size = struct.unpack_from("<I",root,4100)[0]
    if size != 512 or struct.unpack_from("<H",root,4110)[0] != 24:
        raise ValueError("Unexpected Minix root directory")
    struct.pack_into("<H30s",root,24*1024+size,ino,b"ti486")
    struct.pack_into("<I",root,4100,size+32)


FIRST, TOTAL = 4096, 20 * 16 * 63

def chs(lba):
    track,sec = divmod(lba,63)
    cyl,head = divmod(track,16)
    return bytes([head,sec+1,cyl])

def build(media):
    setup, kernel, root = extract(media.read_bytes())
    install_init(root)
    ks = len(kernel)//512
    page = bytearray(4096)
    page[:16] = bytes.fromhex("00 01 00 3c 00 00 03 50 00 00 03 00 00 00 19 22")
    struct.pack_into("<H",page,16,16)  # VGA font height
    struct.pack_into("<HH",page,32,0xa33f,0x800)
    struct.pack_into("<I",page,0x1e0,15*1024)
    page[0x1f1:0x224] = setup[0x1f1:0x224]
    struct.pack_into("<H",page,0x1fc,0x301) # IDE primary master partition one
    page[0x210] = 0xff  # type_of_loader in the verified setup page
    struct.pack_into("<II",page,0x218,0,0)
    page[0x800:]=b"root=/dev/hda1 rw init=/ti486 mem=16M no387 pci=off no-hlt ide1=noprobe hdb=noprobe".ljust(2048,b"\0")
    # Minix v1 uses a single 8192-bit zone map. Add free zones without
    # relocating existing files, indirect pointers or the inode table.
    if struct.unpack_from("<6H",root,1024)!=(640,2380,1,1,24,0):
        raise ValueError("unexpected Minix layout")
    zones=(TOTAL-FIRST)//2
    root.extend(bytes(zones*1024-len(root)))
    struct.pack_into("<H",root,1026,zones)
    for zone in range(2380,zones):
        i=zone-24+1
        root[3072+i//8]&=255^(1<<(i%8))
    ino,name=struct.unpack_from("<H30s",root,24*1024+512)
    if name.rstrip(b"\0")!=b"ti486":
        raise ValueError("init missing")
    inode=4096+32*(ino-1)
    block=struct.unpack_from("<H",root,inode+14)[0]
    script=b"""#!/bin/sh
export PATH=/bin:/sbin:/usr/bin:/usr/sbin
/bin/mount -t proc proc /proc
echo
echo 'Ti486 Linux - TF root /dev/hda1'
/bin/cat /proc/mounts
echo 'Before power-off run /off and check for minix ro.'
exec /bin/sh -i
"""
    root[block*1024:(block+1)*1024]=script.ljust(1024,b"\0")
    struct.pack_into("<I",root,inode+4,len(script))
    # Add /off to flush writes, remount the root read-only, then flush
    # the Minix clean flag too. Do not power off on a failed remount.
    off=b"""#!/bin/sh
sync
mount -t minix -o remount,ro /dev/hda1 /
sync
cat /proc/mounts
"""
    free=next(i for i in range(1,641) if not root[2048+i//8] & (1<<(i%8)))
    root[2048+free//8]|=1<<(free%8)
    i=2380-23
    root[3072+i//8]|=1<<(i%8)
    root[2380*1024:2380*1024+len(off)]=off
    struct.pack_into("<HHIIBB9H",root,4096+(free-1)*32,0o100755,0,len(off),
                     1020523473,0,1,2380,*([0]*8))
    struct.pack_into("<H30s",root,24*1024+544,free,b"off")
    struct.pack_into("<I",root,4100,576)
    mbr=bytearray((ROOT/"boot/linux_tf.mbr").read_bytes())
    if len(mbr)!=512 or mbr[424:428]!=b"TI22" or mbr[510:]!=b"\x55\xaa":
        raise ValueError("unexpected MBR")
    check=sum(v for v, in struct.iter_unpack("<I",page+kernel))&0xffffffff
    struct.pack_into("<III",mbr,428,ks,0,check)
    struct.pack_into("<B3sB3sII",mbr,446,0x80,chs(FIRST),0x81,chs(TOTAL-1),FIRST,TOTAL-FIRST)
    return (mbr+page+kernel).ljust(FIRST*512,b"\0")+root


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", type=Path, help="directory containing tomsrtbt.raw")
    data = build(parser.parse_args().inputs / "tomsrtbt.raw")
    if hashlib.sha256(data).hexdigest() != "00a05e7fe8de8b6c9b01df56db0b8143d8bd54896e9e3a38785ecd16d31c8e65":
        raise ValueError("Linux disk differs from the verified version")
    OUT.parent.mkdir(exist_ok=True, parents=True)
    with OUT.open("xb") as dest:
        dest.write(data)
    print(OUT)
