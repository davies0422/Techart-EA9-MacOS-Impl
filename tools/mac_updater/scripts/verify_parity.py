#!/usr/bin/env python3
"""Cross-tool parity check between Swift EA9Updater and v2.5.0 cfgblock.py.

Runs `EA9Updater --patch-test <in.bin> <out.bin>` on the extracted v2.5.0
firmware image and validates `<out.bin>` directly with the exact Python
reference implementation from git tag `v2.5.0:tools/win_updater/cfgblock.py`
and `v2.5.0:tools/gen_optical.py`.
"""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import extract_fw  # noqa: E402

EXPECTED_HW_VERSION = 2
EXPECTED_SLOTS: list[tuple[int, str, float | int]] = [
    (35, "Summicron 35", 32.5),
    (50, "Sonnar 50", 47.5),
    (0, "", 0),
    (0, "", 0),
    (0, "", 0),
    (0, "", 0),
    (0, "", 0),
    (0, "", 0),
]


class ParityError(RuntimeError):
    """Raised when Swift patching diverges from v2.5.0 cfgblock.py."""


def verify_parity(binary: Path, firmware_path: Path) -> dict[str, object]:
    """Run `--patch-test` and verify byte-for-byte parity with v2.5.0 cfgblock.py."""
    if not binary.is_file():
        raise ParityError(f"EA9Updater binary not found: {binary}")
    if not firmware_path.is_file():
        raise ParityError(f"Firmware image not found: {firmware_path}")

    repo_root = extract_fw.find_repo_root(SCRIPT_DIR)
    cfgblock = extract_fw.load_v250_cfgblock(repo_root)

    orig = firmware_path.read_bytes()
    try:
        orig_at = cfgblock.find(orig)
    except SystemExit as exc:
        raise ParityError(f"Original firmware failed cfgblock.find: {exc}") from exc

    with tempfile.TemporaryDirectory(prefix="ea9_parity_") as tmpdir:
        out_path = Path(tmpdir) / "patched.bin"
        proc = subprocess.run(
            [str(binary), "--patch-test", str(firmware_path), str(out_path)],
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout).strip()
            raise ParityError(
                f"{binary} --patch-test exited with {proc.returncode}: {detail}"
            )
        if not out_path.is_file():
            raise ParityError(f"--patch-test did not create output file: {out_path}")
        patched = out_path.read_bytes()

    if len(patched) != len(orig):
        raise ParityError(
            f"Byte length mismatch: original={len(orig)}, patched={len(patched)}"
        )

    try:
        at = cfgblock.find(patched)
    except SystemExit as exc:
        raise ParityError(f"Patched firmware failed cfgblock.find: {exc}") from exc

    if at != orig_at:
        raise ParityError(
            f"CfgAnchor offset shifted: original=0x{orig_at:05x}, patched=0x{at:05x}"
        )

    if patched[:at] != orig[:at] or patched[at + cfgblock.SIZE :] != orig[at + cfgblock.SIZE :]:
        raise ParityError("Bytes outside the CfgAnchor block were modified")

    block = patched[at : at + cfgblock.SIZE]
    try:
        hw_version, slots = cfgblock.parse(block)
        repacked = cfgblock.pack(hw_version, slots)
    except (SystemExit, UnicodeError, ValueError, AssertionError) as exc:
        raise ParityError(f"Patched firmware failed v2.5.0 cfgblock parse/pack: {exc}") from exc

    if repacked != block:
        raise ParityError("Patched CfgAnchor block failed v2.5.0 cfgblock.pack round-trip")

    if hw_version != EXPECTED_HW_VERSION:
        raise ParityError(
            f"Unexpected hw_version: expected {EXPECTED_HW_VERSION}, got {hw_version}"
        )

    if slots != EXPECTED_SLOTS:
        raise ParityError(
            f"Configured slots mismatch:\n  expected: {EXPECTED_SLOTS}\n  got:      {slots}"
        )

    if patched == orig:
        raise ParityError("Patched firmware is identical to input firmware (no patch applied)")

    return {
        "size": len(patched),
        "cfg_offset": at,
        "hw_version": hw_version,
        "slots": slots,
    }


def main(argv: list[str] | None = None) -> int:
    default_fw = SCRIPT_DIR.parent / "firmware" / "ea9.bin"
    parser = argparse.ArgumentParser(
        description="Verify Swift EA9Updater --patch-test parity against v2.5.0 cfgblock.py."
    )
    parser.add_argument(
        "--binary",
        type=Path,
        required=True,
        help="Path to built EA9Updater executable",
    )
    parser.add_argument(
        "--firmware",
        type=Path,
        default=default_fw,
        help=f"Path to extracted v2.5.0 firmware binary (default: {default_fw})",
    )
    args = parser.parse_args(argv)

    try:
        info = verify_parity(args.binary, args.firmware)
    except (OSError, extract_fw.ValidationError, ParityError) as exc:
        print(f"PARITY ERROR: {exc}", file=sys.stderr)
        return 1

    print(
        f"Cross-tool parity OK ({info['size']} bytes, CfgAnchor at 0x{info['cfg_offset']:05x}, "
        f"hw_version={info['hw_version']})"
    )
    for idx, (mm, name, xpd) in enumerate(info["slots"]):
        if mm:
            print(f"  slot {idx}: {mm} mm, XPD {xpd} mm, {name!r}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
