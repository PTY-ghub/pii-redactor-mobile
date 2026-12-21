#!/usr/bin/env python3
"""Phase 0 Accuracy & IoU Probe on 22 degraded synthetic documents.

Compares Pure-Dart DbNetPostProcessor + CtcDecoder against Desktop RapidOCR
(OpenCV + pyclipper) on the exact same PP-OCRv4 ONNX model outputs, and verifies:
  1. Strong-format PII recall == 100%
  2. Barcode / QR recall      == 100%
  3. Box overlap IoU vs Desktop RapidOCR baseline >= 0.90
"""

from __future__ import annotations

import json
import math
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import cv2
import numpy as np
import onnxruntime as ort
import zxingcpp
from PIL import Image, ImageDraw, ImageFilter, ImageFont

REPO_ROOT = Path(__file__).resolve().parent.parent
MODELS_DIR = REPO_ROOT / "assets" / "models"
DART_EXE = Path(r"D:\SDK\flutter\bin\dart.bat") if os.name == "nt" else Path("dart")


def load_font(size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    candidates = [
        r"C:\Windows\Fonts\msyh.ttc",
        r"C:\Windows\Fonts\simhei.ttf",
        r"C:\Windows\Fonts\simsun.ttc",
        r"C:\Windows\Fonts\arial.ttf",
    ]
    for p in candidates:
        if Path(p).is_file():
            return ImageFont.truetype(p, size=size)
    return ImageFont.load_default()


def make_qr_patch(data: str, size: int = 160) -> Image.Image:
    bc = zxingcpp.write_barcode(zxingcpp.BarcodeFormat.QRCode, data, width=size, height=size)
    arr = np.asarray(bc, dtype=np.uint8)
    if arr.ndim == 2:
        arr = cv2.cvtColor(arr, cv2.COLOR_GRAY2RGB)
    return Image.fromarray(arr)


def make_code128_patch(data: str, width: int = 320, height: int = 90) -> Image.Image:
    bc = zxingcpp.write_barcode(zxingcpp.BarcodeFormat.Code128, data, width=width, height=height)
    arr = np.asarray(bc, dtype=np.uint8)
    if arr.ndim == 2:
        arr = cv2.cvtColor(arr, cv2.COLOR_GRAY2RGB)
    return Image.fromarray(arr)


def build_22_corpus() -> list[dict]:
    """Generate 22 degraded synthetic documents covering Phase 0 gate scenarios."""
    samples: list[dict] = []

    specs = [
        # (id, desc, w, h, bg, fg, font_sz, angle, blur, noise, lines, barcode_kind)
        ("01_medical_report", "体检报告标准件", 1200, 1600, (255, 255, 255), (20, 20, 20), 34, 0.0, 0.0, 0,
         ["体检报告单", "姓名：张伟", "身份证号：11010519900307651X", "手机号：13812345678", "邮箱：zhangwei@example.com"], "qr"),
        ("02_outpatient_slip", "医院门诊单", 1200, 1500, (252, 250, 245), (30, 30, 30), 32, 0.0, 0.0, 0,
         ["门诊收费票据", "就诊人：李明", "电话：13900112233", "银行卡：6222021001112345678"], "code128"),
        ("03_lab_report", "检验科报告单", 1200, 1600, (255, 255, 255), (15, 15, 15), 30, 0.0, 0.0, 0,
         ["临床检验报告", "身份证：310101198812154328", "联系电话：18612349876", "白细胞计数：6.45"], "qr"),
        ("04_bank_receipt", "银行回单", 1280, 960, (250, 250, 250), (25, 25, 25), 34, 0.0, 0.0, 0,
         ["电子回单", "收款卡号：6228480018991234567", "统一社会信用代码：91110108MA0012345X"], "none"),
        ("05_contract_scan", "合同扫描件", 1200, 1650, (245, 243, 238), (35, 35, 35), 32, 0.0, 0.0, 4,
         ["房屋租赁合同", "甲方身份证：440301199205182214", "手机：13766554433", "邮箱：landlord@test.cn"], "none"),
        ("06_wechat_chat", "微信聊天截图", 1080, 2200, (237, 237, 237), (25, 25, 25), 36, 0.0, 0.0, 0,
         ["家庭群(5)", "我手机换成了15811223344", "身份证发你440106199506201129"], "none"),
        ("07_homework_sheet", "孩子作业单", 1200, 1600, (255, 255, 255), (20, 20, 20), 34, 0.0, 0.0, 0,
         ["二年级语文练习", "家长电话：13588997766", "联系邮箱：parent_01@demo.org"], "none"),
        ("08_tilt_pos3", "轻微顺时针倾斜 +3度", 1200, 1500, (255, 255, 255), (20, 20, 20), 34, 3.0, 0.0, 0,
         ["倾斜测试正3度", "手机号：13611112222", "身份证：110101199001011237"], "qr"),
        ("09_tilt_neg3", "轻微逆时针倾斜 -3度", 1200, 1500, (255, 255, 255), (20, 20, 20), 34, -3.0, 0.0, 0,
         ["倾斜测试负3度", "银行卡：6217000010012345678", "电话：15922223333"], "none"),
        ("10_tilt_pos6", "中度倾斜 +6度", 1200, 1500, (255, 255, 255), (20, 20, 20), 36, 6.0, 0.0, 0,
         ["倾斜测试正6度", "身份证号：320102198508083316", "手机：18833334444"], "none"),
        ("11_tilt_neg6", "中度倾斜 -6度", 1200, 1500, (255, 255, 255), (20, 20, 20), 36, -6.0, 0.0, 0,
         ["倾斜测试负6度", "邮箱：tilt_neg@demo.com", "手机：17744445555"], "none"),
        ("12_gaussian_blur", "轻度高斯模糊", 1200, 1500, (255, 255, 255), (20, 20, 20), 36, 0.0, 1.0, 0,
         ["模糊文档测试", "手机号：13955556666", "身份证：510104199110104418"], "qr"),
        ("13_low_contrast", "低对比度灰底灰字", 1200, 1500, (220, 220, 220), (105, 105, 105), 36, 0.0, 0.0, 0,
         ["低对比度回单", "联系电话：13166667777", "邮箱：low_contrast@mail.cn"], "none"),
        ("14_small_font", "小字号密集文本", 1400, 1600, (255, 255, 255), (20, 20, 20), 24, 0.0, 0.0, 0,
         ["小字号保单明细", "证件号：110108198704125532", "联系电话：13277778888", "电子邮箱：smallfont@corp.cn"], "none"),
        ("15_noisy_scan", "扫描噪点文档", 1200, 1500, (242, 240, 235), (30, 30, 30), 34, 0.0, 0.0, 14,
         ["复印件测试", "手机号：13388889999", "卡号：6225880123456789"], "code128"),
        ("16_dark_paper", "偏暗纸张拍照", 1200, 1500, (175, 172, 166), (28, 28, 28), 36, 0.0, 0.0, 5,
         ["暗光拍照单据", "身份证：420102199307076610", "手机：13499990000"], "none"),
        ("17_grouped_numbers", "带空格分组卡号与手机", 1200, 1500, (255, 255, 255), (20, 20, 20), 34, 0.0, 0.0, 0,
         ["分组数字测试", "卡号：6222 0210 0111 2345 678", "手机：138-1234-5678"], "none"),
        ("18_highres_12mp", "12MP高分辨率拍照", 3000, 4000, (255, 255, 255), (20, 20, 20), 82, 0.0, 0.0, 0,
         ["十二百万像素实拍", "身份证号：11010519900307651X", "手机号：13812345678"], "qr"),
        ("19_long_screenshot", "长截图竖版", 1080, 3600, (245, 245, 245), (25, 25, 25), 36, 0.0, 0.0, 0,
         ["长截图顶部标题", "手机号：15012345678", "邮箱：longshot@demo.cn", "身份证：330106199402147715"], "none"),
        ("20_landline_uscc", "固话与信用代码", 1200, 1400, (255, 255, 255), (20, 20, 20), 34, 0.0, 0.0, 0,
         ["企业登记表", "固定电话：020-87654321", "社会信用代码：91440101MA59ABCD12"], "none"),
        ("21_dual_barcode", "双码混合报告", 1200, 1600, (255, 255, 255), (20, 20, 20), 34, 0.0, 0.0, 0,
         ["双码报告单", "手机：18912345678", "身份证：610103198909098811"], "both"),
        ("22_pdf_like_mixed", "混合PDF栅格页", 1654, 2339, (255, 255, 255), (15, 15, 15), 42, 0.0, 0.0, 0,
         ["A4 200DPI 合同页", "乙方手机：18500001111", "乙方邮箱：partyb@company.cn", "身份证：120101199005059917"], "qr"),
    ]

    for sid, desc, w, h, bg, fg, fsz, angle, blur, noise, lines, bkind in specs:
        img = Image.new("RGB", (w, h), bg)
        draw = ImageDraw.Draw(img)
        font = load_font(fsz)

        y = int(h * 0.08)
        step = max(int(fsz * 2.8), int(h * 0.09))
        for line in lines:
            draw.text((int(w * 0.08), y), line, fill=fg, font=font)
            y += step

        expected_barcodes = 0
        if bkind in ("qr", "both"):
            qr_sz = max(180, int(w * 0.16))
            qr = make_qr_patch(f"https://example.invalid/{sid}", size=qr_sz)
            img.paste(qr, (int(w * 0.72), int(h * 0.65)))
            expected_barcodes += 1
        if bkind in ("code128", "both"):
            bw = max(360, int(w * 0.34))
            bh = max(100, int(h * 0.07))
            bc = make_code128_patch("PII20261214001", width=bw, height=bh)
            img.paste(bc, (int(w * 0.10), int(h * 0.75)))
            expected_barcodes += 1

        if angle != 0.0:
            img = img.rotate(angle, resample=Image.BICUBIC, expand=False, fillcolor=bg)
        if blur > 0.0:
            img = img.filter(ImageFilter.GaussianBlur(radius=blur))
        if noise > 0:
            arr = np.asarray(img, dtype=np.int16)
            rng = np.random.default_rng(42)
            arr = np.clip(arr + rng.integers(-noise, noise + 1, size=arr.shape), 0, 255).astype(np.uint8)
            img = Image.fromarray(arr)

        # Extract expected strong PII tokens from source lines.
        expected_pii: list[str] = []
        for line in lines:
            compact = re.sub(r"[\s\-]", "", line)
            for pat in (
                r"\d{17}[\dXx]",
                r"62\d{14,17}",
                r"1[3-9]\d{9}",
                r"0\d{2,3}\d{7,8}",
                r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}",
                r"91[0-9A-Z]{16}",
            ):
                for m in re.findall(pat, compact):
                    if m not in expected_pii:
                        expected_pii.append(m)

        samples.append({
            "id": sid,
            "desc": desc,
            "image": img,
            "expected_pii": expected_pii,
            "expected_barcodes": expected_barcodes,
        })

    return samples


def run_det_onnx(det_sess: ort.InferenceSession, img_bgr: np.ndarray):
    src_h, src_w = img_bgr.shape[:2]
    limit_side = 960.0
    ratio = limit_side / max(src_w, src_h) if max(src_w, src_h) > limit_side else 1.0
    resized_w = max(32, int(round(src_w * ratio)))
    resized_h = max(32, int(round(src_h * ratio)))
    pad_w = ((resized_w + 31) // 32) * 32
    pad_h = ((resized_h + 31) // 32) * 32

    resized = cv2.resize(img_bgr, (resized_w, resized_h), interpolation=cv2.INTER_LINEAR)
    canvas = np.zeros((pad_h, pad_w, 3), dtype=np.float32)
    mean = np.array([0.485, 0.456, 0.406], dtype=np.float32)
    std = np.array([0.229, 0.224, 0.225], dtype=np.float32)
    canvas[:resized_h, :resized_w] = (resized.astype(np.float32) / 255.0 - mean) / std
    inp = np.transpose(canvas, (2, 0, 1))[None, :, :, :]

    t0 = time.perf_counter()
    out = det_sess.run(None, {det_sess.get_inputs()[0].name: inp})[0]
    det_ms = (time.perf_counter() - t0) * 1000.0
    prob = np.clip(out[0, 0], 0.0, 1.0)
    return prob, pad_w, pad_h, resized_w, resized_h, src_w, src_h, det_ms


def desktop_dbnet_baseline(prob: np.ndarray, resized_w: int, resized_h: int, src_w: int, src_h: int):
    """Desktop RapidOCR-equivalent OpenCV + pyclipper baseline."""
    import pyclipper

    bitmap = (prob > 0.3).astype(np.uint8)
    contours, _ = cv2.findContours(bitmap, cv2.RETR_LIST, cv2.CHAIN_APPROX_SIMPLE)
    scale_x = src_w / resized_w
    scale_y = src_h / resized_h
    h_map, w_map = prob.shape
    boxes = []
    for contour in contours[:1000]:
        rect = cv2.minAreaRect(contour)
        points = cv2.boxPoints(rect)
        sside = min(rect[1])
        if sside < 3.0:
            continue
        # Fast box score
        mask = np.zeros((h_map, w_map), dtype=np.uint8)
        cv2.fillPoly(mask, [points.astype(np.int32)], 1)
        score = float(cv2.mean(prob, mask=mask)[0])
        if score < 0.6:
            continue
        # pyclipper unclip
        poly = points.astype(np.float64)
        area = cv2.contourArea(points)
        length = cv2.arcLength(points, True)
        if length <= 1e-6:
            continue
        distance = area * 1.5 / length
        offset = pyclipper.PyclipperOffset()
        offset.AddPath(poly, pyclipper.JT_ROUND, pyclipper.ET_CLOSEDPOLYGON)
        expanded = offset.Execute(distance)
        if not expanded:
            continue
        exp_arr = np.array(expanded[0], dtype=np.float32)
        exp_rect = cv2.minAreaRect(exp_arr)
        if min(exp_rect[1]) < 5.0:
            continue
        box = cv2.boxPoints(exp_rect)
        box[:, 0] = np.clip(box[:, 0] * scale_x, 0, src_w)
        box[:, 1] = np.clip(box[:, 1] * scale_y, 0, src_h)
        boxes.append(box)
    return boxes


def quad_iou(q1: np.ndarray, q2: np.ndarray) -> float:
    x0 = max(float(np.min(q1[:, 0])), float(np.min(q2[:, 0])))
    y0 = max(float(np.min(q1[:, 1])), float(np.min(q2[:, 1])))
    x1 = min(float(np.max(q1[:, 0])), float(np.max(q2[:, 0])))
    y1 = min(float(np.max(q1[:, 1])), float(np.max(q2[:, 1])))
    if x1 <= x0 or y1 <= y0:
        return 0.0
    # Exact raster IoU on tight bounding box for rotated quads
    min_x = int(math.floor(min(float(np.min(q1[:, 0])), float(np.min(q2[:, 0])))))
    min_y = int(math.floor(min(float(np.min(q1[:, 1])), float(np.min(q2[:, 1])))))
    max_x = int(math.ceil(max(float(np.max(q1[:, 0])), float(np.max(q2[:, 0]))))) + 1
    max_y = int(math.ceil(max(float(np.max(q1[:, 1])), float(np.max(q2[:, 1]))))) + 1
    w = max(1, max_x - min_x)
    h = max(1, max_y - min_y)
    m1 = np.zeros((h, w), dtype=np.uint8)
    m2 = np.zeros((h, w), dtype=np.uint8)
    cv2.fillPoly(m1, [(q1 - [min_x, min_y]).astype(np.int32)], 1)
    cv2.fillPoly(m2, [(q2 - [min_x, min_y]).astype(np.int32)], 1)
    inter = int(np.logical_and(m1, m2).sum())
    union = int(np.logical_or(m1, m2).sum())
    return inter / union if union > 0 else 0.0


def run_rec_argmax(rec_sess: ort.InferenceSession, img_bgr: np.ndarray, quads: list[np.ndarray]):
    rec_items = []
    rec_ms_total = 0.0
    inp_name = rec_sess.get_inputs()[0].name
    for q in quads:
        pts = np.array(q, dtype=np.float32)
        crop_w = max(4, int(round(max(np.linalg.norm(pts[1] - pts[0]), np.linalg.norm(pts[2] - pts[3])))))
        crop_h = max(4, int(round(max(np.linalg.norm(pts[3] - pts[0]), np.linalg.norm(pts[2] - pts[1])))))
        dst = np.array([[0, 0], [crop_w, 0], [crop_w, crop_h], [0, crop_h]], dtype=np.float32)
        M = cv2.getPerspectiveTransform(pts, dst)
        crop = cv2.warpPerspective(img_bgr, M, (crop_w, crop_h), flags=cv2.INTER_LINEAR)
        if crop_h / max(1, crop_w) >= 1.5:
            crop = cv2.rotate(crop, cv2.ROTATE_90_COUNTERCLOCKWISE)
        rec_h = 48
        rec_w = max(16, min(1024, int(round(crop.shape[1] * rec_h / max(1, crop.shape[0])))))
        resized = cv2.resize(crop, (rec_w, rec_h), interpolation=cv2.INTER_LINEAR)
        arr = (resized.astype(np.float32) / 127.5 - 1.0)
        inp = np.transpose(arr, (2, 0, 1))[None, :, :, :]
        t0 = time.perf_counter()
        out = rec_sess.run(None, {inp_name: inp})[0][0]  # [T, C]
        rec_ms_total += (time.perf_counter() - t0) * 1000.0
        token_ids = np.argmax(out, axis=1).astype(int).tolist()
        max_probs = np.max(out, axis=1).astype(float).tolist()
        rec_items.append({
            "tokenIds": token_ids,
            "maxProbs": max_probs,
            "quad": pts.tolist(),
        })
    return rec_items, rec_ms_total


def call_dart_cli(payload: dict, tmp_dir: Path) -> dict:
    req_path = tmp_dir / "req.json"
    req_path.write_text(json.dumps(payload), encoding="utf-8")
    res = subprocess.run(
        [str(DART_EXE), "run", "tool/phase0_postproc_cli.dart", str(req_path)],
        cwd=str(REPO_ROOT),
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    if res.returncode != 0:
        raise RuntimeError(f"Dart CLI failed: {res.stderr}\n{res.stdout}")
    return json.loads(res.stdout.strip().splitlines()[-1])


def main() -> int:
    det_sess = ort.InferenceSession(str(MODELS_DIR / "ch_PP-OCRv4_det_infer.onnx"), providers=["CPUExecutionProvider"])
    rec_sess = ort.InferenceSession(str(MODELS_DIR / "ch_PP-OCRv4_rec_infer.onnx"), providers=["CPUExecutionProvider"])
    keys_path = MODELS_DIR / "ppocr_keys_v1.txt"

    corpus = build_22_corpus()
    all_ious: list[float] = []
    pii_total = 0
    pii_hit = 0
    bc_total = 0
    bc_hit = 0
    dart_dbnet_ms: list[float] = []
    dart_ctc_ms: list[float] = []
    det_onnx_ms_list: list[float] = []
    rec_onnx_ms_list: list[float] = []
    missed_details: list[str] = []

    with tempfile.TemporaryDirectory() as td:
        tmp_dir = Path(td)
        for sample in corpus:
            img_rgb = np.asarray(sample["image"], dtype=np.uint8)
            img_bgr = cv2.cvtColor(img_rgb, cv2.COLOR_RGB2BGR)

            # 1. Run ONNX det
            prob, pad_w, pad_h, resized_w, resized_h, src_w, src_h, det_ms = run_det_onnx(det_sess, img_bgr)
            det_onnx_ms_list.append(det_ms)

            # 2. Desktop baseline boxes
            base_boxes = desktop_dbnet_baseline(prob, resized_w, resized_h, src_w, src_h)

            # 3. Pure-Dart DbNetPostProcessor on quantized uint8 probMap
            prob_u8 = np.clip(np.round(prob * 255.0), 0, 255).astype(np.uint8)
            pm_path = tmp_dir / "prob.bin"
            pm_path.write_bytes(prob_u8.tobytes())
            dart_det = call_dart_cli({
                "mode": "dbnet",
                "probMapPath": str(pm_path),
                "mapWidth": pad_w,
                "mapHeight": pad_h,
                "resizedWidth": resized_w,
                "resizedHeight": resized_h,
                "srcWidth": src_w,
                "srcHeight": src_h,
            }, tmp_dir)
            dart_dbnet_ms.append(dart_det["elapsedMs"])
            dart_boxes = [np.array(b["quad"], dtype=np.float32) for b in dart_det["boxes"]]

            # Match each baseline box to best Dart box via IoU
            sample_ious = []
            for bb in base_boxes:
                best = max((quad_iou(bb, db) for db in dart_boxes), default=0.0)
                sample_ious.append(best)
                all_ious.append(best)

            # 4. Run ONNX rec argmax + Pure-Dart CTC decoder
            rec_items, rec_ms = run_rec_argmax(rec_sess, img_bgr, dart_boxes)
            rec_onnx_ms_list.append(rec_ms)
            dart_ctc = call_dart_cli({
                "mode": "ctc",
                "keysPath": str(keys_path),
                "items": rec_items,
            }, tmp_dir)
            dart_ctc_ms.append(dart_ctc["elapsedMs"])
            joined_text = re.sub(r"[\s\-]", "", "".join(r["text"] for r in dart_ctc["results"]))

            sample_pii_ok = True
            for pii in sample["expected_pii"]:
                pii_total += 1
                if pii.lower() in joined_text.lower():
                    pii_hit += 1
                else:
                    sample_pii_ok = False
                    missed_details.append(f"{sample['id']}: MISSED PII '{pii}' (OCR='{joined_text}')")

            # 5. Barcode scan via zxing-cpp
            bc_res = zxingcpp.read_barcodes(img_rgb)
            bc_total += sample["expected_barcodes"]
            bc_found = min(sample["expected_barcodes"], len(bc_res))
            bc_hit += bc_found
            if bc_found < sample["expected_barcodes"]:
                missed_details.append(
                    f"{sample['id']}: MISSED BARCODE ({bc_found}/{sample['expected_barcodes']})"
                )

            mean_s_iou = sum(sample_ious) / len(sample_ious) if sample_ious else 1.0
            print(
                f"[{sample['id']}] base={len(base_boxes)} dart={len(dart_boxes)} "
                f"meanIoU={mean_s_iou:.4f} pii={'OK' if sample_pii_ok else 'MISS'} "
                f"bc={bc_found}/{sample['expected_barcodes']} "
                f"dartDB={dart_det['elapsedMs']:.1f}ms"
            )

    mean_iou = sum(all_ious) / len(all_ious) if all_ious else 0.0
    min_iou = min(all_ious) if all_ious else 0.0
    pii_recall = (pii_hit / pii_total * 100.0) if pii_total else 100.0
    bc_recall = (bc_hit / bc_total * 100.0) if bc_total else 100.0

    print("\n=== PHASE 0 ACCURACY PROBE SUMMARY (22 CORPUS) ===")
    print(f"Total matched boxes : {len(all_ious)}")
    print(f"Mean IoU vs Desktop : {mean_iou:.4f} (gate >= 0.9000)")
    print(f"Min  IoU vs Desktop : {min_iou:.4f}")
    print(f"Strong PII Recall   : {pii_hit}/{pii_total} ({pii_recall:.2f}%, gate == 100%)")
    print(f"Barcode Recall      : {bc_hit}/{bc_total} ({bc_recall:.2f}%, gate == 100%)")
    print(f"Avg Dart DBNet time : {sum(dart_dbnet_ms)/len(dart_dbnet_ms):.1f} ms")
    print(f"Avg Dart CTC time   : {sum(dart_ctc_ms)/len(dart_ctc_ms):.1f} ms")
    print(f"Avg Host ONNX Det   : {sum(det_onnx_ms_list)/len(det_onnx_ms_list):.1f} ms")
    print(f"Avg Host ONNX Rec   : {sum(rec_onnx_ms_list)/len(rec_onnx_ms_list):.1f} ms")
    if missed_details:
        print("\nMissed details:")
        for m in missed_details:
            print("  -", m)

    passed = (mean_iou >= 0.90) and (pii_hit == pii_total) and (bc_hit == bc_total)
    print("\nPROBE VERDICT:", "GO (PASS)" if passed else "NO-GO (FAIL)")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
