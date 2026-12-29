"""Check the release artifacts and optionally a local set of clean TF images."""
import argparse
import hashlib
from pathlib import Path
import xml.etree.ElementTree as ET

from import_ddr3 import DEST, entries

ROOT = Path(__file__).resolve().parents[1]
ART = ROOT / "artifacts"


def verify(path, expected):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise SystemExit(f"SHA-256 mismatch: {path}")
    print(f"OK  {path.name}")


def check_manifest(path, base):
    for line in path.read_text(encoding="utf-8").splitlines():
        expected, name = line.split("  ", 1)
        verify(base / name, expected)


def check_project(require_ip):
    project = ET.parse(ROOT / "fpga/ddr_demo_ti60.xml")
    vendor = {DEST / n: h for h, n in entries()}
    refs = set()
    for tag in ("design_file", "peri_file", "sdc_file"):
        for item in project.findall(".//{*}" + tag):
            refs.add(ROOT / "fpga" / item.attrib["name"].replace("\\", "/"))
    if not vendor.keys() <= refs or len(refs) != 34:
        raise SystemExit("Unexpected project file list")
    for ref in sorted(refs - vendor.keys()):
        if not ref.is_file() or not ref.stat().st_size:
            raise SystemExit(f"Missing FPGA input: {ref}")
    if require_ip or any(f.exists() for f in vendor):
        for ref, digest in vendor.items():
            verify(ref, digest)
    else:
        print("DDR3 files not imported. Run scripts/import_ddr3.py before synthesis.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--images", type=Path, help="folder containing freedos, linux and win95")
    parser.add_argument("--require-ip", action="store_true", help="require all DDR3 IP files")
    opts = parser.parse_args()
    check_manifest(ART / "SHA256SUMS", ART)
    check_project(opts.require_ip)
    if opts.images:
        check_manifest(ART / "images/SHA256SUMS", opts.images)
    print("Checks passed.")
