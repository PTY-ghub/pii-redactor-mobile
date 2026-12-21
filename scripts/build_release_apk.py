#!/usr/bin/env python3
"""Build versioned arm64-v8a Release APK and verify all v0.3 hard gates.

Output filename format:
  build/app/outputs/flutter-apk/<applicationId>-v<versionName>+<versionCode>-arm64-v8a-release.apk
"""

from __future__ import annotations

import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PUBSPEC = ROOT / "pubspec.yaml"
GRADLE = ROOT / "android" / "app" / "build.gradle.kts"
RAW_APK = ROOT / "build" / "app" / "outputs" / "flutter-apk" / "app-release.apk"


def parse_version() -> tuple[str, str]:
    text = PUBSPEC.read_text(encoding="utf-8")
    m = re.search(r"^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)", text, re.MULTILINE)
    if not m:
        raise RuntimeError("Could not parse version: X.Y.Z+N from pubspec.yaml")
    return m.group(1), m.group(2)


def parse_application_id() -> str:
    text = GRADLE.read_text(encoding="utf-8")
    m = re.search(r'applicationId\s*=\s*"([^"]+)"', text)
    if not m:
        raise RuntimeError("Could not parse applicationId from android/app/build.gradle.kts")
    return m.group(1)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    app_id = parse_application_id()
    ver_name, ver_code = parse_version()
    out_name = f"{app_id}-v{ver_name}+{ver_code}-arm64-v8a-release.apk"
    out_apk = RAW_APK.parent / out_name

    print(f"[BUILD] Package : {app_id}")
    print(f"[BUILD] Version : v{ver_name} (build {ver_code})")
    print(f"[BUILD] Target  : android-arm64 (release)")

    flutter_cmd = "flutter.bat" if sys.platform == "win32" else "flutter"
    res = subprocess.run(
        [flutter_cmd, "build", "apk", "--release", "--target-platform", "android-arm64"],
        cwd=ROOT,
    )
    if res.returncode != 0:
        return res.returncode

    if not RAW_APK.is_file():
        print(f"ERROR: Expected APK not found at {RAW_APK}", file=sys.stderr)
        return 1

    shutil.copy2(RAW_APK, out_apk)
    size_bytes = out_apk.stat().st_size
    size_mb = size_bytes / (1024 * 1024)
    digest = sha256_file(out_apk)

    gate_res = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "verify_apk_gates.py"), str(out_apk), "--profile", "v0.3"],
        cwd=ROOT,
    )
    if gate_res.returncode != 0:
        return gate_res.returncode

    print("\n================ RELEASE ARTIFACT SUMMARY ================")
    print(f"Package ID   : {app_id}")
    print(f"Version Name : {ver_name}")
    print(f"Version Code : {ver_code}")
    print(f"ABI          : arm64-v8a")
    print(f"Size         : {size_mb:.2f} MB ({size_bytes:,} bytes)")
    print(f"SHA-256      : {digest}")
    print(f"APK Path     : {out_apk}")
    print("==========================================================")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
