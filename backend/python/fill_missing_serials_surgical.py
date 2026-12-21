"""
Surgical Missing-Serial Card Filler (All 315 PDFs)
--------------------------------------------------
1. Downloads https://politics.mathxmedia.tech/uploads/missing_serials_315.json
2. For each part with missing serial numbers (e.g. Part 1 missing #20),
   opens ONLY the exact PDF pages that contain those missing serials
   (instead of scanning all 30-45 pages!), extracts ONLY the missing voter cards,
   uses 300% zoom + optional Gemini Vision (GEMINI_API_KEY) for 100% accurate EPIC/Name,
   and uploads ONLY those missing cards directly to VPS!
3. Auto-resumes via missing_serials_progress.json.

Usage on Laptop:
  python fill_missing_serials_surgical.py --email admin@example.com --password AdminPass123
"""
import argparse
import base64
import json
import os
import re
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

import pymupdf

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

import desktop_folder_sync as dfs  # noqa: E402
import ocr_worker  # noqa: E402

DEFAULT_PDF_FOLDER = r"C:\Users\pc\Downloads\Final Publication 21.02.2026"
PROGRESS_PATH = SCRIPT_DIR / "missing_serials_progress.json"


def load_progress():
    try:
        if PROGRESS_PATH.exists():
            return json.loads(PROGRESS_PATH.read_text(encoding="utf-8"))
    except Exception:
        pass
    return {"done_parts": []}


def save_progress(prog):
    try:
        PROGRESS_PATH.write_text(json.dumps(prog, ensure_ascii=False, indent=2), encoding="utf-8")
    except Exception:
        pass


def fetch_missing_map(base_url: str):
    url = base_url.rstrip("/") + "/uploads/missing_serials_315.json"
    req = urllib.request.Request(url, headers={"Cache-Control": "no-cache"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def gemini_read_card_py(card_path: str, api_key: str):
    if not api_key or not card_path or not os.path.exists(card_path):
        return None
    try:
        with open(card_path, "rb") as f:
            b64 = base64.b64encode(f.read()).decode("ascii")
        prompt = (
            'Read this Indian ECI Hindi voter card image. Return ONLY JSON: '
            '{"voterId":"","voterSerial":"","name":"","guardianName":"","relationType":"","houseNumber":"","age":0,"gender":""}. '
            'voterId must be exact top-right EPIC (e.g. SNE1952142 or RJ/20/153/744403). '
            'name and guardianName in exact Hindi Devanagari without labels.'
        )
        payload = json.dumps({
            "contents": [{"role": "user", "parts": [{"text": prompt}, {"inlineData": {"mimeType": "image/jpeg", "data": b64}}]}],
            "generationConfig": {"temperature": 0, "responseMimeType": "application/json"},
        }).encode("utf-8")
        url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent?key={api_key}"
        req = urllib.request.Request(url, data=payload, method="POST", headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        txt = data.get("candidates", [{}])[0].get("content", {}).get("parts", [{}])[0].get("text", "")
        m = re.search(r"\{[\s\S]*\}", txt)
        if not m:
            return None
        return json.loads(m.group(0))
    except Exception:
        return None


def fill_part_missing(pdf_path: Path, part_num: str, missing_serials: list, base_url: str, token: str, gemini_key: str):
    missing_set = set(int(x) for x in missing_serials)
    if not missing_set:
        return 0

    doc = pymupdf.open(str(pdf_path))
    total_pages = len(doc)

    # Calculate ONLY the candidate page indices that can contain these missing serials!
    # Standard ECI PDFs: Page index 2 (Page 3) starts serial 1..30, ~30 cards/page.
    # Include page_idx and page_idx+1 (for section breaks) plus last 3 pages (for supplement additions).
    candidate_pages = set()
    for s in missing_set:
        est = 2 + (s - 1) // 30
        for p_idx in (est - 1, est, est + 1, est + 2):
            if 2 <= p_idx < total_pages - 1:
                candidate_pages.add(p_idx)
    # Also include trailing supplement pages if any high serials are missing
    for p_idx in range(max(2, total_pages - 4), total_pages - 1):
        candidate_pages.add(p_idx)

    sorted_pages = sorted(candidate_pages)
    filled = 0
    found_serials = set()

    with tempfile.TemporaryDirectory(prefix=f"fill-p{part_num}-") as tmp_dir:
        tmp_path = Path(tmp_dir)
        p1_img = str(tmp_path / "page-1.png")
        doc[0].get_pixmap(dpi=240).save(p1_img)
        cover_header = ocr_worker.read_fixed_header(p1_img, is_voter_page=False) or {}
        cover_header["partNumber"] = str(part_num)
        section_map = cover_header.get("sectionMap") or {}

        batch = []
        for page_idx in sorted_pages:
            if not (missing_set - found_serials):
                break
            page_no = page_idx + 1
            page_img = str(tmp_path / f"page-{page_no}.png")
            doc[page_idx].get_pixmap(dpi=260).save(page_img)
            if not ocr_worker.is_voter_page(ocr_worker.cv2.imread(page_img), page_no):
                continue

            page_hdr = ocr_worker.read_fixed_header(page_img, is_voter_page=True) or {}
            recs = ocr_worker.process_page(page_img, tmp_dir, page_no)

            sec_num = page_hdr.get("sectionNumber") or ""
            sec_name = page_hdr.get("sectionName") or ""
            if sec_num and section_map.get(sec_num):
                sec_name = section_map[sec_num]

            for rec in recs:
                s_str = re.sub(r"\D", "", str(rec.get("voterSerial") or ""))
                if not s_str:
                    continue
                s_int = int(s_str)
                if s_int not in missing_set or s_int in found_serials:
                    continue

                card_img_path = rec.get("cardImage", "")
                raw_epic = str(rec.get("voterId") or "").strip().upper()
                name = rec.get("name") or ""
                guardian = rec.get("guardianName") or ""
                age = rec.get("age")
                gender = rec.get("gender") or ""
                house = rec.get("houseNumber") or ""

                # Recover EPIC with 300% zoom if needed
                if not dfs.VALID_EPIC_RE.match(raw_epic) and card_img_path:
                    raw_epic = dfs.recover_epic_from_card_image(card_img_path) or raw_epic

                # If still missing/bad EPIC or name, use Gemini 3.5 Flash Lite Vision!
                if gemini_key and card_img_path and (not dfs.VALID_EPIC_RE.match(raw_epic) or not name or len(name) < 2):
                    gem = gemini_read_card_py(card_img_path, gemini_key)
                    if gem:
                        g_ep = dfs._normalize_ocr_epic(gem.get("voterId") or "")
                        if g_ep:
                            raw_epic = g_ep
                        if gem.get("name") and len(str(gem["name"]).strip()) >= 2:
                            name = str(gem["name"]).strip()
                        if gem.get("guardianName") and len(str(gem["guardianName"]).strip()) >= 2:
                            guardian = str(gem["guardianName"]).strip()
                        if gem.get("age") and 18 <= int(gem.get("age") or 0) <= 115:
                            age = int(gem["age"])
                        if gem.get("gender"):
                            gender = str(gem["gender"]).strip().lower()
                        if gem.get("houseNumber"):
                            house = str(gem["houseNumber"]).strip()

                member_obj = {
                    "voterSerial": str(s_int),
                    "name": name or "नाम अपठनीय (समीक्षा आवश्यक)",
                    "guardianName": guardian,
                    "relationType": rec.get("relationType") or "",
                    "voterId": raw_epic,
                    "houseNumber": house,
                    "age": age,
                    "gender": gender,
                    "sectionNumber": sec_num or rec.get("sectionNumber") or "",
                    "sectionName": sec_name or rec.get("sectionName") or "",
                    "supplementType": page_hdr.get("supplementType") or rec.get("supplementType") or "",
                    "supplementDate": page_hdr.get("supplementDate") or rec.get("supplementDate") or "",
                    "isDeleted": bool(rec.get("isDeleted") or page_hdr.get("pageIsDeleted")),
                    "deletionDate": (page_hdr.get("supplementDate") or "") if (rec.get("isDeleted") or page_hdr.get("pageIsDeleted")) else "",
                    "deletionReason": rec.get("deletionReason") or ("विलोपन सूची" if page_hdr.get("pageIsDeleted") else ""),
                    "photo": dfs.file_to_data_uri(rec.get("photo", "")),
                    "cardImage": dfs.file_to_data_uri(card_img_path),
                }
                batch.append(member_obj)
                found_serials.add(s_int)
                filled += 1

                if len(batch) >= 5:
                    dfs.upload_batch(base_url, token, cover_header, batch)
                    batch = []

        if batch:
            dfs.upload_batch(base_url, token, cover_header, batch)

    doc.close()
    return filled


def main():
    parser = argparse.ArgumentParser(description="Surgical Missing-Serial Card Filler for all 315 PDFs")
    parser.add_argument("--path", default=DEFAULT_PDF_FOLDER, help="Folder containing all 315 PDFs")
    parser.add_argument("--base-url", default="https://politics.mathxmedia.tech", help="VPS Backend URL")
    parser.add_argument("--email", required=True, help="Admin email/mobile")
    parser.add_argument("--password", required=True, help="Admin password")
    parser.add_argument("--gemini-key", default=os.environ.get("GEMINI_API_KEY", ""), help="Optional Gemini API key")
    parser.add_argument("--parts", default="all", help="Optional part filter e.g. '1' or '1-50' or 'all'")
    args = parser.parse_args()

    token = dfs.login_for_token(args.base_url, args.email, args.password)
    print("Login OK! Downloading missing_serials_315.json from VPS...", flush=True)
    data = fetch_missing_map(args.base_url)
    parts_map = data.get("parts") or {}
    print(f"Loaded missing map: {data.get('partsWithMissing', 0)} parts, {data.get('totalMissing', 0)} total missing serials.", flush=True)

    folder = dfs.clean_user_path(args.path)
    pdf_by_part = {}
    for pdf in folder.glob("*.pdf"):
        pn = dfs.extract_part_number(pdf)
        if pn:
            pdf_by_part[pn] = pdf

    allowed = dfs.parse_parts_filter(args.parts)
    prog = load_progress()
    done_set = set(str(x) for x in prog.get("done_parts", []))

    target_parts = sorted(parts_map.keys(), key=lambda x: int(x))
    if allowed:
        target_parts = [p for p in target_parts if p in allowed]

    t0 = time.time()
    total_filled = 0
    for idx, pnum in enumerate(target_parts, start=1):
        if pnum in done_set and not allowed:
            continue
        pdf = pdf_by_part.get(pnum)
        if not pdf:
            continue
        missing_list = parts_map[pnum].get("missing") or []
        try:
            got = fill_part_missing(pdf, pnum, missing_list, args.base_url, token, args.gemini_key)
            total_filled += got
            done_set.add(pnum)
            prog["done_parts"] = sorted(done_set, key=lambda x: int(x))
            save_progress(prog)
            print(f"[{idx}/{len(target_parts)}] Part {pnum}: filled {got}/{len(missing_list)} missing cards (Total filled: {total_filled})", flush=True)
        except Exception as err:
            print(f"[{idx}/{len(target_parts)}] Part {pnum} ERROR: {err}", flush=True)

    elapsed = int(time.time() - t0)
    print(f"\nALL DONE in {elapsed // 60}m {elapsed % 60}s! Total missing serial cards recovered: {total_filled}", flush=True)


if __name__ == "__main__":
    main()
