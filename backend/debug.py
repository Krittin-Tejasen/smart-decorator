"""
debug.py
─────────
GET /debug/sizing-log
  Downloads all files currently in backend/debug_sizing/ as a zip archive.
  Returns an empty zip with a README when no files exist yet.

  Useful when DEBUG_SIZING=true is set in backend/.env — the Flutter app
  calls this endpoint and saves the zip to the device's Documents folder.
"""

import io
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
