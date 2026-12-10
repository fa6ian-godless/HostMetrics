import hmac
import os
from pathlib import Path
from typing import Any, Dict

import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

import database


STATIC_DIR = Path(__file__).resolve().parent / "static"
API_TOKEN = os.environ.get("HOSTMETRICS_API_TOKEN", "")
HOST = os.environ.get("HOSTMETRICS_PORT", "127.0.0.1")
PORT = int(os.environ.get("HOSTMETRICS_PORT", "8000"))

app = FastAPI()

app.mount("/static", StaticFiles(directory = STATIC_DIR), name = "static")


@app.post("/metrics")
async def receive_metrics(request: Request) -> Dict[str, Any]:

    supplied_token = request.headers.get("X-API-Key")

    if not API_TOKEN or not hmac.compare_digest(supplied_token, API_TOKEN):
        raise HTTPException(status_code = 401, detail = "Invalid API token")
    
    try:

        data = await request.json()
    
    except Exception:
        raise HTTPException(status_code = 400, detail = "Invalid JSON")
    
    server_name = (data.get("server_name") or "").strip()

    if not server_name:
        raise HTTPException(status_code = 400, detail = "Missing server_name")
    
    for key in ("cpu", "memory", "swap", "storage", "network", "uptime"):

        if key not in data:
            raise HTTPException(status_code = 400,
                                detail = f"Missing field: {key}")
    
    try:

        server_id = database.get_or_create_server(server_name)
        database.insert_metrics(server_id, data)
    
    except Exception:
        raise HTTPException(status_code = 500, detail = "Database error")
    
    return {"status": "ok", "server_id": server_id}


@app.get("/servers")
async def list_servers() -> list:
    return database.list_servers()


@app.get("/servers/{server_id}/metrics")
async def server_metrics(server_id: int) -> Dict[str, Any]:

    metrics = database.get_latest_metrics(server_id)
    
    if not metrics:
        raise HTTPException(status_code = 404,
                            detail = "No metrics for this server yet")
    
    return metrics


@app.get("/metrics")
async def all_latest_metrics() -> list:
    return database.get_all_latest_metrics()


@app.post("/admin/cleanup")
async def cleanup_metrics(keep: int = 500) -> Dict[str, Any]:

    deleted = database.cleanup_old_metrics(keep_per_server = keep)
    
    return {"deleted": deleted, "keep_per_server": keep}


@app.get("/")
async def root():
    return FileResponse(STATIC_DIR / "index.html")


if __name__ == "__main__":
    uvicorn.run("main:app", host = HOST, port = PORT)