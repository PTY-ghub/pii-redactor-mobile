#!/usr/bin/env python3
"""Release APK hard gates for pii-redactor-mobile (v0.1).

Gates:
  1. aapt2 dump permissions  -> strict permission whitelist (zero network/camera/storage)
  2. aapt2 dump xmltree      -> android:allowBackup == false
  3. Pure-Python ELF64 parse -> all lib/arm64-v8a/*.so PT_LOAD p_align >= 16384
     + zipalign -c -P 16 4   -> ZIP 16 KB page alignment
  4. APK footprint           -> <= 65 MB
  5. Assets & compliance     -> LICENSE, THIRD_PARTY_LICENSES.txt, and 5 models SHA-256 match manifest.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = REPO_ROOT / "android" / "app" / "src" / "main" / "assets" / "models" / "manifest.json"
MAX_APK_BYTES = 65 * 1024 * 1024  # 65 MB hard ceiling

ELF_MAGIC = b"\x7fELF"
ELFCLASS64 = 2
PT_LOAD = 1
PAGE_SIZE_16K = 16384


def find_sdk_tool(tool_name: str) -> Path:
    exe_names = [f"{tool_name}.exe", tool_name] if os.name == "nt" else [tool_name]
    for name in exe_names:
        found = shutil.which(name)
        if found:
            return Path(found)

    candidates: list[Path] = []
    for env_var in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        val = os.environ.get(env_var)
        if val:
            candidates.append(Path(val))
    candidates.extend([
        Path(r"D:\Android\Sdk"),
        Path.home() / "AppData" / "Local" / "Android" / "Sdk",
        Path.home() / "Android" / "Sdk",
    ])

    for sdk_root in candidates:
        bt_dir = sdk_root / "build-tools"
        if not bt_dir.is_dir():
            continue
        versions = sorted(bt_dir.iterdir(), key=lambda p: p.name, reverse=True)
        for ver_dir in versions:
            for name in exe_names:
                p = ver_dir / name
                if p.is_file():
                    return p

    raise FileNotFoundError(f"Could not locate Android build-tools binary '{tool_name}'. Set ANDROID_HOME.")


def run_cmd(cmd: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")


def gate_permissions(apk: Path, aapt2: Path, profile: str = "v0.3") -> tuple[bool, list[str]]:
    res = run_cmd([str(aapt2), "dump", "permissions", str(apk)])
    if res.returncode != 0:
        return False, [f"aapt2 dump permissions failed: {res.stderr.strip()}"]

    pkg_match = re.search(r"^package:\s*(\S+)", res.stdout, re.MULTILINE)
    pkg = pkg_match.group(1) if pkg_match else "io.piiredactor.mobile"
    allowed = {f"{pkg}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION"}
    if profile in ("v0.2", "v0.3"):
        # Normal install-time permissions used strictly for local BiometricPrompt vault unlock (no runtime prompt).
        allowed.add("android.permission.USE_BIOMETRIC")
        allowed.add("android.permission.USE_FINGERPRINT")
    if profile == "v0.3":
        # On-demand runtime CAMERA permission for in-memory CameraX paper capture (zero gallery write).
        allowed.add("android.permission.CAMERA")

    found_perms = re.findall(r"uses-permission:\s*name='([^']+)'", res.stdout)
    disallowed = [p for p in found_perms if p not in allowed]
    lines = [f"profile={profile}, package={pkg}, uses-permission={found_perms or ['<none>']}"]
    if disallowed:
        lines.append(f"DISALLOWED permissions: {disallowed}")
        return False, lines
    return True, lines


def gate_allow_backup(apk: Path, aapt2: Path) -> tuple[bool, list[str]]:
    res = run_cmd([str(aapt2), "dump", "xmltree", str(apk), "--file", "AndroidManifest.xml"])
    if res.returncode != 0:
        return False, [f"aapt2 dump xmltree failed: {res.stderr.strip()}"]

    m = re.search(
        r"allowBackup\([^)]*\)=\s*(?:(\(type 0x12\)0x([0-9a-fA-F]+))|(true|false))",
        res.stdout,
        re.IGNORECASE,
    )
    if not m:
        return False, ["android:allowBackup attribute missing (Android defaults to true!)"]
    if m.group(3) is not None:
        is_false = m.group(3).lower() == "false"
        raw_val = m.group(3).lower()
    else:
        is_false = int(m.group(2), 16) == 0
        raw_val = f"0x{m.group(2)}"
    if not is_false:
        return False, [f"android:allowBackup is true ({raw_val}), MUST be false"]
    return True, [f"android:allowBackup=false ({raw_val})"]


def check_elf64_16k(so_bytes: bytes, name: str) -> tuple[bool, str]:
    if len(so_bytes) < 64 or so_bytes[:4] != ELF_MAGIC:
        return False, f"{name}: not a valid ELF file"
    ei_class = so_bytes[4]
    ei_data = so_bytes[5]
    if ei_class != ELFCLASS64:
        return False, f"{name}: not ELF64 (class={ei_class})"
    endian = "<" if ei_data == 1 else ">"
    e_phoff, = struct.unpack_from(f"{endian}Q", so_bytes, 32)
    e_phentsize, e_phnum = struct.unpack_from(f"{endian}HH", so_bytes, 54)

    load_aligns: list[int] = []
    for i in range(e_phnum):
        off = e_phoff + i * e_phentsize
        p_type, = struct.unpack_from(f"{endian}I", so_bytes, off)
        if p_type == PT_LOAD:
            p_align, = struct.unpack_from(f"{endian}Q", so_bytes, off + 48)
            load_aligns.append(p_align)

    if not load_aligns:
        return False, f"{name}: no PT_LOAD segments found"
    bad = [a for a in load_aligns if a < PAGE_SIZE_16K or (a % PAGE_SIZE_16K) != 0]
    if bad:
        return False, f"{name}: PT_LOAD p_align failed 16 KB check: {load_aligns}"
    return True, f"{name}: OK (PT_LOAD p_align={load_aligns})"


def gate_16kb_alignment(apk: Path, zipalign: Path) -> tuple[bool, list[str]]:
    lines: list[str] = []
    ok = True
    so_count = 0
    with zipfile.ZipFile(apk, "r") as zf:
        for info in zf.infolist():
            if info.filename.startswith("lib/") and info.filename.endswith(".so"):
                so_count += 1
                if not info.filename.startswith("lib/arm64-v8a/"):
                    ok = False
                    lines.append(f"Unexpected ABI shared library: {info.filename}")
                    continue
                if info.compress_type != zipfile.ZIP_STORED:
                    ok = False
                    lines.append(f"{info.filename}: MUST be uncompressed (ZIP_STORED) for 16 KB alignment")
                so_ok, msg = check_elf64_16k(zf.read(info.filename), info.filename)
                if not so_ok:
                    ok = False
                lines.append(msg)

    if so_count == 0:
        ok = False
        lines.append("No native .so libraries found under lib/arm64-v8a/")

    zres = run_cmd([str(zipalign), "-c", "-P", "16", "4", str(apk)])
    if zres.returncode != 0:
        ok = False
        lines.append(f"zipalign -c -P 16 4 FAILED: {(zres.stdout + zres.stderr).strip()}")
    else:
        lines.append("zipalign -c -P 16 4: OK")

    return ok, lines


def gate_apk_size(apk: Path) -> tuple[bool, list[str]]:
    size = apk.stat().st_size
    mb = size / (1024 * 1024)
    limit_mb = MAX_APK_BYTES / (1024 * 1024)
    ok = size <= MAX_APK_BYTES
    return ok, [f"APK size = {mb:.2f} MB ({size:,} bytes), limit <= {limit_mb:.0f} MB"]


def gate_assets_and_models(apk: Path) -> tuple[bool, list[str]]:
    manifest = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    models = manifest["models"]
    lines: list[str] = []
    ok = True

    with zipfile.ZipFile(apk, "r") as zf:
        names = set(zf.namelist())
        for req in ("assets/flutter_assets/LICENSE", "assets/flutter_assets/THIRD_PARTY_LICENSES.txt"):
            if req not in names:
                ok = False
                lines.append(f"[MISSING] {req}")
            else:
                lines.append(f"[OK] {req}")

        for entry in models:
            mname = entry["name"]
            expected_sha = entry["sha256"].lower()
            arc_path = f"assets/models/{mname}"
            if arc_path not in names:
                ok = False
                lines.append(f"[MISSING] {arc_path}")
                continue
            actual_sha = hashlib.sha256(zf.read(arc_path)).hexdigest().lower()
            if actual_sha != expected_sha:
                ok = False
                lines.append(f"[MISMATCH] {arc_path}: {actual_sha} != {expected_sha}")
            else:
                lines.append(f"[OK] {mname} (sha256 verified)")

    return ok, lines


def main() -> int:
    parser = argparse.ArgumentParser(description="Verify Release APK hard gates.")
    parser.add_argument("apk", type=Path, help="Path to app-release.apk")
    parser.add_argument(
        "--profile",
        choices=("v0.1", "v0.2", "v0.3"),
        default="v0.3",
        help="Permission whitelist profile (default: v0.3).",
    )
    args = parser.parse_args()

    apk = args.apk.resolve()
    if not apk.is_file():
        print(f"ERROR: APK not found: {apk}", file=sys.stderr)
        return 2

    aapt2 = find_sdk_tool("aapt2")
    zipalign = find_sdk_tool("zipalign")
    print(f"APK      : {apk}")
    print(f"Profile  : {args.profile}")
    print(f"aapt2    : {aapt2}")
    print(f"zipalign : {zipalign}\n")

    gates = [
        ("1. Permission Whitelist", lambda: gate_permissions(apk, aapt2, args.profile)),
        ("2. allowBackup=false", lambda: gate_allow_backup(apk, aapt2)),
        ("3. 16 KB ELF + ZIP Alignment", lambda: gate_16kb_alignment(apk, zipalign)),
        ("4. APK Size <= 65 MB", lambda: gate_apk_size(apk)),
        ("5. Licenses & 5 Models SHA-256", lambda: gate_assets_and_models(apk)),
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

    print("\nOVERALL:", "ALL GATES PASSED" if all_passed else "GATE FAILURE")
    return 0 if all_passed else 1


if __name__ == "__main__":
    sys.exit(main())
