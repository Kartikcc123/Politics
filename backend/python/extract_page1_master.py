"""
Extracts official Page-1 Main Village (मुख्य ग्राम/शहर) and official Anubhag list
(भाग में आने वाले अनुभागों की संख्या व नाम -> sectionMap) from ALL 315 ECI PDFs
in parallel (~30-45 seconds total) and saves to:
  backend/src/config/pdfPage1Master315.json

Usage:
  python extract_page1_master.py
"""
import glob
import json
import os
import re
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor, as_completed
from pathlib import Path

import pymupdf

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

DEFAULT_PDF_FOLDER = r"C:\Users\pc\Downloads\Final Publication 21.02.2026"
OUT_JSON = SCRIPT_DIR.parent / "src" / "config" / "pdfPage1Master315.json"


def clean_hindi_place(raw: str) -> str:
    s = re.sub(r"\s+", " ", str(raw or "")).strip()
    if not s:
        return ""
    # Strip Latin/English OCR junk
    s = re.sub(r"[A-Za-z]+", " ", s)
    s = re.sub(r"^(?:मुख्य\s*ग्राम\s*/?\s*शहर|ग्राम\s*का\s*नाम|गाँव\s*का\s*नाम|ग्राम|गाँव)\s*[:：\-]?\s*", "", s)
    s = re.sub(r"^[^\u0900-\u097F]+", "", s)
    s = re.sub(r"[\s\-_,:;|/\\+=–—\u0964\u0965]+$", "", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(re.findall(r"[\u0900-\u097F]", s)) < 2 or len(s) > 80:
        return ""
    return s


def clean_section_label(raw: str) -> str:
    s = re.sub(r"\s+", " ", str(raw or "")).strip()
    if not s:
        return ""
    if re.search(r"EPIC|RJ/|परिवर्धन\s*सूची|विलोपन\s*सूची|मतदाताओं\s*की\s*संख्या", s, re.I):
        return ""
    s = re.sub(r"^[0-9०-९]+\s*[-–—.:)]\s*", "", s)
    s = re.sub(r"[A-Za-z]+", " ", s)
    s = re.sub(r"^[^\u0900-\u097F]+", "", s)
    s = re.sub(r"[\s\-_,:;|/\\+=–—\u0964\u0965]+$", "", s)
    s = re.sub(r"\s*,\s*", ", ", s)
    s = re.sub(r"\s+", " ", s).strip()
    if len(re.findall(r"[\u0900-\u097F]", s)) < 2 or len(s) > 110:
        return ""
    return s


def extract_part_number(pdf_path: Path) -> int:
    m = re.search(r"-(?:HIN|ENG|RAJ)-(\d{1,4})\.pdf$", pdf_path.name, re.I) or re.search(r"[-_](\d{1,4})\.pdf$", pdf_path.name)
    return int(m.group(1)) if m else 0


def process_one(args):
    part_num, pdf_path_str = args
    sys.path.insert(0, str(SCRIPT_DIR))
    import desktop_folder_sync as dfs  # noqa: E402
    import ocr_worker  # noqa: E402

    dfs.configure_bundled_tools()
    try:
        doc = pymupdf.open(pdf_path_str)
        with tempfile.TemporaryDirectory(prefix=f"p1-{part_num}-") as tmp_dir:
            p1_img = os.path.join(tmp_dir, "page-1.png")
            doc[0].get_pixmap(dpi=260).save(p1_img)
            hdr = ocr_worker.read_fixed_header(p1_img, is_voter_page=False) or {}
        doc.close()

        village = clean_hindi_place(hdr.get("village") or "")
        gp = clean_hindi_place(hdr.get("gramPanchayat") or "")
        tehsil = clean_hindi_place(hdr.get("tehsil") or "")
        raw_sec_map = hdr.get("sectionMap") or {}
        clean_sec_map = {}
        for k, v in raw_sec_map.items():
            k_num = re.sub(r"\D", "", str(k or ""))
            v_clean = clean_section_label(v)
            if k_num and v_clean:
                clean_sec_map[k_num] = v_clean

        return (
            part_num,
            {
                "partNumber": part_num,
                "village": village,
                "gramPanchayat": gp,
                "tehsil": tehsil,
                "sectionMap": clean_sec_map,
            },
        )
    except Exception as err:
        return (part_num, {"partNumber": part_num, "village": "", "sectionMap": {}, "error": str(err)})


def main():
    folder = Path(sys.argv[1] if len(sys.argv) > 1 else DEFAULT_PDF_FOLDER)
    if not folder.exists():
        print(f"ERROR: PDF folder not found: {folder}")
        sys.exit(1)

    tasks = []
    for pdf in sorted(folder.glob("*.pdf")):
        p = extract_part_number(pdf)
        if 1 <= p <= 315:
            tasks.append((p, str(pdf)))

    print(f"Extracting Page-1 Official Village & Anubhag list from {len(tasks)} PDFs...", flush=True)
    t0 = time.time()
    results = {}
    done = 0

    with ProcessPoolExecutor(max_workers=min(8, os.cpu_count() or 4)) as ex:
        futs = [ex.submit(process_one, t) for t in tasks]
        for fut in as_completed(futs):
            part_num, info = fut.result()
            results[str(part_num)] = info
            done += 1
            if done % 25 == 0 or done == len(tasks):
                print(f"  Progress: {done}/{len(tasks)} PDFs ({int(time.time() - t0)}s)", flush=True)

    ordered = {str(p): results[str(p)] for p in range(1, 316) if str(p) in results}
    OUT_JSON.parent.mkdir(parents=True, exist_ok=True)
    OUT_JSON.write_text(json.dumps(ordered, ensure_ascii=False, indent=2), encoding="utf-8")

    with_v = sum(1 for x in ordered.values() if x.get("village"))
    with_sec = sum(1 for x in ordered.values() if x.get("sectionMap"))
    total_secs = sum(len(x.get("sectionMap") or {}) for x in ordered.values())
    print(f"\nDONE in {int(time.time() - t0)}s -> Saved: {OUT_JSON}")
    print(f"Parts with Page-1 Village: {with_v}/315 | Parts with Page-1 Anubhag Map: {with_sec}/315 | Total Official Anubhags: {total_secs}")


if __name__ == "__main__":
    main()
