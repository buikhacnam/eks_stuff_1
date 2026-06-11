from __future__ import annotations

import os
from datetime import UTC, datetime
from functools import lru_cache
from typing import Any
from uuid import uuid4

import boto3
from botocore.exceptions import BotoCoreError, ClientError
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, Field


AWS_REGION = os.getenv("AWS_REGION", os.getenv("AWS_DEFAULT_REGION", "ap-southeast-1"))
DDB_TABLE_NAME = os.getenv("DDB_TABLE_NAME", "k8s_one_requests")

app = FastAPI(title="service-b", version="1.0.0")


class RequestPayload(BaseModel):
    request_id: str | None = None
    payload: dict[str, Any] = Field(default_factory=dict)


@app.get("/healthz")
async def healthz() -> dict[str, str]:
    return {"service": "service-b", "status": "ok"}


@app.post("/requests")
async def create_request(body: RequestPayload) -> dict[str, Any]:
    table = _get_table()
    request_id = body.request_id or str(uuid4())
    timestamp = _utc_timestamp()

    try:
        existing = table.get_item(Key={"request_id": request_id}).get("Item")
        item = {
            "request_id": request_id,
            "payload": body.payload,
            "stored_at": existing["stored_at"] if existing else timestamp,
            "updated_at": timestamp,
            "source": "service-b",
        }
        table.put_item(Item=item)
    except (BotoCoreError, ClientError) as exc:
        raise HTTPException(status_code=500, detail={"message": "failed to store request", "error": str(exc)}) from exc

    return item


@app.get("/requests/{request_id}")
async def get_request(request_id: str) -> dict[str, Any]:
    table = _get_table()

    try:
        item = table.get_item(Key={"request_id": request_id}).get("Item")
    except (BotoCoreError, ClientError) as exc:
        raise HTTPException(status_code=500, detail={"message": "failed to load request", "error": str(exc)}) from exc

    if not item:
        raise HTTPException(status_code=404, detail={"message": f"request {request_id} not found"})

    return item


@lru_cache
def _get_table():
    dynamodb = boto3.resource("dynamodb", region_name=AWS_REGION)
    return dynamodb.Table(DDB_TABLE_NAME)


def _utc_timestamp() -> str:
    return datetime.now(UTC).isoformat().replace("+00:00", "Z")
