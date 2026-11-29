from pathlib import Path

from dotenv import load_dotenv

# Load .env BEFORE importing any module that reads env vars at import time
# (e.g. spatial_measurement._DEBUG = os.getenv("DEBUG_SIZING")).
for _env_name in (".env", "backend.env"):
    load_dotenv(Path(__file__).with_name(_env_name))

from fastapi import FastAPI

from debug import router as debug_router
from generation import router as generation_router
from product_matching import router as product_matching_router
from segmentation import router as segmentation_router

app = FastAPI()
app.include_router(generation_router)
app.include_router(segmentation_router)
app.include_router(product_matching_router)
app.include_router(debug_router)


@app.get("/")
def root():
    return {
        "message": "Smart Decorator API Running",
    }
