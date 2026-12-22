#!/usr/bin/env python3
"""Fetch and verify the 5 offline models declared in android/app/src/main/assets/models/manifest.json.

Supports:
  1. --local-dir <dir>   Copy from a local directory (e.g. desktop models dir).
  2. --local-zip <zip>   Extract from a local models-v1.zip archive.
  3. --url <url>         Download zip from a release URL (default: GitHub Release tag).
  4. --verify-only       Only verify existing files in android/app/src/main/assets/models/.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import sys
import tempfile
import urllib.request
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
MODELS_DIR = REPO_ROOT / "android" / "app" / "src" / "main" / "assets" / "models"
MANIFEST_PATH = MODELS_DIR / "manifest.json"
DEFAULT_DESKTOP_MODELS_DIR = Path(r"D:\Projects\pii-redactor\models")
DEFAULT_RELEASE_URL = (
    "https://github.com/potongyou/pii-redactor-mobile/releases/download/"
    "assets-models-v1/models-v1.zip"
)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().lower()


def load_manifest() -> list[dict]:
    data = json.loads(MANIFEST_PATH.read_text(encoding="utf-8"))
    if data.get("schema_version") != 1 or not isinstance(data.get("models"), list):
        raise ValueError(f"Invalid manifest schema: {MANIFEST_PATH}")
    return data["models"]


def verify_models(entries: list[dict]) -> bool:
    all_ok = True
    for entry in entries:
        name = entry["name"]
        expected_sha = entry["sha256"].lower()
        expected_bytes = int(entry.get("bytes", 0))
        target = MODELS_DIR / name
        if not target.is_file():
            print(f"[MISSING] {name}")
            all_ok = False
            continue
        actual_bytes = target.stat().st_size
        actual_sha = sha256_file(target)
        if actual_sha != expected_sha or (expected_bytes > 0 and actual_bytes != expected_bytes):
            print(
                f"[MISMATCH] {name}: sha={actual_sha} (expected {expected_sha}), "
                f"bytes={actual_bytes} (expected {expected_bytes})"
            )
            all_ok = False
        else:
            print(f"[OK] {name} ({actual_bytes:,} bytes)")
    return all_ok


def copy_from_dir(src_dir: Path, entries: list[dict]) -> None:
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    for entry in entries:
        name = entry["name"]
        src = src_dir / name
        if not src.is_file():
            raise FileNotFoundError(f"Model not found in local dir: {src}")
        dst = MODELS_DIR / name
        tmp = MODELS_DIR / f"{name}.tmp"
        shutil.copy2(src, tmp)
        tmp.replace(dst)


def extract_from_zip(zip_path: Path, entries: list[dict]) -> None:
    MODELS_DIR.mkdir(parents=True, exist_ok=True)
    needed = {entry["name"] for entry in entries}
    with zipfile.ZipFile(zip_path, "r") as zf:
        by_basename = {Path(info.filename).name: info for info in zf.infolist() if not info.is_dir()}
        for name in sorted(needed):
            if name not in by_basename:
                raise FileNotFoundError(f"Model {name} missing from zip {zip_path}")
            tmp = MODELS_DIR / f"{name}.tmp"
            with zf.open(by_basename[name], "r") as src, tmp.open("wb") as dst:
                shutil.copyfileobj(src, dst, length=1024 * 1024)
            tmp.replace(MODELS_DIR / name)


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch and verify offline ONNX models.")
    parser.add_argument("--local-dir", type=Path, default=None, help="Copy models from local directory.")
    parser.add_argument("--local-zip", type=Path, default=None, help="Extract models from local zip archive.")
    parser.add_argument("--url", type=str, default=None, help="Download models zip from URL.")
    parser.add_argument("--verify-only", action="store_true", help="Only verify models already in android/app/src/main/assets/models/.")
    args = parser.parse_args()

    entries = load_manifest()

    if args.verify_only:
        return 0 if verify_models(entries) else 1

    if args.local_dir is not None:
        print(f"Copying models from local dir: {args.local_dir}")
        copy_from_dir(args.local_dir, entries)
    elif args.local_zip is not None:
        print(f"Extracting models from local zip: {args.local_zip}")
        extract_from_zip(args.local_zip, entries)
    elif args.url is not None:
        print(f"Downloading models from URL: {args.url}")
        with tempfile.TemporaryDirectory() as td:
            zpath = Path(td) / "models-v1.zip"
            urllib.request.urlretrieve(args.url, zpath)
            extract_from_zip(zpath, entries)
    else:
        if DEFAULT_DESKTOP_MODELS_DIR.is_dir() and all(
            (DEFAULT_DESKTOP_MODELS_DIR / e["name"]).is_file() for e in entries
        ):
            print(f"Using local desktop models dir: {DEFAULT_DESKTOP_MODELS_DIR}")
            copy_from_dir(DEFAULT_DESKTOP_MODELS_DIR, entries)
        elif verify_models(entries):
            print("All models already present and verified.")
            return 0
        else:
            print(f"Downloading models from default release URL: {DEFAULT_RELEASE_URL}")
            with tempfile.TemporaryDirectory() as td:
                zpath = Path(td) / "models-v1.zip"
                urllib.request.urlretrieve(DEFAULT_RELEASE_URL, zpath)
                extract_from_zip(zpath, entries)

    ok = verify_models(entries)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
