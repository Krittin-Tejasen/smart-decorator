"""
debug.py
─────────
GET  /debug/sizing-log       — download all files in debug_sizing/ as a zip
GET  /debug/sizing-log/json  — return only the .json files as a JSON array
DELETE /debug/sizing-log     — delete all files so the next run starts fresh

Useful when DEBUG_SIZING=true is set in backend/.env.  The Flutter test
screen calls the JSON endpoint after each run to show intermediate values
inline, and calls the zip endpoint when the user taps "Save Debug Log".
"""

import io
import json as _json
import zipfile
from pathlib import Path

from fastapi import APIRouter
from fastapi.responses import StreamingResponse

router = APIRouter(tags=["debug"])
_DEBUG_DIR = Path(__file__).parent / "debug_sizing"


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
