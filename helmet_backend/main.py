import os
import logging
import secrets
from datetime import datetime, timezone
from io import BytesIO
from pathlib import Path

from bson import Binary, ObjectId
from bson.errors import InvalidId
from fastapi import FastAPI, File, Form, Header, HTTPException, Query, UploadFile
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import Response
from pymongo import MongoClient
from PIL import Image, UnidentifiedImageError
from dotenv import load_dotenv


load_dotenv(Path(__file__).with_name(".env"))
MONGODB_URI = os.getenv("MONGODB_URI")
APP_API_KEY = os.getenv("APP_API_KEY")
MONGODB_DATABASE = os.getenv("MONGODB_DATABASE", "traffic_violations")
MONGODB_COLLECTION = os.getenv("MONGODB_COLLECTION", "helmet_violations")
MAX_IMAGE_BYTES = 10 * 1024 * 1024

app = FastAPI(title="Helmet Violation API", version="1.0.0")
mongo_client = None
logger = logging.getLogger(__name__)


def require_api_key(supplied_key: str | None):
    if not APP_API_KEY:
        raise HTTPException(
            status_code=503,
            detail="Backend belum dikonfigurasi dengan APP_API_KEY.",
        )
    if not supplied_key or not secrets.compare_digest(supplied_key, APP_API_KEY):
        raise HTTPException(status_code=401, detail="API key tidak valid.")


def get_collection():
    global mongo_client
    if not MONGODB_URI:
        raise HTTPException(
            status_code=503,
            detail="Backend belum dikonfigurasi dengan MONGODB_URI.",
        )
    if mongo_client is None:
        mongo_client = MongoClient(
            MONGODB_URI,
            serverSelectionTimeoutMS=5000,
            connectTimeoutMS=5000,
        )
    return mongo_client[MONGODB_DATABASE][MONGODB_COLLECTION]


@app.get("/health")
async def health():
    return {"status": "ok"}


@app.post("/api/helmet-violations", status_code=201)
async def create_helmet_violation(
    location: str = Form(..., min_length=1, max_length=200),
    confidence: float = Form(..., ge=0, le=1),
    captured_at: datetime = Form(...),
    evidence: UploadFile = File(...),
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    require_api_key(x_api_key)
    if not evidence.content_type or not evidence.content_type.startswith("image/"):
        raise HTTPException(status_code=415, detail="Bukti harus berupa file gambar.")
    location = location.strip()
    if not location:
        raise HTTPException(status_code=422, detail="Lokasi tidak boleh kosong.")

    image_bytes = await evidence.read(MAX_IMAGE_BYTES + 1)
    if not image_bytes:
        raise HTTPException(status_code=400, detail="File bukti kosong.")
    if len(image_bytes) > MAX_IMAGE_BYTES:
        raise HTTPException(status_code=413, detail="Ukuran foto maksimal 10 MB.")

    try:
        with Image.open(BytesIO(image_bytes)) as image:
            image.verify()
            image_format = image.format
    except (UnidentifiedImageError, OSError):
        raise HTTPException(status_code=400, detail="File bukti bukan gambar valid.")

    if image_format not in {"JPEG", "PNG"}:
        raise HTTPException(
            status_code=415,
            detail="Format gambar yang didukung hanya JPEG dan PNG.",
        )

    captured_at = captured_at.astimezone(timezone.utc)
    document = {
        "jenis_pelanggaran": "no_helmet",
        "tanggal": captured_at.strftime("%Y-%m-%d"),
        "waktu": captured_at.strftime("%H:%M:%S"),
        "lokasi": location,
        "confidence": round(confidence, 5),
        "foto": Binary(image_bytes),
        "foto_content_type": "image/jpeg" if image_format == "JPEG" else "image/png",
        "foto_nama": evidence.filename or "helmet_violation.jpg",
        "created_at": datetime.now(timezone.utc),
    }

    try:
        result = await run_in_threadpool(get_collection().insert_one, document)
    except HTTPException:
        raise
    except Exception:
        logger.exception("Gagal menyimpan pelanggaran helm ke MongoDB.")
        raise HTTPException(
            status_code=502,
            detail="Gagal menyimpan pelanggaran ke MongoDB.",
        )

    return {"id": str(result.inserted_id), "status": "saved"}


@app.get("/api/helmet-violations")
async def list_helmet_violations(
    limit: int = Query(default=100, ge=1, le=100),
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    require_api_key(x_api_key)
    try:
        documents = await run_in_threadpool(
            lambda: list(
                get_collection()
                .find({"deleted_at": {"$exists": False}}, {"foto": 0})
                .sort("created_at", -1)
                .limit(limit)
            )
        )
    except HTTPException:
        raise
    except Exception:
        logger.exception("Gagal mengambil daftar pelanggaran helm dari MongoDB.")
        raise HTTPException(
            status_code=502,
            detail="Gagal mengambil data pelanggaran dari MongoDB.",
        )

    return {
        "items": [
            {
                "id": str(document["_id"]),
                "jenis_pelanggaran": document.get("jenis_pelanggaran", "no_helmet"),
                "tanggal": document.get("tanggal"),
                "waktu": document.get("waktu"),
                "lokasi": document.get("lokasi"),
                "confidence": document.get("confidence"),
            }
            for document in documents
        ]
    }


@app.delete("/api/helmet-violations/{record_id}")
async def delete_helmet_violation(
    record_id: str,
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    require_api_key(x_api_key)
    try:
        object_id = ObjectId(record_id)
    except (InvalidId, TypeError):
        raise HTTPException(status_code=404, detail="Data pelanggaran tidak ditemukan.")

    try:
        result = await run_in_threadpool(
            get_collection().update_one,
            {"_id": object_id, "deleted_at": {"$exists": False}},
            {"$set": {"deleted_at": datetime.now(timezone.utc)}},
        )
    except HTTPException:
        raise
    except Exception:
        logger.exception("Gagal menghapus pelanggaran helm dari riwayat.")
        raise HTTPException(
            status_code=502,
            detail="Gagal menghapus pelanggaran dari riwayat.",
        )

    if result.matched_count == 0:
        raise HTTPException(status_code=404, detail="Data pelanggaran tidak ditemukan.")
    return {"id": record_id, "status": "deleted"}


@app.post("/api/helmet-violations/{record_id}/restore")
async def restore_helmet_violation(
    record_id: str,
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    require_api_key(x_api_key)
    try:
        object_id = ObjectId(record_id)
    except (InvalidId, TypeError):
        raise HTTPException(status_code=404, detail="Data pelanggaran tidak ditemukan.")

    try:
        result = await run_in_threadpool(
            get_collection().update_one,
            {"_id": object_id, "deleted_at": {"$exists": True}},
            {"$unset": {"deleted_at": ""}},
        )
    except HTTPException:
        raise
    except Exception:
        logger.exception("Gagal memulihkan pelanggaran helm ke riwayat.")
        raise HTTPException(
            status_code=502,
            detail="Gagal memulihkan pelanggaran ke riwayat.",
        )

    if result.matched_count == 0:
        raise HTTPException(status_code=404, detail="Data pelanggaran tidak ditemukan.")
    return {"id": record_id, "status": "restored"}


@app.get("/api/helmet-violations/{record_id}/evidence")
async def get_helmet_violation_evidence(
    record_id: str,
    x_api_key: str | None = Header(default=None, alias="X-API-Key"),
):
    require_api_key(x_api_key)
    try:
        object_id = ObjectId(record_id)
    except (InvalidId, TypeError):
        raise HTTPException(status_code=404, detail="Data pelanggaran tidak ditemukan.")

    try:
        document = await run_in_threadpool(
            get_collection().find_one,
            {"_id": object_id},
            {"foto": 1, "foto_content_type": 1},
        )
    except HTTPException:
        raise
    except Exception:
        logger.exception("Gagal mengambil foto bukti pelanggaran dari MongoDB.")
        raise HTTPException(
            status_code=502,
            detail="Gagal mengambil foto bukti dari MongoDB.",
        )

    if not document or not document.get("foto"):
        raise HTTPException(status_code=404, detail="Foto bukti tidak ditemukan.")
    return Response(
        content=bytes(document["foto"]),
        media_type=document.get("foto_content_type", "image/jpeg"),
    )
