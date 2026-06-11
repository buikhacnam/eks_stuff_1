from __future__ import annotations

import os
from typing import Any

import httpx
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field


SERVICE_B_BASE_URL = os.getenv(
    "SERVICE_B_BASE_URL",
    "http://service-b.k8s-one.svc.cluster.local:8080",
).rstrip("/")
REQUEST_TIMEOUT_SECONDS = float(os.getenv("REQUEST_TIMEOUT_SECONDS", "10"))

app = FastAPI(title="service-a", version="1.0.0")


class RequestPayload(BaseModel):
    request_id: str | None = None
    payload: dict[str, Any] = Field(default_factory=dict)


@app.get("/healthz")
async def healthz() -> dict[str, str]:
    return {"service": "service-a", "status": "ok"}


@app.post("/requests")
async def create_request(body: RequestPayload) -> dict[str, Any]:
    upstream = await _call_service_b("POST", "/requests", json=body.model_dump(exclude_none=True))
    return {"gateway": "service-a", "upstream": upstream}


@app.get("/requests/{request_id}")
async def get_request(request_id: str) -> dict[str, Any]:
    upstream = await _call_service_b("GET", f"/requests/{request_id}")
    return {"gateway": "service-a", "upstream": upstream}


async def _call_service_b(method: str, path: str, **kwargs: Any) -> dict[str, Any]:
    url = f"{SERVICE_B_BASE_URL}{path}"
    async with httpx.AsyncClient(timeout=REQUEST_TIMEOUT_SECONDS) as client:
        response = await client.request(method, url, **kwargs)

    if response.status_code >= 400:
        detail: Any
        try:
            detail = response.json()
        except ValueError:
            detail = {"message": response.text}

        if response.status_code == 404:
            raise HTTPException(status_code=404, detail=detail)

        raise HTTPException(status_code=502, detail={"upstream_error": detail, "status_code": response.status_code})

    return response.json()
