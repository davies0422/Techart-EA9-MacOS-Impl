#!/usr/bin/env python3
"""Extract and verify the official v2.5.0 EA9 firmware image.

Pure Python 3 standard-library tool that:
  1. Extracts the embedded .NET ManifestResource named ``firmware.bin`` from
     ``Community.EA9.Firmware.Updater.v2.5.0.exe`` (PE32 / PE32+ COR20 parser),
     or loads a raw firmware binary via ``--firmware``.
  2. Validates the image against all v2.5.0 release invariants:
       - Cortex-M0+ vector table at offset 0
       - Absence of debug build markers (BTPA, DRY0, BOFF)
       - Message 0x07 template with BCD firmware version byte 0x25 (2.5)
       - Exact v2.5.0 cfgblock.py + gen_optical.py parse and round-trip check
       - Pinned SHA-256 verification on the --exe path (unless --allow-unpinned-sha)
"""

from __future__ import annotations

import argparse
import functools
import hashlib
from pathlib import Path
import struct
import subprocess
import sys
import types

# Pinned SHA-256 of firmware.bin embedded in official
# Community.EA9.Firmware.Updater.v2.5.0.exe.
EXPECTED_V250_SHA256 = (
    "0380f7a6b1a556c8e6fb994fc76b0beac8c36059eef469369265d91335c917ed"
)

MSG07_PREFIX = b"\xf0\x2b\x00\x02\x00\x07\x01\x03\x08\x01\x00\x00"
EXPECTED_VERSION_BCD = 0x25
DEBUG_MARKERS = (b"BTPA", b"DRY0", b"BOFF")

_PE32_MAGIC = 0x010B
_PE32PLUS_MAGIC = 0x020B
_METADATA_SIG = 0x424A5342  # "BSJB"
_TABLE_MANIFEST_RESOURCE = 0x28

# ECMA-335 II.24.2.6 coded index definitions: (tag_bits, tuple_of_table_ids)
_CODED_INDEXES = {
    "TypeDefOrRef": (2, (0x02, 0x01, 0x1B)),
    "HasConstant": (2, (0x04, 0x08, 0x17)),
    "HasCustomAttribute": (
        5,
        (
            0x06, 0x04, 0x01, 0x02, 0x08, 0x09, 0x0A, 0x00,
            0x0E, 0x17, 0x14, 0x11, 0x1A, 0x1B, 0x20, 0x23,
            0x26, 0x27, 0x28, 0x2A, 0x2C, 0x2B,
        ),
    ),
    "HasFieldMarshall": (1, (0x04, 0x08)),
    "HasDeclSecurity": (2, (0x02, 0x06, 0x20)),
    "MemberRefParent": (3, (0x02, 0x01, 0x1A, 0x06, 0x1B)),
    "HasSemantics": (1, (0x14, 0x17)),
    "MethodDefOrRef": (1, (0x06, 0x0A)),
    "MemberForwarded": (1, (0x04, 0x06)),
    "Implementation": (2, (0x26, 0x23, 0x27)),
    "CustomAttributeType": (3, (0x06, 0x0A)),
    "ResolutionScope": (2, (0x00, 0x1A, 0x23, 0x01)),
    "TypeOrMethodDef": (1, (0x02, 0x06)),
}


class ValidationError(ValueError):
    """Raised when a firmware image or PE container fails verification."""


def _require_range(data: bytes, offset: int, size: int, what: str) -> None:
    if offset < 0 or size < 0 or offset + size > len(data):
        raise ValidationError(
            f"Truncated or out-of-bounds {what} at offset 0x{offset:x} (size {size})"
        )


def _rva_to_offset(sections: list[tuple[int, int, int, int]], rva: int) -> int:
    for va, vsize, raw_size, raw_ptr in sections:
        span = max(vsize, raw_size)
        if va <= rva < va + span:
            delta = rva - va
            if delta >= raw_size:
                raise ValidationError(
                    f"RVA 0x{rva:x} lies in uninitialized section tail"
                )
            return raw_ptr + delta
    raise ValidationError(f"RVA 0x{rva:x} does not fall in any PE section")


def _table_row_size(
    table_id: int,
    row_counts: dict[int, int],
    str_sz: int,
    guid_sz: int,
    blob_sz: int,
) -> int:
    def idx(tid: int) -> int:
        return 2 if row_counts.get(tid, 0) < 0x10000 else 4

    def coded(name: str) -> int:
        tag_bits, tables = _CODED_INDEXES[name]
        limit = 1 << (16 - tag_bits)
        max_rows = max((row_counts.get(t, 0) for t in tables), default=0)
        return 2 if max_rows < limit else 4

    sizes = {
        0x00: 2 + str_sz + 3 * guid_sz,                                  # Module
        0x01: coded("ResolutionScope") + 2 * str_sz,                     # TypeRef
        0x02: 4 + 2 * str_sz + coded("TypeDefOrRef") + idx(0x04) + idx(0x06),  # TypeDef
        0x03: idx(0x04),                                                 # FieldPtr
        0x04: 2 + str_sz + blob_sz,                                      # Field
        0x05: idx(0x06),                                                 # MethodPtr
        0x06: 8 + str_sz + blob_sz + idx(0x08),                          # MethodDef
        0x07: idx(0x08),                                                 # ParamPtr
        0x08: 4 + str_sz,                                                # Param
        0x09: idx(0x02) + coded("TypeDefOrRef"),                         # InterfaceImpl
        0x0A: coded("MemberRefParent") + str_sz + blob_sz,               # MemberRef
        0x0B: 2 + coded("HasConstant") + blob_sz,                        # Constant
        0x0C: coded("HasCustomAttribute") + coded("CustomAttributeType") + blob_sz,  # CustomAttribute
        0x0D: coded("HasFieldMarshall") + blob_sz,                       # FieldMarshal
        0x0E: 2 + coded("HasDeclSecurity") + blob_sz,                    # DeclSecurity
        0x0F: 6 + idx(0x02),                                             # ClassLayout
        0x10: 4 + idx(0x04),                                             # FieldLayout
        0x11: blob_sz,                                                   # StandAloneSig
        0x12: idx(0x02) + idx(0x14),                                     # EventMap
        0x13: idx(0x14),                                                 # EventPtr
        0x14: 2 + str_sz + coded("TypeDefOrRef"),                        # Event
        0x15: idx(0x02) + idx(0x17),                                     # PropertyMap
        0x16: idx(0x17),                                                 # PropertyPtr
        0x17: 2 + str_sz + blob_sz,                                      # Property
        0x18: 2 + idx(0x06) + coded("HasSemantics"),                     # MethodSemantics
        0x19: idx(0x02) + 2 * coded("MethodDefOrRef"),                   # MethodImpl
        0x1A: str_sz,                                                    # ModuleRef
        0x1B: blob_sz,                                                   # TypeSpec
        0x1C: 2 + coded("MemberForwarded") + str_sz + idx(0x1A),         # ImplMap
        0x1D: 4 + idx(0x04),                                             # FieldRVA
        0x1E: 8,                                                         # ENCLog
        0x1F: 4,                                                         # ENCMap
        0x20: 16 + blob_sz + 2 * str_sz,                                 # Assembly
        0x21: 4,                                                         # AssemblyProcessor
        0x22: 12,                                                        # AssemblyOS
        0x23: 12 + 2 * blob_sz + 2 * str_sz,                             # AssemblyRef
        0x24: 4 + idx(0x23),                                             # AssemblyRefProcessor
        0x25: 12 + idx(0x23),                                            # AssemblyRefOS
        0x26: 4 + str_sz + blob_sz,                                      # File
        0x27: 8 + 2 * str_sz + coded("Implementation"),                  # ExportedType
        0x28: 8 + str_sz + coded("Implementation"),                      # ManifestResource
    }
    if table_id not in sizes:
        raise ValidationError(f"Unsupported metadata table 0x{table_id:02x}")
    return sizes[table_id]


def extract_manifest_resource(pe_bytes: bytes, resource_name: str = "firmware.bin") -> bytes:
    """Extract an embedded .NET ManifestResource from a PE32 or PE32+ image."""
    _require_range(pe_bytes, 0, 0x40, "DOS header")
    if pe_bytes[:2] != b"MZ":
        raise ValidationError("Input file is not a PE image (missing MZ header)")

    (e_lfanew,) = struct.unpack_from("<I", pe_bytes, 0x3C)
    _require_range(pe_bytes, e_lfanew, 24, "PE/COFF header")
    if pe_bytes[e_lfanew : e_lfanew + 4] != b"PE\x00\x00":
        raise ValidationError("Invalid PE signature")

    _machine, num_sections, _ts, _symptr, _nsym, size_opt_header, _chars = struct.unpack_from(
        "<HHIIIHH", pe_bytes, e_lfanew + 4
    )
    opt_off = e_lfanew + 24
    _require_range(pe_bytes, opt_off, size_opt_header, "PE optional header")
    if size_opt_header < 2:
        raise ValidationError("PE optional header too small")

    (magic,) = struct.unpack_from("<H", pe_bytes, opt_off)
    if magic == _PE32_MAGIC:
        dd_count_off = opt_off + 92
        dd_off = opt_off + 96
    elif magic == _PE32PLUS_MAGIC:
        dd_count_off = opt_off + 108
        dd_off = opt_off + 112
    else:
        raise ValidationError(f"Unsupported PE optional header magic 0x{magic:04x}")

    if dd_count_off + 4 > opt_off + size_opt_header:
        raise ValidationError("PE optional header lacks NumberOfRvaAndSizes")
    (num_rva_and_sizes,) = struct.unpack_from("<I", pe_bytes, dd_count_off)
    if num_rva_and_sizes <= 14 or dd_off + 15 * 8 > opt_off + size_opt_header:
        raise ValidationError("PE image does not contain a CLR header directory (index 14)")

    clr_rva, clr_size = struct.unpack_from("<II", pe_bytes, dd_off + 14 * 8)
    if clr_rva == 0 or clr_size < 72:
        raise ValidationError("PE image is not a .NET assembly (empty CLR header)")

    sec_table_off = opt_off + size_opt_header
    _require_range(pe_bytes, sec_table_off, num_sections * 40, "PE section headers")
    sections: list[tuple[int, int, int, int]] = []
    for i in range(num_sections):
        entry_off = sec_table_off + i * 40
        vsize, va, raw_size, raw_ptr = struct.unpack_from("<IIII", pe_bytes, entry_off + 8)
        sections.append((va, vsize, raw_size, raw_ptr))

    # IMAGE_COR20_HEADER
    clr_off = _rva_to_offset(sections, clr_rva)
    _require_range(pe_bytes, clr_off, 72, "IMAGE_COR20_HEADER")
    (cb,) = struct.unpack_from("<I", pe_bytes, clr_off)
    if cb < 72:
        raise ValidationError(f"Unexpected IMAGE_COR20_HEADER cb={cb}")
    md_rva, md_size = struct.unpack_from("<II", pe_bytes, clr_off + 8)
    res_rva, res_size = struct.unpack_from("<II", pe_bytes, clr_off + 24)
    if md_rva == 0 or md_size < 16:
        raise ValidationError("CLR header has no metadata directory")
    if res_rva == 0 or res_size == 0:
        raise ValidationError("CLR header has no managed resources directory")

    md_off = _rva_to_offset(sections, md_rva)
    _require_range(pe_bytes, md_off, md_size, "CLI metadata")
    res_off = _rva_to_offset(sections, res_rva)
    _require_range(pe_bytes, res_off, res_size, "CLI managed resources")

    # Metadata root (ECMA-335 II.24.2.1)
    (sig,) = struct.unpack_from("<I", pe_bytes, md_off)
    if sig != _METADATA_SIG:
        raise ValidationError(f"Invalid CLI metadata signature 0x{sig:08x}")
    (version_len,) = struct.unpack_from("<I", pe_bytes, md_off + 12)
    pos = md_off + 16 + ((version_len + 3) & ~3)
    _require_range(pe_bytes, pos, 4, "metadata stream count")
    _flags, num_streams = struct.unpack_from("<HH", pe_bytes, pos)
    pos += 4

    streams: dict[str, tuple[int, int]] = {}
    md_end = md_off + md_size
    for _ in range(num_streams):
        _require_range(pe_bytes, pos, 8, "metadata stream header")
        s_off, s_size = struct.unpack_from("<II", pe_bytes, pos)
        pos += 8
        nul = pe_bytes.find(b"\x00", pos, md_end)
        if nul < 0:
            raise ValidationError("Unterminated metadata stream name")
        try:
            s_name = pe_bytes[pos:nul].decode("ascii", errors="strict")
        except UnicodeDecodeError as exc:
            raise ValidationError(f"Non-ASCII metadata stream name: {exc}") from exc
        name_field_len = ((nul - pos) + 1 + 3) & ~3
        pos += name_field_len
        streams[s_name] = (md_off + s_off, s_size)

    tilde_key = "#~" if "#~" in streams else ("#-" if "#-" in streams else None)
    if tilde_key is None or "#Strings" not in streams:
        raise ValidationError("CLI metadata is missing #~ or #Strings stream")

    tilde_off, tilde_size = streams[tilde_key]
    strings_off, strings_size = streams["#Strings"]
    _require_range(pe_bytes, tilde_off, tilde_size, f"{tilde_key} stream")
    _require_range(pe_bytes, strings_off, strings_size, "#Strings stream")

    # #~ stream header (ECMA-335 II.24.2.6)
    _require_range(pe_bytes, tilde_off, 24, "#~ header")
    heap_sizes = pe_bytes[tilde_off + 6]
    valid_mask, _sorted_mask = struct.unpack_from("<QQ", pe_bytes, tilde_off + 8)
    str_sz = 4 if (heap_sizes & 0x01) else 2
    guid_sz = 4 if (heap_sizes & 0x02) else 2
    blob_sz = 4 if (heap_sizes & 0x04) else 2

    tpos = tilde_off + 24
    row_counts: dict[int, int] = {}
    for tid in range(64):
        if valid_mask & (1 << tid):
            _require_range(pe_bytes, tpos, 4, f"row count for table 0x{tid:02x}")
            (row_counts[tid],) = struct.unpack_from("<I", pe_bytes, tpos)
            tpos += 4

    if _TABLE_MANIFEST_RESOURCE not in row_counts:
        raise ValidationError("Assembly has no ManifestResource table (0x28)")

    # Advance past all tables preceding ManifestResource (0x28)
    for tid in range(_TABLE_MANIFEST_RESOURCE):
        count = row_counts.get(tid, 0)
        if count:
            row_sz = _table_row_size(tid, row_counts, str_sz, guid_sz, blob_sz)
            tpos += count * row_sz

    # Walk ManifestResource rows
    impl_tag_bits, impl_tables = _CODED_INDEXES["Implementation"]
    impl_limit = 1 << (16 - impl_tag_bits)
    impl_max = max((row_counts.get(t, 0) for t in impl_tables), default=0)
    impl_sz = 2 if impl_max < impl_limit else 4
    mr_row_sz = 8 + str_sz + impl_sz
    mr_count = row_counts[_TABLE_MANIFEST_RESOURCE]
    if tpos + mr_count * mr_row_sz > tilde_off + tilde_size:
        raise ValidationError("ManifestResource table extends past #~ stream end")
    _require_range(pe_bytes, tpos, mr_count * mr_row_sz, "ManifestResource table")

    strings_end = strings_off + strings_size
    for _ in range(mr_count):
        mr_offset, _mr_flags = struct.unpack_from("<II", pe_bytes, tpos)
        name_pos = tpos + 8
        name_idx = struct.unpack_from("<I" if str_sz == 4 else "<H", pe_bytes, name_pos)[0]
        impl_pos = name_pos + str_sz
        impl_val = struct.unpack_from("<I" if impl_sz == 4 else "<H", pe_bytes, impl_pos)[0]
        tpos += mr_row_sz

        if name_idx >= strings_size:
            raise ValidationError(f"ManifestResource #Strings index 0x{name_idx:x} out of bounds")
        s_start = strings_off + name_idx
        s_end = pe_bytes.find(b"\x00", s_start, strings_end)
        if s_end < 0:
            raise ValidationError("Unterminated string in #Strings heap")
        try:
            name = pe_bytes[s_start:s_end].decode("utf-8", errors="strict")
        except UnicodeDecodeError as exc:
            raise ValidationError(f"Invalid UTF-8 in #Strings heap: {exc}") from exc

        if name == resource_name:
            if impl_val != 0:
                raise ValidationError(
                    f"ManifestResource {resource_name!r} is not embedded (Implementation=0x{impl_val:x})"
                )
            if mr_offset + 4 > res_size:
                raise ValidationError(
                    f"ManifestResource {resource_name!r} length prefix out of bounds"
                )
            (payload_len,) = struct.unpack_from("<I", pe_bytes, res_off + mr_offset)
            if mr_offset + 4 + payload_len > res_size:
                raise ValidationError(
                    f"ManifestResource {resource_name!r} payload ({payload_len} bytes) exceeds resource directory"
                )
            start = res_off + mr_offset + 4
            return pe_bytes[start : start + payload_len]

    raise ValidationError(f"Embedded ManifestResource {resource_name!r} not found")


def find_repo_root(start: Path | None = None) -> Path:
    """Locate the enclosing git repository root."""
    cur = (start or Path(__file__)).resolve()
    if cur.is_file():
        cur = cur.parent
    for candidate in (cur, *cur.parents):
        if (candidate / ".git").exists():
            return candidate
    raise ValidationError(f"Could not locate git repository root from {cur}")


@functools.lru_cache(maxsize=4)
def _load_v250_cfgblock_cached(repo_root_str: str) -> types.ModuleType:
    """Load exact v2.5.0 gen_optical.py and cfgblock.py from git tag v2.5.0."""
    try:
        gen_src = subprocess.check_output(
            ["git", "-C", repo_root_str, "show", "v2.5.0:tools/gen_optical.py"],
            stderr=subprocess.PIPE,
        ).decode("utf-8")
        cfg_src = subprocess.check_output(
            ["git", "-C", repo_root_str, "show", "v2.5.0:tools/win_updater/cfgblock.py"],
            stderr=subprocess.PIPE,
        ).decode("utf-8")
    except (OSError, subprocess.CalledProcessError) as exc:
        raise ValidationError(
            f"Failed to load v2.5.0 cfgblock.py / gen_optical.py from git: {exc}"
        ) from exc

    gen_mod = types.ModuleType("v250_gen_optical")
    gen_mod.__file__ = "v2.5.0:tools/gen_optical.py"
    exec(compile(gen_src, gen_mod.__file__, "exec"), gen_mod.__dict__)

    cfg_mod = types.ModuleType("v250_cfgblock")
    cfg_mod.__file__ = "v2.5.0:tools/win_updater/cfgblock.py"

    saved_path = list(sys.path)
    had_gen = "gen_optical" in sys.modules
    prev_gen = sys.modules.get("gen_optical")
    sys.modules["gen_optical"] = gen_mod
    try:
        exec(compile(cfg_src, cfg_mod.__file__, "exec"), cfg_mod.__dict__)
    finally:
        sys.path[:] = saved_path
        if had_gen:
            sys.modules["gen_optical"] = prev_gen
        else:
            sys.modules.pop("gen_optical", None)

    return cfg_mod


def load_v250_cfgblock(repo_root: Path) -> types.ModuleType:
    """Return the exact v2.5.0 cfgblock module loaded from git tag v2.5.0."""
    return _load_v250_cfgblock_cached(str(Path(repo_root).resolve()))


def validate_firmware(
    image: bytes,
    repo_root: Path,
    expected_sha256: str | None = None,
) -> dict[str, object]:
    """Run all 5 v2.5.0 firmware verification checks on ``image``."""
    # 1. Cortex-M0+ vector table at offset 0
    if len(image) < 8:
        raise ValidationError(f"Firmware image too small ({len(image)} bytes)")
    sp, reset = struct.unpack_from("<II", image, 0)
    if not (0x20000000 <= sp <= 0x20004000) or (sp % 4) != 0:
        raise ValidationError(
            f"Invalid Cortex-M0+ initial SP 0x{sp:08x} "
            "(expected 4-byte aligned in 0x20000000..0x20004000)"
        )
    if not (0x00005000 < reset < 0x00020000) or (reset & 1) != 1:
        raise ValidationError(
            f"Invalid Cortex-M0+ Reset_Handler 0x{reset:08x} "
            "(expected odd Thumb address in 0x00005001..0x0001ffff)"
        )

    # 2. No debug build markers
    for marker in DEBUG_MARKERS:
        if marker in image:
            raise ValidationError(
                f"Firmware image contains debug build marker {marker.decode('ascii')!r}"
            )

    # 3. Message 0x07 template and BCD version byte 0x25
    pos = image.find(MSG07_PREFIX)
    if pos < 0:
        raise ValidationError("Message 0x07 template not found in firmware image")
    while pos >= 0:
        ver_pos = pos + len(MSG07_PREFIX)
        if ver_pos >= len(image):
            raise ValidationError("Message 0x07 template truncated before version byte")
        actual_ver = image[ver_pos]
        if actual_ver != EXPECTED_VERSION_BCD:
            raise ValidationError(
                f"Firmware version mismatch in message 0x07: expected 0x{EXPECTED_VERSION_BCD:02x} (2.5), "
                f"got 0x{actual_ver:02x}"
            )
        pos = image.find(MSG07_PREFIX, pos + 1)

    # 4. Exact v2.5.0 cfgblock.py parse & optical file round-trip check
    cfgblock = load_v250_cfgblock(repo_root)
    try:
        cfg_offset = cfgblock.find(image)
        raw_block = image[cfg_offset : cfg_offset + cfgblock.SIZE]
        hw_version, slots = cfgblock.parse(raw_block)
        if cfgblock.pack(hw_version, slots) != raw_block:
            raise ValidationError("v2.5.0 cfgblock round-trip mismatch")
    except ValidationError:
        raise
    except (SystemExit, UnicodeDecodeError, ValueError, AssertionError) as exc:
        raise ValidationError(f"v2.5.0 cfgblock check failed: {exc}") from exc

    # 5. SHA-256 verification (enforced when expected_sha256 is not None)
    actual_sha256 = hashlib.sha256(image).hexdigest()
    if expected_sha256 is not None:
        if not expected_sha256:
            raise ValidationError(
                f"Pinned SHA-256 is not set (actual firmware.bin SHA-256: {actual_sha256}); "
                "pass --allow-unpinned-sha only during initial pinning"
            )
        if actual_sha256.lower() != expected_sha256.lower():
            raise ValidationError(
                f"firmware.bin SHA-256 mismatch: expected {expected_sha256}, got {actual_sha256}"
            )

    return {
        "sha256": actual_sha256,
        "size": len(image),
        "sp": sp,
        "reset": reset,
        "cfg_offset": cfg_offset,
        "hw_version": hw_version,
        "slots": slots,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Extract and verify the official v2.5.0 EA9 firmware image."
    )
    src_group = parser.add_mutually_exclusive_group(required=True)
    src_group.add_argument(
        "--exe",
        type=Path,
        help="Path to official Community.EA9.Firmware.Updater.v2.5.0.exe",
    )
    src_group.add_argument(
        "--firmware",
        type=Path,
        help="Path to a raw firmware .bin image (skips pinned .exe SHA-256 check)",
    )
    parser.add_argument(
        "--out",
        type=Path,
        required=True,
        help="Output path for the verified firmware image",
    )
    parser.add_argument(
        "--allow-unpinned-sha",
        action="store_true",
        help="Allow --exe extraction without matching EXPECTED_V250_SHA256",
    )
    args = parser.parse_args(argv)

    try:
        repo_root = find_repo_root()
        if args.exe is not None:
            pe_bytes = args.exe.read_bytes()
            image = extract_manifest_resource(pe_bytes, "firmware.bin")
            expected_sha = None if args.allow_unpinned_sha else EXPECTED_V250_SHA256
        else:
            image = args.firmware.read_bytes()
            expected_sha = None

        info = validate_firmware(image, repo_root, expected_sha256=expected_sha)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_bytes(image)
    except (OSError, ValidationError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        raise SystemExit(1) from exc

    print(f"Verified v2.5.0 firmware ({info['size']} bytes)")
    print(f"  firmware.bin SHA-256: {info['sha256']}")
    print(f"  Vector table: SP=0x{info['sp']:08x}, Reset_Handler=0x{info['reset']:08x}")
    print(f"  CfgAnchor at 0x{info['cfg_offset']:05x}, hw_version={info['hw_version']}")
    print(f"  Wrote: {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
