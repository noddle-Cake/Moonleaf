"""Tailnet audiobook queue. One loopback server owns the work directory."""

import asyncio
import hashlib
import json
import logging
import re
import sys
import tempfile
from contextlib import asynccontextmanager
from pathlib import Path
from uuid import UUID
from zipfile import BadZipFile, ZipFile

import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse

from .render import DATA

JOBS = DATA / "jobs"


def store(path, value):
    tmp = path.with_suffix(".new")
    tmp.write_text(json.dumps(value))
    tmp.replace(path)


def status(job):
    try:
        return json.loads((job / "status.json").read_text())
    except FileNotFoundError as e:
        raise HTTPException(404, "Unknown render") from e


async def render_job(job):
    info = status(job)

    def update(state, detail, **extra):
        info.update(state=state, detail=detail, **extra)
        store(job / "status.json", info)

    update("rendering", "Starting renderer")
    args = [
        str(Path(sys.executable).with_name("narrator")),
        "render",
        str(job / "source.epub"),
        str(job / "result.epub"),
        "--attribution",
        info["attribution"],
    ]
    if info["engine"] != "kokoro":
        args.extend(["--voice-engine", info["engine"]])
    proc = await asyncio.create_subprocess_exec(
        *args, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT
    )
    try:
        with (job / "render.log").open("wb", buffering=0) as log:
            async for line in proc.stdout:
                log.write(line)
                message = line.decode(errors="replace").strip()
                if message.startswith("Assigning speakers · chapter ") or message in {
                    "Waiting for the transcode to finish",
                    "Loading voices",
                }:
                    update("rendering", message)
                elif m := re.match(r"Recording (\d+)/(\d+) ", message):
                    update("rendering", f"Recording chapter {m[1]} of {m[2]}")
        if await proc.wait():
            update("failed", "Rendering failed. See the job log on the 5820.")
            return
        with (job / "result.epub").open("rb") as f:
            digest = hashlib.file_digest(f, "sha256").hexdigest()
        update("ready", "Ready to download", result_sha256=digest)
    finally:
        if proc.returncode is None:
            proc.terminate()
            await proc.wait()


async def work():
    while True:
        for job in sorted(JOBS.glob("*/status.json"), key=lambda p: p.stat().st_mtime):
            if status(job.parent)["state"] in ("queued", "rendering"):
                try:
                    await render_job(job.parent)
                except Exception as error:
                    logging.exception("Renderer failed for %s", job.parent.name)
                    info = status(job.parent)
                    store(job, dict(info, state="failed", detail=str(error)))
        await asyncio.sleep(1)


@asynccontextmanager
async def lifespan(app):
    JOBS.mkdir(parents=True, exist_ok=True, mode=0o700)
    worker = asyncio.create_task(work())
    try:
        yield
    finally:
        worker.cancel()
        await asyncio.gather(worker, return_exceptions=True)


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None)


@app.get("/v1/voices")
def voices():
    engines = ["kokoro"]
    if (DATA / "models/xtts-v2/verified").is_file() and (
        DATA / "xtts-env/bin/python"
    ).is_file():
        engines.append("xtts-v2")
    return {
        "engines": engines,
        "haiku": (Path.home() / ".config/narrator/anthropic.key").is_file(),
    }


@app.get("/v1/jobs/{job_id}")
def progress(job_id: UUID):
    return status(JOBS / str(job_id))


@app.get("/v1/jobs/{job_id}/book")
def download(job_id: UUID):
    job = JOBS / str(job_id)
    if status(job)["state"] != "ready":
        raise HTTPException(409, "Render is not ready")
    return FileResponse(job / "result.epub", media_type="application/epub+zip")


@app.put("/v1/jobs/{job_id}", status_code=202)
async def submit(
    job_id: UUID, request: Request, engine: str = "kokoro", attribution: str = "ollama"
):
    digest = request.headers.get("x-book-sha256", "")
    if not re.fullmatch("[0-9a-f]{64}", digest):
        raise HTTPException(400, "Expected a book digest")
    job = JOBS / str(job_id)
    params = dict(engine=engine, attribution=attribution, source_sha256=digest)

    def existing():
        info = status(job)
        if any(info[k] != v for k, v in params.items()):
            raise HTTPException(409, "Job ID already belongs to a different request")
        return info

    if job.exists():
        return existing()
    caps = voices()
    if engine not in caps["engines"] or attribution not in ("ollama", "haiku"):
        raise HTTPException(400, "Unknown or unavailable voice option")
    if attribution == "haiku" and not caps["haiku"]:
        raise HTTPException(400, "Haiku is not configured on this server")
    with tempfile.TemporaryDirectory(dir=JOBS) as staging:
        pending = Path(staging) / "upload"
        pending.mkdir()
        h = hashlib.sha256()
        size = 0
        with (pending / "source.epub").open("wb") as f:
            async for chunk in request.stream():
                size += len(chunk)
                if size > 512 * 1024**2:
                    raise HTTPException(413, "Book exceeds 512 MiB")
                h.update(chunk)
                f.write(chunk)
        if h.hexdigest() != digest:
            raise HTTPException(400, "Incomplete book")
        try:
            with ZipFile(pending / "source.epub") as epub:
                if (
                    "META-INF/container.xml" not in epub.namelist()
                    or sum(e.file_size for e in epub.infolist()) > 1024**3
                ):
                    raise ValueError
        except (ValueError, BadZipFile) as error:
            raise HTTPException(400, "Unsupported EPUB") from error
        store(
            pending / "status.json",
            dict(params, state="queued", detail="Queued on the 5820"),
        )
        if job.exists():
            return existing()
        pending.rename(job)
    return status(job)


def main():
    uvicorn.run(app, host="127.0.0.1", port=8772, access_log=False)
