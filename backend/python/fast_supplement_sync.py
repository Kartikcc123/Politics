"""
Fast Missing-Parts + All-315-PDFs Parivardhan & Vilopan Sync
------------------------------------------------------------
Phase 1: Full sync of major incomplete parts (default: 24,221,142,307,216,241,254,276,267,271,34)
         so all 3,530+ missing voters + their original cards are restored.
Phase 2: Scans ONLY the trailing Supplement pages (Parivardhan / Additions & Vilopan / Deletions)
         across all 315 PDFs — 10x faster than full re-OCR — and uploads them to VPS safely
         (preserving all manual mobile numbers, castes, sub-castes, gotra, party, and manual photos).
"""
import argparse
import getpass
import json
import os
import re
import sys
import tempfile
import time
from pathlib import Path

import pymupdf

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))

import desktop_folder_sync as dfs  # noqa: E402
import ocr_worker  # noqa: E402

MAJOR_INCOMPLETE_PARTS = "24,221,142,307,216,241,254,276,267,271,34"
DEFAULT_PDF_FOLDER = r"C:\Users\pc\Downloads\Final Publication 21.02.2026"
GROUND_TRUTH_PATH = SCRIPT_DIR.parent / "src" / "config" / "pdfGroundTruth315.json"


def load_ground_truth():
    try:
        if GROUND_TRUTH_PATH.exists():
            return json.loads(GROUND_TRUTH_PATH.read_text(encoding="utf-8"))
    except Exception:
        pass
    return {}


def sync_supplements_for_pdf(pdf_path: Path, base_url: str, token: str, gt_entry: dict = None):
    part_num = dfs.extract_part_number(pdf_path)
    # If ground truth is verified and says 0 additions AND 0 deletions, skip in 0ms!
    if gt_entry and gt_entry.get("verified"):
        exp_add = int((gt_entry.get("additions") or {}).get("total") or 0)
        exp_del = int((gt_entry.get("deletions") or {}).get("total") or 0)
        if exp_add == 0 and exp_del == 0:
            return {"part": part_num, "skipped": True, "synced": 0, "additions": 0, "deletions": 0}

    doc = pymupdf.open(str(pdf_path))
    total_pages = len(doc)
    if total_pages < 4:
        doc.close()
        return {"part": part_num, "skipped": True, "synced": 0, "additions": 0, "deletions": 0}

    synced_add = 0
    synced_del = 0

    with tempfile.TemporaryDirectory(prefix=f"sup-p{part_num}-") as tmp_dir:
        tmp_path = Path(tmp_dir)
        # Walk backwards from second-to-last page (last page is summary table)
        non_sup_voter_streak = 0
        supplement_pages = []

        for page_idx in range(total_pages - 2, 1, -1):
            page_no = page_idx + 1
            page_img = str(tmp_path / f"chk-{page_no}.png")
            doc[page_idx].get_pixmap(dpi=220).save(page_img)
            img_cv = ocr_worker.cv2.imread(page_img)
            if not ocr_worker.is_voter_page(img_cv, page_no):
                # Cover page of supplement or blank separator page — keep looking backwards
                continue

            page_hdr = ocr_worker.read_fixed_header(page_img, is_voter_page=True)
            sup_type = (page_hdr.get("supplementType") or "").strip().lower()
            page_is_del = bool(page_hdr.get("pageIsDeleted"))

            if sup_type in ("addition", "deletion") or page_is_del:
                supplement_pages.append((page_idx, page_hdr))
                non_sup_voter_streak = 0
            else:
                non_sup_voter_streak += 1
                if non_sup_voter_streak >= 2:
                    break

        if not supplement_pages:
            doc.close()
            return {"part": part_num, "skipped": False, "synced": 0, "additions": 0, "deletions": 0}

        # Read cover page header once for this PDF
        p1_img = str(tmp_path / "page-1.png")
        doc[0].get_pixmap(dpi=220).save(p1_img)
        cover_header = ocr_worker.read_fixed_header(p1_img, is_voter_page=False)
        if part_num:
            cover_header["partNumber"] = part_num
        section_map = cover_header.get("sectionMap") or {}

        supplement_pages.reverse()
        batch = []
        for page_idx, page_hdr in supplement_pages:
            page_no = page_idx + 1
            hi_img = str(tmp_path / f"page-{page_no}.png")
            doc[page_idx].get_pixmap(dpi=260).save(hi_img)
            recs = ocr_worker.process_page(hi_img, tmp_dir, page_no)

            sec_num = page_hdr.get("sectionNumber") or ""
            sec_name = page_hdr.get("sectionName") or ""
            if sec_num and section_map.get(sec_num):
                sec_name = section_map[sec_num]

            for rec in recs:
                if not rec.get("name"):
                    continue
                is_del = bool(rec.get("isDeleted") or page_hdr.get("pageIsDeleted") or (page_hdr.get("supplementType") == "deletion"))
                sup_t = "deletion" if is_del else (page_hdr.get("supplementType") or rec.get("supplementType") or "addition")
                member_obj = {
                    "voterSerial": rec.get("voterSerial") or "",
                    "name": rec.get("name") or "",
                    "guardianName": rec.get("guardianName") or "",
                    "relationType": rec.get("relationType") or "",
                    "voterId": rec.get("voterId") or "",
                    "houseNumber": rec.get("houseNumber") or "",
                    "age": rec.get("age"),
                    "gender": rec.get("gender") or "",
                    "sectionNumber": sec_num or rec.get("sectionNumber") or "",
                    "sectionName": sec_name or rec.get("sectionName") or "",
                    "supplementType": sup_t,
                    "supplementDate": page_hdr.get("supplementDate") or rec.get("supplementDate") or "",
                    "isDeleted": is_del,
                    "deletionDate": (page_hdr.get("supplementDate") or "") if is_del else "",
                    "deletionReason": rec.get("deletionReason") or ("विलोपन सूची" if is_del else ""),
                    "photo": dfs.file_to_data_uri(rec.get("photo", "")),
                    "cardImage": dfs.file_to_data_uri(rec.get("cardImage", "")),
                }
                batch.append(member_obj)
                if is_del:
                    synced_del += 1
                else:
                    synced_add += 1

                if len(batch) >= 5:
                    dfs.upload_batch(base_url, token, cover_header, batch)
                    batch = []

        if batch:
            dfs.upload_batch(base_url, token, cover_header, batch)

    doc.close()
    return {
        "part": part_num,
        "skipped": False,
        "synced": synced_add + synced_del,
        "additions": synced_add,
        "deletions": synced_del,
    }


def main():
    parser = argparse.ArgumentParser(description="Fast Missing Parts + All-315 Parivardhan/Vilopan Sync")
    parser.add_argument("--path", default=DEFAULT_PDF_FOLDER, help="Folder containing all 315 PDFs")
    parser.add_argument("--base-url", default="https://politics.mathxmedia.tech", help="VPS Backend URL")
    parser.add_argument("--token", default="", help="Admin JWT token")
    parser.add_argument("--email", default="", help="Admin email/mobile")
    parser.add_argument("--password", default="", help="Admin password")
    parser.add_argument("--interactive-login", action="store_true", help="Prompt for Admin login")
    parser.add_argument("--missing-parts", default=MAJOR_INCOMPLETE_PARTS, help="Parts to full-sync first")
    parser.add_argument("--skip-missing-parts", action="store_true", help="Skip Phase 1 full sync")
    parser.add_argument("--skip-supplements", action="store_true", help="Skip Phase 2 supplement sync")
    parser.add_argument("--sup-parts", default="all", help="Part filter for Phase 2 (e.g. '1-315' or 'all')")
    args = parser.parse_args()

    token = str(args.token or "").strip()
    if not token:
        email = str(args.email or "").strip()
        password = str(args.password or "").strip()
        if not email and args.interactive_login:
            email = input("Admin Email / Mobile: ").strip()
        if not password and args.interactive_login:
            password = getpass.getpass("Admin Password: ").strip()
        if not email or not password:
            print("ERROR: Admin login required (--interactive-login or --token).")
            sys.exit(1)
        token = dfs.login_for_token(args.base_url, email, password)
        print("Login successful! Connected to", args.base_url, flush=True)

    folder = dfs.clean_user_path(args.path)
    if not folder.exists():
        print(f"ERROR: PDF folder not found: {folder}")
        sys.exit(1)

    t0 = time.time()

    # PHASE 1: Full sync of major incomplete parts
    if not args.skip_missing_parts and args.missing_parts.strip():
        print("\n============================================================", flush=True)
        print(f" PHASE 1: FULL SYNC OF MAJOR INCOMPLETE PARTS ({args.missing_parts})", flush=True)
        print("============================================================", flush=True)
        dfs.run_folder_sync(str(folder), args.missing_parts, args.base_url, token)

    # PHASE 2: Fast Supplement-Only Sync across all 315 PDFs
    if not args.skip_supplements:
        print("\n============================================================", flush=True)
        print(" PHASE 2: FAST PARIVARDHAN (+) & VILOPAN (-) SYNC (ALL 315 PDFs)", flush=True)
        print("============================================================", flush=True)
        gt = load_ground_truth()
        pdfs = sorted(
            folder.glob("*.pdf"),
            key=lambda p: (int(dfs.extract_part_number(p)) if dfs.extract_part_number(p).isdigit() else 999999, p.name),
        )
        allowed = dfs.parse_parts_filter(args.sup_parts)
        if allowed:
            pdfs = [p for p in pdfs if dfs.extract_part_number(p) in allowed]

        # Skip parts already fully synced in Phase 1
        already_full = dfs.parse_parts_filter(args.missing_parts) if (not args.skip_missing_parts and args.missing_parts.strip()) else set()

        total_add = 0
        total_del = 0
        processed = 0
        for idx, pdf in enumerate(pdfs, start=1):
            pnum = dfs.extract_part_number(pdf)
            if already_full and pnum in already_full:
                continue
            try:
                res = sync_supplements_for_pdf(pdf, args.base_url, token, gt.get(pnum))
                total_add += res["additions"]
                total_del += res["deletions"]
                processed += 1
                if res["synced"] > 0 or idx % 20 == 0:
                    print(
                        f"[{idx}/{len(pdfs)}] Part {pnum}: +{res['additions']} Parivardhan, -{res['deletions']} Vilopan "
                        f"(Running Total: +{total_add} / -{total_del})",
                        flush=True,
                    )
            except Exception as err:
                print(f"[{idx}/{len(pdfs)}] Part {pnum} ERROR: {err}", flush=True)

        elapsed = int(time.time() - t0)
        print("\n============================================================", flush=True)
        print(f" ALL DONE in {elapsed // 60}m {elapsed % 60}s!", flush=True)
        print(f" Supplements Synced -> +{total_add} Parivardhan, -{total_del} Vilopan across {processed} parts.", flush=True)
        print("============================================================", flush=True)


if __name__ == "__main__":
    main()
