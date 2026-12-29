"""Import the vendor DDR3 IP from a local Ti60F225 V4 kit ZIP or extracted RTL folder."""
import argparse
import hashlib
from pathlib import Path
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / "fpga/rtl/ddr3"
KIT = "08_ti60f225_soc_demo/09_Ti60F225_co_debug_demo/rtl/ddr3_controller/"


def entries():
    for line in Path(__file__).with_name("ddr3.sha256").read_text(encoding="ascii").splitlines():
        digest, name = line.split("  ", 1)
        if not (DEST / name).resolve().is_relative_to(DEST.resolve()):
            raise ValueError(name)
        yield digest, name


def main(source):
    if source.is_dir():
        files = {n: (source / n).read_bytes() for _, n in entries()}
    else:
        with ZipFile(source) as z:
            prefixes = [n[:-len("ddr3_top.v")] for n in z.namelist() if n.endswith(KIT+"ddr3_top.v")]
            if len(prefixes) != 1:
                raise ValueError("Expected the V4 board kit containing " + KIT)
            files = {n: z.read(prefixes[0] + n) for _, n in entries()}
    for digest, n in entries():
        if hashlib.sha256(files[n]).hexdigest() != digest:
            raise ValueError("Vendor file does not match: " + n)
        target = DEST / n
        if target.exists() and target.read_bytes() != files[n]:
            raise FileExistsError(target)
    for n, data in files.items():
        target = DEST / n
        if not target.exists():
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open("xb") as out:
                out.write(data)
    print("DDR3 files verified:", len(files))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    main(parser.parse_args().source)
