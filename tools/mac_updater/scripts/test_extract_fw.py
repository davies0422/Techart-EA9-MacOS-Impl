#!/usr/bin/env python3
"""Unit tests for tools/mac_updater/scripts/extract_fw.py."""

import contextlib
import hashlib
import io
from pathlib import Path
import struct
import sys
import tempfile
import unittest

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import extract_fw  # noqa: E402


def _build_valid_v250_firmware(
    *,
    sp: int = 0x20004000,
    reset: int = 0x00005101,
    version_bcd: int = 0x25,
    extra_bytes: bytes = b"",
) -> bytes:
    """Build a synthetic firmware image satisfying all v2.5.0 validation checks."""
    cfgblock = extract_fw.load_v250_cfgblock(REPO_ROOT)
    slots = [
        (50, "Leica Summilux-M 50mm f/1.4", 47.5),
        (35, "Leica Summicron-M 35mm f/2", 32.5),
        (0, "", 0),
        (0, "", 0),
        (0, "", 0),
        (0, "", 0),
        (0, "", 0),
        (0, "", 0),
    ]
    block = cfgblock.pack(2, slots)

    buf = bytearray()
    # Cortex-M0+ vector table at offset 0
    buf += struct.pack("<II", sp, reset)
    buf += b"\x00" * 0x100
    # Message 0x07 template + version byte
    buf += extract_fw.MSG07_PREFIX + bytes([version_bcd])
    buf += b"\x10\xa0\x63\xc5"
    buf += extra_bytes
    buf += b"\x00" * 0x40
    # Exact v2.5.0 lens configuration block
    buf += block
    buf += b"\x00" * 0x40
    return bytes(buf)


def _build_synthetic_dotnet_pe(resources: dict[str, bytes]) -> bytes:
    """Build a minimal valid PE32 + .NET COR20 + ManifestResource executable."""
    # Build #Strings heap and resources blob
    strings_heap = bytearray(b"\x00")
    res_blob = bytearray()
    manifest_rows = bytearray()

    for name, payload in resources.items():
        name_idx = len(strings_heap)
        strings_heap += name.encode("utf-8") + b"\x00"

        res_offset = len(res_blob)
        res_blob += struct.pack("<I", len(payload)) + payload

        # ManifestResource row (heap_sizes == 0 -> 2-byte Name, 2-byte Implementation):
        # Offset (u32), Flags (u32), Name (u16), Implementation (u16 = 0 embedded)
        manifest_rows += struct.pack("<IIHH", res_offset, 0x00000001, name_idx, 0)

    # Pad #Strings to 4-byte boundary
    while len(strings_heap) % 4:
        strings_heap.append(0)

    # Build #~ stream with table 0x00 (Module, 1 row) and table 0x28 (ManifestResource)
    valid_mask = (1 << 0x00) | (1 << 0x28)
    sorted_mask = 0
    module_row = bytes(10)  # Gen(2) + Name(2) + Mvid(2) + EncId(2) + EncBaseId(2)
    tilde_stream = bytearray()
    tilde_stream += struct.pack("<IBBBBQQ", 0, 2, 0, 0, 1, valid_mask, sorted_mask)
    tilde_stream += struct.pack("<II", 1, len(resources))
    tilde_stream += module_row
    tilde_stream += manifest_rows
    while len(tilde_stream) % 4:
        tilde_stream.append(0)

    # Build Metadata Root (BSJB)
    version = b"v4.0.30319\x00\x00"
    md_header = bytearray()
    md_header += struct.pack("<IHHII", 0x424A5342, 1, 1, 0, len(version))
    md_header += version
    md_header += struct.pack("<HH", 0, 2)  # flags=0, num_streams=2

    stream1_name = b"#~\x00\x00"
    stream2_name = b"#Strings\x00\x00\x00\x00"
    streams_data_offset = len(md_header) + (8 + len(stream1_name)) + (8 + len(stream2_name))

    tilde_offset = streams_data_offset
    strings_offset = tilde_offset + len(tilde_stream)

    metadata = bytearray(md_header)
    metadata += struct.pack("<II", tilde_offset, len(tilde_stream)) + stream1_name
    metadata += struct.pack("<II", strings_offset, len(strings_heap)) + stream2_name
    metadata += tilde_stream
    metadata += strings_heap

    # Assemble .text section at RVA 0x2000, file offset 0x200
    section_rva = 0x2000
    section_raw_ptr = 0x200

    clr_size = 72
    md_rel = clr_size
    res_rel = md_rel + len(metadata)

    clr_header = bytearray(clr_size)
    struct.pack_into("<IHH", clr_header, 0, clr_size, 2, 5)
    struct.pack_into("<II", clr_header, 8, section_rva + md_rel, len(metadata))
    struct.pack_into("<II", clr_header, 16, 1, 0)  # flags=ILONLY, entrypoint=0
    struct.pack_into("<II", clr_header, 24, section_rva + res_rel, len(res_blob))

    section_data = bytes(clr_header) + bytes(metadata) + bytes(res_blob)

    # Assemble DOS + PE32 + Optional Header + Section Table
    e_lfanew = 0x80
    dos = bytearray(e_lfanew)
    dos[0:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3C, e_lfanew)

    pe_sig = b"PE\x00\x00"
    size_opt_header = 224  # PE32 standard (96 + 16 * 8)
    coff = struct.pack("<HHIIIHH", 0x014C, 1, 0, 0, 0, size_opt_header, 0x0102)

    opt = bytearray(size_opt_header)
    struct.pack_into("<H", opt, 0, 0x010B)  # PE32 magic
    struct.pack_into("<I", opt, 92, 16)  # NumberOfRvaAndSizes
    # Data directory 14: IMAGE_DIRECTORY_ENTRY_COM_DESCRIPTOR
    struct.pack_into("<II", opt, 96 + 14 * 8, section_rva, clr_size)

    sec_hdr = bytearray(40)
    sec_hdr[0:8] = b".text\x00\x00\x00"
    struct.pack_into(
        "<IIII",
        sec_hdr,
        8,
        len(section_data),
        section_rva,
        len(section_data),
        section_raw_ptr,
    )

    headers = bytes(dos) + pe_sig + coff + bytes(opt) + bytes(sec_hdr)
    assert len(headers) <= section_raw_ptr
    pe = headers + b"\x00" * (section_raw_ptr - len(headers)) + section_data
    return pe


class TestExtractFirmware(unittest.TestCase):
    def test_extract_manifest_resource_from_pe(self):
        expected_fw = b"\x00\x40\x00\x20\x01\x51\x00\x00" + bytes(range(256))
        pe_bytes = _build_synthetic_dotnet_pe(
            {
                "changelog.txt": b"v2.5.0 changelog\n",
                "firmware.bin": expected_fw,
                "hw_version.jpg": b"\xff\xd8\xff\xd9",
            }
        )
        extracted = extract_fw.extract_manifest_resource(pe_bytes, "firmware.bin")
        self.assertEqual(extracted, expected_fw)

    def test_validate_accepts_valid_v250_image(self):
        image = _build_valid_v250_firmware()
        expected_sha = hashlib.sha256(image).hexdigest()
        info = extract_fw.validate_firmware(image, REPO_ROOT, expected_sha256=expected_sha)
        self.assertEqual(info["sha256"], expected_sha)
        self.assertEqual(info["hw_version"], 2)

    def test_validate_rejects_v240_version_byte(self):
        image = _build_valid_v250_firmware(version_bcd=0x24)
        with self.assertRaises(extract_fw.ValidationError) as ctx:
            extract_fw.validate_firmware(image, REPO_ROOT, expected_sha256=None)
        self.assertIn("0x25", str(ctx.exception))
        self.assertIn("0x24", str(ctx.exception))

    def test_validate_rejects_debug_markers(self):
        for marker in (b"BTPA", b"DRY0", b"BOFF"):
            with self.subTest(marker=marker):
                image = _build_valid_v250_firmware(extra_bytes=b"abc" + marker + b"xyz")
                with self.assertRaises(extract_fw.ValidationError) as ctx:
                    extract_fw.validate_firmware(image, REPO_ROOT, expected_sha256=None)
                self.assertIn(marker.decode("ascii"), str(ctx.exception))

    def test_validate_rejects_bad_vector_table(self):
        bad_cases = [
            ("sp_too_low", 0x1FFFFFFC, 0x00005101),
            ("sp_too_high", 0x20004004, 0x00005101),
            ("sp_unaligned", 0x20003FFE, 0x00005101),
            ("reset_too_low", 0x20004000, 0x00005000),
            ("reset_too_high", 0x20004000, 0x00020001),
            ("reset_not_thumb", 0x20004000, 0x00005100),
        ]
        for label, sp, reset in bad_cases:
            with self.subTest(case=label):
                image = _build_valid_v250_firmware(sp=sp, reset=reset)
                with self.assertRaises(extract_fw.ValidationError):
                    extract_fw.validate_firmware(image, REPO_ROOT, expected_sha256=None)

    def test_validate_enforces_pinned_sha256_on_exe_path(self):
        image = _build_valid_v250_firmware()
        pe_bytes = _build_synthetic_dotnet_pe({"firmware.bin": image})
        wrong_sha = "0" * 64

        with self.assertRaises(extract_fw.ValidationError) as ctx:
            extract_fw.validate_firmware(image, REPO_ROOT, expected_sha256=wrong_sha)
        self.assertIn("SHA-256", str(ctx.exception))

        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            exe_path = tmp / "updater.exe"
            fw_path = tmp / "custom.bin"
            out_exe = tmp / "out_exe.bin"
            out_fw = tmp / "out_fw.bin"
            exe_path.write_bytes(pe_bytes)
            fw_path.write_bytes(image)

            # On --exe path without --allow-unpinned-sha, mismatched pinned SHA fails
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                with self.assertRaises(SystemExit) as exit_ctx:
                    extract_fw.main(["--exe", str(exe_path), "--out", str(out_exe)])
            self.assertNotEqual(exit_ctx.exception.code, 0)
            self.assertIn("SHA-256", err_buf.getvalue())
            self.assertFalse(out_exe.exists())

            # On --exe path with --allow-unpinned-sha, extraction succeeds
            out_buf = io.StringIO()
            with contextlib.redirect_stdout(out_buf):
                rc = extract_fw.main(
                    ["--exe", str(exe_path), "--out", str(out_exe), "--allow-unpinned-sha"]
                )
            self.assertEqual(rc, 0)
            self.assertEqual(out_exe.read_bytes(), image)

            # On --firmware path, pinned SHA is not enforced and succeeds
            out_buf = io.StringIO()
            with contextlib.redirect_stdout(out_buf):
                rc = extract_fw.main(["--firmware", str(fw_path), "--out", str(out_fw)])
            self.assertEqual(rc, 0)
            self.assertEqual(out_fw.read_bytes(), image)

            # Unwritable --out (directory path) is caught cleanly as SystemExit(1)
            err_buf = io.StringIO()
            with contextlib.redirect_stderr(err_buf):
                with self.assertRaises(SystemExit) as exit_ctx:
                    extract_fw.main(["--firmware", str(fw_path), "--out", str(tmp)])
            self.assertEqual(exit_ctx.exception.code, 1)
            self.assertIn("ERROR:", err_buf.getvalue())

    def test_validate_rejects_missing_msg07_template(self):
        image = bytearray(_build_valid_v250_firmware())
        pos = image.find(extract_fw.MSG07_PREFIX)
        self.assertGreaterEqual(pos, 0)
        image[pos] ^= 0xFF
        with self.assertRaises(extract_fw.ValidationError) as ctx:
            extract_fw.validate_firmware(bytes(image), REPO_ROOT, expected_sha256=None)
        self.assertIn("0x07", str(ctx.exception))

    def test_validate_rejects_corrupt_cfgblock(self):
        base = _build_valid_v250_firmware()
        cfg_pos = base.find(b"CfgAnchor\x00")
        self.assertGreaterEqual(cfg_pos, 0)

        with self.subTest(case="corrupt_optical_byte"):
            image = bytearray(base)
            # Slot 0 optical file starts at HEADER(12) + focal(2) + NAME_FIELD(64)
            image[cfg_pos + 12 + 2 + 64 + 10] ^= 0xFF
            with self.assertRaises(extract_fw.ValidationError):
                extract_fw.validate_firmware(bytes(image), REPO_ROOT, expected_sha256=None)

        with self.subTest(case="non_ascii_slot_name"):
            image = bytearray(base)
            # Slot 0 name starts at HEADER(12) + focal(2)
            image[cfg_pos + 12 + 2] = 0xFF
            with self.assertRaises(extract_fw.ValidationError) as ctx:
                extract_fw.validate_firmware(bytes(image), REPO_ROOT, expected_sha256=None)
            self.assertIs(type(ctx.exception), extract_fw.ValidationError)


if __name__ == "__main__":
    unittest.main()
