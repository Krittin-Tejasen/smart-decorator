"""
debug.py
─────────
GET  /debug/sizing-log       — download all files in debug_sizing/ as a zip
GET  /debug/sizing-log/json  — return only the .json files as a JSON array
DELETE /debug/sizing-log     — delete all files so the next run starts fresh
GET  /debug/sessions         — list the scan + photo pairs in scan_n_photo/
GET  /debug/sessions/{name}  — download one of those files

Useful when DEBUG_SIZING=true is set in backend/.env.  The Flutter test
screen calls the JSON endpoint after each run to show intermediate values
inline, and calls the zip endpoint when the user taps "Save Debug Log".
"""

import io
import json as _json
import re
import zipfile
from pathlib import Path

from fastapi import APIRouter, HTTPException
from fastapi.responses import FileResponse, StreamingResponse

router = APIRouter(tags=["debug"])
_DEBUG_DIR = Path(__file__).parent / "debug_sizing"
_SESSIONS_DIR = Path(__file__).parent.parent / "scan_n_photo"

# "scan_3.json" and "scan_3 2.json" (a Finder copy) are both session 3.
_SCAN_NAME = re.compile(r"scan_(\d+)( \d+)?\.json")
_PHOTO_NAME = re.compile(r"ar_photo_(\d+)( \d+)?\.jpg")


def _numbered_files(pattern):
    """Map session number to file name for the files matching pattern."""
    if not _SESSIONS_DIR.is_dir():
        return {}
    matches = (pattern.fullmatch(f.name) for f in sorted(_SESSIONS_DIR.iterdir()))
    return {int(m[1]): m[0] for m in matches if m}


@router.get("/debug/sizing-log")
def download_sizing_log():
    """Zip up everything in debug_sizing/ and return it as a download."""
    files = sorted(_DEBUG_DIR.glob("*")) if _DEBUG_DIR.exists() else []

    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as zf:
        if not files:
            zf.writestr(
                "README.txt",
                "No debug files found.\n"
                "Set DEBUG_SIZING=true in backend/.env (or backend/backend.env),\n"
                "then run a generation with segment=true to produce logs.\n",
            )
        else:
            for f in files:
                if f.is_file():
                    zf.write(f, f.name)

    buf.seek(0)
    return StreamingResponse(
        buf,
        media_type="application/zip",
        headers={"Content-Disposition": "attachment; filename=sizing_debug.zip"},
    )


@router.get("/debug/sizing-log/json")
def get_sizing_log_json():
    """Return all .json files from debug_sizing/ as a list, newest first.

    Each entry is {"filename": "...", "content": {...}}.  Returns an empty
    list when DEBUG_SIZING is not set or no run has been made yet.
    """
    if not _DEBUG_DIR.exists():
        return {"files": []}

    files = sorted(
        _DEBUG_DIR.glob("*.json"),
        key=lambda f: f.stat().st_mtime,
    )

    result = []
    for f in files:
        try:
            result.append({"filename": f.name, "content": _json.loads(f.read_text())})
        except Exception:
            pass

    return {"files": result}


@router.delete("/debug/sizing-log")
def clear_sizing_log():
    """Delete all files in debug_sizing/ so the next run starts fresh."""
    deleted = 0
    if _DEBUG_DIR.exists():
        for f in _DEBUG_DIR.glob("*"):
            if f.is_file():
                f.unlink()
                deleted += 1
    return {"deleted": deleted}


@router.get("/debug/sessions")
def list_sessions():
    """Scan files in scan_n_photo/, each with the photo of the same number."""
    scans = _numbered_files(_SCAN_NAME)
    photos = _numbered_files(_PHOTO_NAME)
    return {
        "sessions": [
            {"scan_file": scans[n], "photo_file": photos.get(n)}
            for n in sorted(scans)
        ]
    }


@router.get("/debug/sessions/{name}")
def get_session_file(name: str):
    # Only names the listing can return, so no path outside the folder.
    listed = [*_numbered_files(_SCAN_NAME).values(), *_numbered_files(_PHOTO_NAME).values()]
    if name not in listed:
        raise HTTPException(status_code=404, detail="No such session file")
    return FileResponse(_SESSIONS_DIR / name)
