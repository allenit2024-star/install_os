#!/usr/bin/env python3
"""Generates a valid Windows COFF .rsrc .syso file embedding an .ico file
(RT_ICON + RT_GROUP_ICON) for amd64 (0x8664) or arm64 (0xAA64) with zero external tools."""
import struct
import sys

def parse_ico(ico_bytes):
    reserved, img_type, count = struct.unpack_from("<HHH", ico_bytes, 0)
    assert reserved == 0 and img_type == 1 and count > 0, "Invalid ICO header"
    entries = []
    for i in range(count):
        w, h, colors, res, planes, bpp, size, offset = struct.unpack_from("<BBBBHHII", ico_bytes, 6 + i * 16)
        data = ico_bytes[offset:offset + size]
        entries.append((w, h, colors, res, planes, bpp, size, data))
    return entries

def build_rsrc_section(entries):
    # Resource types: RT_ICON = 3, RT_GROUP_ICON = 14
    # Group icon payload: ICONDIR (6 bytes) + N * GRPICONDIRENTRY (14 bytes each)
    grp = bytearray(struct.pack("<HHH", 0, 1, len(entries)))
    for idx, (w, h, colors, res, planes, bpp, size, _) in enumerate(entries, start=1):
        grp += struct.pack("<BBBBHHIH", w, h, colors, res, planes, bpp, size, idx)

    # Build a 3-level Win32 resource directory tree:
    # Level 1: Type (3 = RT_ICON, 14 = RT_GROUP_ICON)
    # Level 2: Name/ID (1..N for RT_ICON, 1 for RT_GROUP_ICON)
    # Level 3: Language (0x0409) -> IMAGE_RESOURCE_DATA_ENTRY
    lang_id = 0x0409
    rsrc = bytearray()
    relocs = []  # offsets in rsrc holding data RVA (need IMAGE_REL_*_ADDR32NB)

    def dir_header(num_ids):
        return struct.pack("<IIHHHH", 0, 0, 0, 0, 0, num_ids)

    # Calculate layout sizes
    # Root dir: 16 + 2*8 = 32
    off_type3_dir = 32
    # Type 3 dir: 16 + N*8
    off_type14_dir = off_type3_dir + 16 + len(entries) * 8
    # Type 14 dir: 16 + 1*8 = 24
    off_lang_dirs = off_type14_dir + 24
    # (N + 1) language dirs, each 16 + 8 = 24 bytes
    off_data_entries = off_lang_dirs + (len(entries) + 1) * 24
    # (N + 1) IMAGE_RESOURCE_DATA_ENTRY, each 16 bytes
    off_payloads = off_data_entries + (len(entries) + 1) * 16

    # Root directory
    rsrc += dir_header(2)
    rsrc += struct.pack("<II", 3, 0x80000000 | off_type3_dir)
    rsrc += struct.pack("<II", 14, 0x80000000 | off_type14_dir)
    assert len(rsrc) == off_type3_dir

    # Type 3 (RT_ICON) directory
    rsrc += dir_header(len(entries))
    for i in range(len(entries)):
        rsrc += struct.pack("<II", i + 1, 0x80000000 | (off_lang_dirs + i * 24))
    assert len(rsrc) == off_type14_dir

    # Type 14 (RT_GROUP_ICON) directory
    rsrc += dir_header(1)
    rsrc += struct.pack("<II", 1, 0x80000000 | (off_lang_dirs + len(entries) * 24))
    assert len(rsrc) == off_lang_dirs

    # Language directories (N for RT_ICON + 1 for RT_GROUP_ICON)
    for i in range(len(entries) + 1):
        rsrc += dir_header(1)
        rsrc += struct.pack("<II", lang_id, off_data_entries + i * 16)
    assert len(rsrc) == off_data_entries

    # Compute payload offsets (4-byte aligned)
    payloads = [e[7] for e in entries] + [bytes(grp)]
    payload_offsets = []
    cur = off_payloads
    for p in payloads:
        payload_offsets.append(cur)
        cur += (len(p) + 3) & ~3

    # Data entries
    for idx, p in enumerate(payloads):
        relocs.append(len(rsrc))  # OffsetToData field needs ADDR32NB relocation to .rsrc
        rsrc += struct.pack("<IIII", payload_offsets[idx], len(p), 0, 0)
    assert len(rsrc) == off_payloads

    # Payloads
    for p in payloads:
        rsrc += p
        pad = (4 - (len(p) % 4)) % 4
        rsrc += b"\x00" * pad

    return bytes(rsrc), relocs

def build_coff(rsrc_bytes, relocs, arch):
    if arch == "amd64":
        machine = 0x8664
        reloc_type = 3  # IMAGE_REL_AMD64_ADDR32NB
    elif arch == "arm64":
        machine = 0xAA64
        reloc_type = 2  # IMAGE_REL_ARM64_ADDR32NB
    else:
        raise ValueError(f"Unsupported arch: {arch}")

    # COFF Header (20) + 1 Section Header (40) = 60
    raw_ptr = 60
    reloc_ptr = raw_ptr + len(rsrc_bytes)
    symtab_ptr = reloc_ptr + len(relocs) * 10

    coff_hdr = struct.pack(
        "<HHIIIHH",
        machine,
        1,              # NumberOfSections
        0,              # TimeDateStamp
        symtab_ptr,     # PointerToSymbolTable
        1,              # NumberOfSymbols
        0,              # SizeOfOptionalHeader
        0x0100,         # Characteristics (32-bit/little-endian compatible)
    )
    sec_hdr = struct.pack(
        "<8sIIIIIIHHI",
        b".rsrc\x00\x00\x00",
        0,                  # VirtualSize
        0,                  # VirtualAddress
        len(rsrc_bytes),    # SizeOfRawData
        raw_ptr,            # PointerToRawData
        reloc_ptr,          # PointerToRelocations
        0,                  # PointerToLinenumbers
        len(relocs),        # NumberOfRelocations
        0,                  # NumberOfLinenumbers
        0x40000040,         # IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_MEM_READ
    )
    reloc_table = bytearray()
    for r_off in relocs:
        reloc_table += struct.pack("<IIH", r_off, 0, reloc_type)

    # 1 symbol: ".rsrc" at index 0, section 1, storage class STATIC (3)
    symtab = struct.pack("<8sIhHBB", b".rsrc\x00\x00\x00", 0, 1, 0, 3, 0)
    strtab = struct.pack("<I", 4)  # empty string table

    return coff_hdr + sec_hdr + rsrc_bytes + bytes(reloc_table) + symtab + strtab

if __name__ == "__main__":
    ico_path, arch, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
    with open(ico_path, "rb") as f:
        entries = parse_ico(f.read())
    rsrc_bytes, relocs = build_rsrc_section(entries)
    coff = build_coff(rsrc_bytes, relocs, arch)
    with open(out_path, "wb") as f:
        f.write(coff)
    print(f"Generated {out_path} ({len(coff)} bytes, {len(entries)} icon frames, arch={arch})")
