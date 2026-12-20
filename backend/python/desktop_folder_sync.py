import argparse
import base64
import getpass
import json
import os
import re
import socket
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import pymupdf

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))


def configure_bundled_tools():
    """Prefer bundled Poppler/Tesseract next to executable or backend, fallback to system."""
    candidates = [
        SCRIPT_DIR.parent / "ocr_bundle",
        Path(sys.executable).resolve().parent / "ocr_bundle",
        Path.cwd() / "ocr_bundle",
    ]
    for bundle in candidates:
        poppler_bin = bundle / "poppler" / "bin"
        tess_dir = bundle / "tesseract"
        tessdata_dir = bundle / "tessdata"
        if poppler_bin.exists():
            os.environ["PATH"] = str(poppler_bin) + os.pathsep + os.environ.get("PATH", "")
        if tess_dir.exists():
            os.environ["PATH"] = str(tess_dir) + os.pathsep + os.environ.get("PATH", "")
            tess_exe = tess_dir / "tesseract.exe"
            if tess_exe.exists():
                os.environ["TESSERACT_PATH"] = str(tess_exe)
        if tessdata_dir.exists() and (tessdata_dir / "hin.traineddata").exists():
            os.environ["TESSDATA_PREFIX"] = str(tessdata_dir)

    # Fallback common Windows Winget/Program Files paths
    win_tess = Path(r"C:\Program Files\Tesseract-OCR")
    if win_tess.exists() and str(win_tess) not in os.environ.get("PATH", ""):
        os.environ["PATH"] = str(win_tess) + os.pathsep + os.environ.get("PATH", "")


configure_bundled_tools()
import ocr_worker  # noqa: E402


def emit(event):
    print(json.dumps(event, ensure_ascii=False), flush=True)


def extract_part_number(pdf_path: Path) -> str:
    m = (
        re.search(r"-(?:HIN|ENG|RAJ|MAR|GUJ)-(\d{1,4})(?:\.pdf|_|$)", pdf_path.name, re.IGNORECASE)
        or re.search(r"(?:part|booth|ps)[_-]?(\d{1,4})\.pdf$", pdf_path.name, re.IGNORECASE)
        or re.search(r"[-_](\d{1,4})\.pdf$", pdf_path.name, re.IGNORECASE)
        or re.search(r"^(\d{1,4})\.pdf$", pdf_path.name, re.IGNORECASE)
    )
    if m:
        num = int(m.group(1))
        if 1 <= num <= 9999 and num != 2026:
            return str(num)
    return ""


def parse_parts_filter(parts_arg: str):
    if not parts_arg or parts_arg.strip().lower() in ("all", "*"):
        return None
    selected = set()
    for chunk in parts_arg.split(","):
        chunk = chunk.strip()
        if not chunk:
            continue
        if "-" in chunk:
            a, b = chunk.split("-", 1)
            if a.strip().isdigit() and b.strip().isdigit():
                for n in range(int(a), int(b) + 1):
                    selected.add(str(n))
        elif chunk.isdigit():
            selected.add(str(int(chunk)))
    return selected or None


from PIL import Image, ImageOps
import pytesseract

VALID_EPIC_RE = re.compile(r"^(?:[A-Z]{3}\d{7}|RJ/\d{2}/\d{3}/\d{6})$")


def _normalize_ocr_epic(raw_text: str) -> str:
    raw = re.sub(r"[^A-Z0-9/]", "", str(raw_text or "").upper())
    if len(raw) < 9:
        return ""
    def fix_d(x):
        return x.replace("O", "0").replace("I", "1").replace("L", "1").replace("S", "5").replace("B", "8").replace("Z", "2").replace("G", "6")
    rj_m = (
        re.search(r"[RFPBK][J1IU]/?([0-9OILSBZ]{2})/?([0-9OILSBZ]{3})/?([0-9OILSBZ]{6})", raw)
        or re.search(r"/([0-9OILSBZ]{2})/([0-9OILSBZ]{3})/([0-9OILSBZ]{6})", raw)
    )
    if rj_m:
        cand = f"RJ/{fix_d(rj_m.group(1))}/{fix_d(rj_m.group(2))}/{fix_d(rj_m.group(3))}"
        if VALID_EPIC_RE.match(cand):
            return cand
    if "/" in raw or len(raw.replace("/", "")) >= 12:
        return ""
    no_slash = raw.replace("/", "")
    for i in range(0, len(no_slash) - 9):
        sub = no_slash[i:i + 10]
        pfx = sub[:3].replace("0", "O").replace("1", "I").replace("5", "S").replace("8", "B")
        if not re.match(r"^[A-Z]{3}$", pfx):
            continue
        num = fix_d(sub[3:])
        cand = pfx + num
        if re.match(r"^[A-Z]{3}\d{7}$", cand):
            return cand
    return ""


def recover_epic_from_card_image(card_path: str) -> str:
    """300% zoomed top-right + full-top-strip English-only OCR fallback so EPIC never becomes REV-*."""
    if not card_path or not os.path.exists(card_path):
        return ""
    try:
        img = Image.open(card_path).convert("L")
        w, h = img.size
        if w < 40 or h < 40:
            return ""
        attempts = [
            ((int(w * 0.50), 0, w, int(h * 0.25)), "--oem 1 --psm 7"),
            ((int(w * 0.40), 0, w, int(h * 0.28)), "--oem 1 --psm 6"),
            ((0, 0, w, int(h * 0.26)), "--oem 1 --psm 6"),
        ]
        for box, cfg in attempts:
            crop = img.crop(box)
            big = ImageOps.autocontrast(crop.resize((crop.width * 3, crop.height * 3), Image.Resampling.LANCZOS))
            txt = pytesseract.image_to_string(
                big,
                lang="eng",
                config=f"{cfg} -c tessedit_char_whitelist=ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/",
            )
            epic = _normalize_ocr_epic(txt)
            if epic:
                return epic
    except Exception:
        pass
    return ""


def _load_expected_part_total(part_num: str) -> int:
    try:
        gt_path = SCRIPT_DIR.parent / "src" / "config" / "pdfGroundTruth315.json"
        if gt_path.exists():
            gt = json.loads(gt_path.read_text(encoding="utf-8"))
            entry = gt.get(str(part_num)) or {}
            return int((entry.get("final") or {}).get("total") or 0)
    except Exception:
        pass
    return 0


def file_to_data_uri(file_path: str) -> str:
    if not file_path or not os.path.exists(file_path):
        return ""
    with open(file_path, "rb") as f:
        encoded = base64.b64encode(f.read()).decode("ascii")
    return f"data:image/jpeg;base64,{encoded}"


def upload_batch(base_url: str, token: str, header: dict, members: list):
    if not members:
        return {"imported": 0}
    url = base_url.rstrip("/") + "/api/import/members/json"
    payload = json.dumps({"header": header, "members": members}, ensure_ascii=False).encode("utf-8")
    # Keep every HTTP POST comfortably under Nginx's 1MB default body limit
    if len(payload) > 650_000 and len(members) > 1:
        mid = len(members) // 2
        upload_batch(base_url, token, header, members[:mid])
        return upload_batch(base_url, token, header, members[mid:])

    req = urllib.request.Request(url, data=payload, method="POST")
    req.add_header("Content-Type", "application/json")
    req.add_header("Authorization", f"Bearer {token}")
    for attempt in range(3):
        try:
            with urllib.request.urlopen(req, timeout=120) as resp:
                if 200 <= resp.status < 300:
                    return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as err:
            if err.code == 413 and len(members) > 1:
                mid = len(members) // 2
                upload_batch(base_url, token, header, members[:mid])
                return upload_batch(base_url, token, header, members[mid:])
            if attempt == 2:
                raise err
            time.sleep(2)
        except Exception as err:
            if attempt == 2:
                raise err
            time.sleep(2)


def _api_json(url: str, token: str, method: str = "GET", body: dict = None):
    data = json.dumps(body, ensure_ascii=False).encode("utf-8") if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def process_single_pdf(pdf_path: Path, base_url: str, token: str, file_idx: int, total_files: int, on_event=None):
    part_num = extract_part_number(pdf_path)
    doc = pymupdf.open(str(pdf_path))
    total_pages = len(doc)
    start_ev = {
        "type": "file_start",
        "file": pdf_path.name,
        "partNumber": part_num,
        "fileIndex": file_idx,
        "totalFiles": total_files,
        "totalPages": total_pages,
    }
    emit(start_ev)
    if on_event:
        on_event(start_ev)

    with tempfile.TemporaryDirectory(prefix="desktop-ocr-") as tmp_dir:
        tmp_path = Path(tmp_dir)
        # 1. Cover page (Page 1)
        p1_img = str(tmp_path / "page-1.png")
        doc[0].get_pixmap(dpi=250).save(p1_img)
        cover_header = ocr_worker.read_fixed_header(p1_img, is_voter_page=False)
        if part_num:
            cover_header["partNumber"] = part_num
        section_map = cover_header.get("sectionMap") or {}

        synced_count = 0
        batch = []

        for page_idx in range(2, total_pages):
            page_no = page_idx + 1
            page_img = str(tmp_path / f"page-{page_no}.png")
            doc[page_idx].get_pixmap(dpi=260).save(page_img)

            if not ocr_worker.is_voter_page(ocr_worker.cv2.imread(page_img), page_no):
                ev = {"type": "page_done", "file": pdf_path.name, "page": page_no, "totalPages": total_pages, "synced": synced_count}
                emit(ev)
                if on_event:
                    on_event(ev)
                continue

            page_hdr = ocr_worker.read_fixed_header(page_img, is_voter_page=True)
            recs = ocr_worker.process_page(page_img, tmp_dir, page_no)

            sec_num = page_hdr.get("sectionNumber") or ""
            sec_name = page_hdr.get("sectionName") or ""
            if sec_num and section_map.get(sec_num):
                mapped = section_map[sec_num]
                if not (sec_name and re.search(r"(?:वार्ड|ward)\s*(?:नं|न॑|न०|no\.?)?\s*$", mapped, re.I) and re.search(r"\d+", sec_name)):
                    sec_name = mapped

            for rec in recs:
                raw_epic = str(rec.get("voterId") or "").strip().upper()
                card_img_path = rec.get("cardImage", "")
                # If OCR missed or corrupted EPIC, immediately recover at 300% zoom from top-right card box!
                if not VALID_EPIC_RE.match(raw_epic) and card_img_path:
                    fixed_epic = recover_epic_from_card_image(card_img_path)
                    if fixed_epic:
                        raw_epic = fixed_epic
                # Never silently drop a valid voter slot even if name OCR was momentarily faint
                if not rec.get("name") and not raw_epic and not rec.get("voterSerial"):
                    continue
                member_obj = {
                    "voterSerial": rec.get("voterSerial") or "",
                    "name": rec.get("name") or "नाम अपठनीय (समीक्षा आवश्यक)",
                    "guardianName": rec.get("guardianName") or "",
                    "relationType": rec.get("relationType") or "",
                    "voterId": raw_epic,
                    "houseNumber": rec.get("houseNumber") or "",
                    "age": rec.get("age"),
                    "gender": rec.get("gender") or "",
                    "sectionNumber": sec_num or rec.get("sectionNumber") or "",
                    "sectionName": sec_name or rec.get("sectionName") or "",
                    "supplementType": page_hdr.get("supplementType") or rec.get("supplementType") or "",
                    "supplementDate": page_hdr.get("supplementDate") or rec.get("supplementDate") or "",
                    "isDeleted": bool(rec.get("isDeleted") or page_hdr.get("pageIsDeleted")),
                    "deletionDate": (page_hdr.get("supplementDate") or "") if (rec.get("isDeleted") or page_hdr.get("pageIsDeleted")) else "",
                    "deletionReason": rec.get("deletionReason") or ("विलोपन सूची" if page_hdr.get("pageIsDeleted") else ""),
                    "photo": file_to_data_uri(rec.get("photo", "")),
                    "cardImage": file_to_data_uri(card_img_path),
                }
                batch.append(member_obj)
                if len(batch) >= 5:
                    upload_batch(base_url, token, cover_header, batch)
                    synced_count += len(batch)
                    batch = []

            ev = {"type": "page_done", "file": pdf_path.name, "page": page_no, "totalPages": total_pages, "synced": synced_count}
            emit(ev)
            if on_event:
                if on_event(ev) == "cancelled":
                    return synced_count

        if batch:
            upload_batch(base_url, token, cover_header, batch)
            synced_count += len(batch)

    expected_total = _load_expected_part_total(part_num)
    verify_status = "OK" if (not expected_total or synced_count >= expected_total) else f"SHORT_BY_{expected_total - synced_count}"
    done_ev = {
        "type": "file_done",
        "file": pdf_path.name,
        "partNumber": part_num,
        "synced": synced_count,
        "expectedPdfTotal": expected_total,
        "verifyStatus": verify_status,
    }
    emit(done_ev)
    if on_event:
        on_event(done_ev)
    return synced_count


def clean_user_path(raw: str) -> Path:
    s = str(raw or "").strip().strip('"').strip("'")
    if s.lower().startswith("file:///"):
        s = s[8:]
    elif s.lower().startswith("file://"):
        s = s[7:]
    s = urllib.parse.unquote(s)
    if os.name == "nt" and re.match(r"^/[A-Za-z]:", s):
        s = s[1:]
    return Path(s)


def login_for_token(base_url: str, identifier: str, password: str) -> str:
    login_url = base_url.rstrip("/") + "/api/auth/login"
    data = json.dumps({"email": identifier, "identifier": identifier, "password": password}).encode("utf-8")
    req = urllib.request.Request(
        login_url,
        data=data,
        method="POST",
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        res = json.loads(resp.read().decode("utf-8", errors="replace") or "{}")
    token = res.get("token") or ""
    if not token:
        raise RuntimeError(res.get("message") or "Login failed: token not returned")
    return token


def run_folder_sync(path_str: str, parts_str: str, base_url: str, token: str, on_event=None):
    target = clean_user_path(path_str)
    if not target.exists():
        raise FileNotFoundError(f"Path not found: {target}")

    if target.is_file() and target.suffix.lower() == ".pdf":
        pdfs = [target]
    elif target.is_dir():
        pdfs = sorted(target.glob("*.pdf"), key=lambda p: (int(extract_part_number(p)) if extract_part_number(p).isdigit() else 999999, p.name))
    else:
        raise ValueError("Please select a valid PDF file or folder containing PDFs.")

    allowed = parse_parts_filter(parts_str)
    if allowed:
        pdfs = [p for p in pdfs if extract_part_number(p) in allowed]

    if not pdfs:
        raise ValueError("No matching PDF files found in the selected path.")

    scan_ev = {"type": "scan_done", "totalFiles": len(pdfs)}
    emit(scan_ev)
    if on_event:
        on_event(scan_ev)
    total_synced = 0
    for idx, pdf in enumerate(pdfs, 1):
        try:
            res_synced = process_single_pdf(pdf, base_url, token, idx, len(pdfs), on_event=on_event)
            total_synced += res_synced or 0
        except Exception as err:
            err_ev = {"type": "file_error", "file": pdf.name, "message": str(err)}
            emit(err_ev)
            if on_event:
                on_event(err_ev)

    all_ev = {"type": "all_done", "totalFiles": len(pdfs), "totalSynced": total_synced}
    emit(all_ev)
    if on_event:
        on_event(all_ev)


def watch_jobs(base_url: str, token: str):
    worker_name = socket.gethostname()
    claim_url = base_url.rstrip("/") + "/api/import/desktop-sync-jobs/claim"
    emit({"type": "watch_ready", "message": f"Desktop CPU तैयार ({worker_name}) — मोबाइल जॉब की प्रतीक्षा में…"})
    while True:
        try:
            claimed = _api_json(claim_url, token, method="POST", body={"workerName": worker_name})
            job = claimed.get("job")
            if not job:
                time.sleep(3)
                continue
            job_id = job["_id"]
            update_url = base_url.rstrip("/") + f"/api/import/desktop-sync-jobs/{job_id}"
            state = {"synced": 0, "file_synced": 0}

            def report(ev):
                t = ev.get("type")
                payload = {}
                if t == "scan_done":
                    payload = {"totalFiles": ev.get("totalFiles", 0), "message": f"कुल {ev.get('totalFiles', 0)} PDF मिलीं"}
                elif t == "file_start":
                    state["file_synced"] = 0
                    payload = {
                        "currentFileIndex": ev.get("fileIndex", 0),
                        "totalFiles": ev.get("totalFiles", 0),
                        "currentFile": ev.get("file", ""),
                        "currentPage": 0,
                        "totalPages": ev.get("totalPages", 0),
                        "message": f"[{ev.get('fileIndex', 0)}/{ev.get('totalFiles', 0)}] {ev.get('file', '')}",
                    }
                elif t == "page_done":
                    delta = int(ev.get("synced", 0) or 0) - state["file_synced"]
                    if delta > 0:
                        state["synced"] += delta
                        state["file_synced"] = int(ev.get("synced", 0) or 0)
                    payload = {
                        "currentPage": ev.get("page", 0),
                        "totalPages": ev.get("totalPages", 0),
                        "totalSynced": state["synced"],
                        "message": f"{ev.get('file', '')} पेज {ev.get('page', 0)}/{ev.get('totalPages', 0)} ({state['synced']} मतदाता)",
                    }
                elif t == "file_done":
                    delta = int(ev.get("synced", 0) or 0) - state["file_synced"]
                    if delta > 0:
                        state["synced"] += delta
                    payload = {"totalSynced": state["synced"], "message": f"✅ {ev.get('file', '')} पूरा"}
                elif t == "all_done":
                    payload = {"status": "completed", "totalSynced": state["synced"], "message": f"🎉 पूरा! {state['synced']} मतदाता अपलोड हुए"}
                elif t == "file_error":
                    payload = {"message": f"⚠️ {ev.get('file', '')}: {ev.get('message', '')}"}
                if payload:
                    try:
                        updated = _api_json(update_url, token, method="PATCH", body=payload)
                        if updated.get("job", {}).get("status") == "cancelled":
                            return "cancelled"
                    except Exception:
                        pass
                return None

            try:
                run_folder_sync(job.get("folderPath", ""), job.get("partsFilter", "all"), base_url, token, on_event=report)
            except Exception as err:
                try:
                    _api_json(update_url, token, method="PATCH", body={"status": "failed", "message": f"❌ {err}"})
                except Exception:
                    pass
        except Exception as loop_err:
            emit({"type": "watch_error", "message": str(loop_err)})
            time.sleep(5)


def main():
    parser = argparse.ArgumentParser(description="Desktop Fast Folder PDF Sync (Laptop CPU -> VPS JSON API)")
    parser.add_argument("--path", required=False, default="", help="Folder path containing PDFs or a single PDF file path")
    parser.add_argument("--base-url", default="https://politics.mathxmedia.tech", help="Backend API base URL")
    parser.add_argument("--token", default="", help="Admin JWT token (optional if --email/--password or --interactive-login used)")
    parser.add_argument("--email", default="", help="Admin email or mobile number")
    parser.add_argument("--password", default="", help="Admin password")
    parser.add_argument("--interactive-login", action="store_true", help="Prompt for Admin email/mobile & password")
    parser.add_argument("--parts", default="all", help="Optional part numbers e.g. '185,186' or '1-10' or 'all'")
    parser.add_argument("--watch", action="store_true", help="Poll backend queue for mobile-submitted folder jobs")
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
            emit({"type": "error", "message": "Please provide --token or --email and --password (or --interactive-login)."})
            sys.exit(1)
        try:
            token = login_for_token(args.base_url, email, password)
            print("Login successful! Starting Desktop Fast Folder Sync Worker...", flush=True)
        except Exception as err:
            emit({"type": "error", "message": f"Login failed: {err}"})
            sys.exit(1)

    if args.watch:
        watch_jobs(args.base_url, token)
        return

    if not args.path:
        emit({"type": "error", "message": "Please select a valid PDF file or folder containing PDFs."})
        sys.exit(1)

    try:
        run_folder_sync(args.path, args.parts, args.base_url, token)
    except Exception as err:
        emit({"type": "error", "message": str(err)})
        sys.exit(1)


if __name__ == "__main__":
    main()
