#!/usr/bin/env python3
"""Release IPA hard gates for pii-redactor-mobile (Phase 2a iOS).

Gates:
  1. IPA footprint            -> <= 20 MB (20,971,520 bytes)
  2. Zero Android models      -> zero *.onnx and zero ppocr_keys_v1.txt in archive
  3. Mach-O arm64-only audit  -> Payload/Runner.app/Runner Thin/Fat slices all CPU_TYPE_ARM64 (0x0100000C)
  4. Info.plist compliance    -> required Scene/Document/UTType(.piivault)/InPlace=false/FileSharing=false;
                                 forbidden Camera/PhotoLibraryRead/Mic/Location/NSAllowsArbitraryLoads=true
  5. License assets           -> flutter_assets contains LICENSE and THIRD_PARTY_LICENSES.txt
  6. Zero 3rd-party frameworks-> Payload/Runner.app/Frameworks/ only allows Flutter.framework & App.framework
"""

from __future__ import annotations

import argparse
import plistlib
import struct
import sys
import zipfile
from pathlib import Path

MAX_IPA_BYTES = 20 * 1024 * 1024  # 20,971,520 bytes
CPU_TYPE_ARM64 = 0x0100000C

MH_MAGIC_64_LE = 0xFEEDFACF
MH_CIGAM_64_BE = 0xCFFAEDFE
FAT_MAGIC_BE = 0xCAFEBABE
FAT_CIGAM_LE = 0xBEBAFECA
FAT_MAGIC_64_BE = 0xCAFEBABF
FAT_CIGAM_64_LE = 0xBFBAFECA


def gate_ipa_size(ipa: Path) -> tuple[bool, list[str]]:
    size = ipa.stat().st_size
    mb = size / (1024 * 1024)
    ok = size <= MAX_IPA_BYTES
    return ok, [f"IPA size = {mb:.2f} MB ({size:,} bytes), limit <= 20 MB ({MAX_IPA_BYTES:,} bytes)"]


def gate_zero_models(names: set[str]) -> tuple[bool, list[str]]:
    forbidden = sorted(
        n for n in names
        if n.lower().endswith(".onnx") or Path(n).name == "ppocr_keys_v1.txt"
    )
    if forbidden:
        return False, [f"FORBIDDEN Android model files found in IPA: {forbidden}"]
    return True, ["Zero .onnx and zero ppocr_keys_v1.txt in IPA archive"]


def gate_macho_arm64_only(zf: zipfile.ZipFile) -> tuple[bool, list[str]]:
    bin_path = "Payload/Runner.app/Runner"
    if bin_path not in zf.namelist():
        return False, [f"Missing main executable: {bin_path}"]

    data = zf.read(bin_path)
    if len(data) < 16:
        return False, [f"{bin_path}: binary too small ({len(data)} bytes)"]

    magic_be, = struct.unpack_from(">I", data, 0)
    magic_le, = struct.unpack_from("<I", data, 0)
    slices: list[int] = []

    if magic_le == MH_MAGIC_64_LE:
        cputype, = struct.unpack_from("<I", data, 4)
        slices.append(cputype)
    elif magic_be == MH_MAGIC_64_LE or magic_be == MH_CIGAM_64_BE:
        # Handle big-endian 64-bit Mach-O header
        endian = ">" if magic_be == MH_MAGIC_64_LE else "<"
        cputype, = struct.unpack_from(f"{endian}I", data, 4)
        slices.append(cputype)
    elif magic_be in (FAT_MAGIC_BE, FAT_MAGIC_64_BE) or magic_le in (FAT_CIGAM_LE, FAT_CIGAM_64_LE):
        is_be = magic_be in (FAT_MAGIC_BE, FAT_MAGIC_64_BE)
        endian = ">" if is_be else "<"
        is_64 = magic_be == FAT_MAGIC_64_BE or magic_le == FAT_CIGAM_64_LE
        nfat_arch, = struct.unpack_from(f"{endian}I", data, 4)
        stride = 32 if is_64 else 20
        for i in range(nfat_arch):
            off = 8 + i * stride
            if off + 4 > len(data):
                return False, [f"{bin_path}: truncated fat header at slice {i}"]
            cputype, = struct.unpack_from(f"{endian}I", data, off)
            slices.append(cputype)
    else:
        return False, [f"{bin_path}: unrecognized Mach-O magic 0x{magic_be:08X} (LE 0x{magic_le:08X})"]

    if not slices:
        return False, [f"{bin_path}: zero Mach-O slices found"]

    bad = [hex(c) for c in slices if c != CPU_TYPE_ARM64]
    if bad:
        return False, [f"{bin_path}: non-arm64 slices found: {bad} (all={[hex(c) for c in slices]})"]
    return True, [f"{bin_path}: arm64-only OK (slices={[hex(c) for c in slices]})"]


def gate_info_plist(zf: zipfile.ZipFile) -> tuple[bool, list[str]]:
    plist_path = "Payload/Runner.app/Info.plist"
    if plist_path not in zf.namelist():
        return False, [f"Missing {plist_path}"]

    plist = plistlib.loads(zf.read(plist_path))
    lines: list[str] = []
    ok = True

    if "UIApplicationSceneManifest" not in plist:
        ok = False
        lines.append("[FAIL] Missing UIApplicationSceneManifest")
    else:
        lines.append("[OK] UIApplicationSceneManifest present")

    if not plist.get("CFBundleDocumentTypes"):
        ok = False
        lines.append("[FAIL] Missing CFBundleDocumentTypes")
    else:
        lines.append("[OK] CFBundleDocumentTypes present")

    exported_ut = plist.get("UTExportedTypeDeclarations") or []
    has_piivault = False
    for decl in exported_ut:
        tag_spec = decl.get("UTTypeTagSpecification") or {}
        exts = tag_spec.get("public.filename-extension") or []
        if isinstance(exts, str):
            exts = [exts]
        if "piivault" in [e.lower() for e in exts]:
            has_piivault = True
            break
    if not has_piivault:
        ok = False
        lines.append("[FAIL] UTExportedTypeDeclarations missing .piivault extension")
    else:
        lines.append("[OK] UTExportedTypeDeclarations declares .piivault")

    if plist.get("LSSupportsOpeningDocumentsInPlace") is not False:
        ok = False
        lines.append(f"[FAIL] LSSupportsOpeningDocumentsInPlace must be false (got {plist.get('LSSupportsOpeningDocumentsInPlace')!r})")
    else:
        lines.append("[OK] LSSupportsOpeningDocumentsInPlace == false")

    if plist.get("UIFileSharingEnabled") is not False:
        ok = False
        lines.append(f"[FAIL] UIFileSharingEnabled must be false (got {plist.get('UIFileSharingEnabled')!r})")
    else:
        lines.append("[OK] UIFileSharingEnabled == false")

    if plist.get("UIStatusBarStyle") != "UIStatusBarStyleDarkContent":
        ok = False
        lines.append(
            f"[FAIL] UIStatusBarStyle must be 'UIStatusBarStyleDarkContent' (got {plist.get('UIStatusBarStyle')!r})"
        )
    else:
        lines.append("[OK] UIStatusBarStyle == UIStatusBarStyleDarkContent")

    forbidden_exact = (
        "NSCameraUsageDescription",
        "NSPhotoLibraryUsageDescription",
        "NSMicrophoneUsageDescription",
    )
    for key in forbidden_exact:
        if key in plist:
            ok = False
            lines.append(f"[FAIL] Forbidden permission key present: {key}")
    for key in sorted(plist.keys()):
        if key.startswith("NSLocation"):
            ok = False
            lines.append(f"[FAIL] Forbidden location permission key present: {key}")

    ats = plist.get("NSAppTransportSecurity")
    if isinstance(ats, dict) and ats.get("NSAllowsArbitraryLoads") is True:
        ok = False
        lines.append("[FAIL] NSAppTransportSecurity.NSAllowsArbitraryLoads == true is forbidden")
    else:
        lines.append("[OK] Zero forbidden permissions and zero NSAllowsArbitraryLoads")

    return ok, lines


def gate_licenses(names: set[str]) -> tuple[bool, list[str]]:
    base = "Payload/Runner.app/Frameworks/App.framework/flutter_assets"
    required = (f"{base}/LICENSE", f"{base}/THIRD_PARTY_LICENSES.txt")
    lines: list[str] = []
    ok = True
    for req in required:
        if req not in names:
            ok = False
            lines.append(f"[MISSING] {req}")
        else:
            lines.append(f"[OK] {req}")
    return ok, lines


def gate_frameworks_whitelist(names: set[str]) -> tuple[bool, list[str]]:
    prefix = "Payload/Runner.app/Frameworks/"
    allowed = {"Flutter.framework", "App.framework"}
    found_top: set[str] = set()
    for n in names:
        if n.startswith(prefix):
            rest = n[len(prefix):]
            if not rest:
                continue
            top = rest.split("/", 1)[0]
            if top:
                found_top.add(top)
    unexpected = sorted(found_top - allowed)
    missing = sorted(allowed - found_top)
    lines = [f"Frameworks found: {sorted(found_top)}"]
    ok = True
    if unexpected:
        ok = False
        lines.append(f"[FAIL] Unexpected third-party frameworks/files: {unexpected}")
    if missing:
        ok = False
        lines.append(f"[FAIL] Missing required frameworks: {missing}")
    return ok, lines


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify iOS Release IPA hard gates.")
    parser.add_argument("ipa", type=Path, help="Path to unsigned arm64 .ipa")
    args = parser.parse_args()

    ipa = args.ipa.resolve()
    if not ipa.is_file():
        print(f"ERROR: IPA not found: {ipa}", file=sys.stderr)
        return 2

    print(f"IPA: {ipa}\n")
    with zipfile.ZipFile(ipa, "r") as zf:
        names = set(zf.namelist())
        gates = [
            ("1. IPA Size <= 20 MB", lambda: gate_ipa_size(ipa)),
            ("2. Zero Android Models", lambda: gate_zero_models(names)),
            ("3. Mach-O arm64-only", lambda: gate_macho_arm64_only(zf)),
            ("4. Info.plist Compliance", lambda: gate_info_plist(zf)),
            ("5. Licenses in flutter_assets", lambda: gate_licenses(names)),
            ("6. Frameworks Whitelist", lambda: gate_frameworks_whitelist(names)),
        ]

        all_passed = True
        for title, fn in gates:
            passed, details = fn()
            status = "PASS" if passed else "FAIL"
            print(f"[{status}] {title}")
            for line in details:
                print(f"       {line}")
            if not passed:
                all_passed = False

    print("\nOVERALL:", "ALL IPA GATES PASSED" if all_passed else "IPA GATE FAILURE")
    return 0 if all_passed else 1


if __name__ == "__main__":
    sys.exit(main())
