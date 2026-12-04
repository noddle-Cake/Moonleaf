import hashlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4
from zipfile import ZipFile

from fastapi import HTTPException, Request

from moonleaf_narrator import service


def upload(book, digest):
    async def receive():
        return {"type": "http.request", "body": book}

    return Request(
        {"type": "http", "headers": [(b"x-book-sha256", digest.encode())]}, receive
    )


class QueueTest(unittest.IsolatedAsyncioTestCase):
    async def test_retry_has_one_job_and_cannot_replace_its_book(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch.object(service, "JOBS", Path(folder)),
        ):
            out = io.BytesIO()
            with ZipFile(out, "w") as epub:
                epub.writestr("META-INF/container.xml", "<container/>")
            book = out.getvalue()
            digest = hashlib.sha256(book).hexdigest()
            uid = uuid4()
            result = await service.submit(uid, upload(book, digest))
            self.assertEqual(service.progress(uid)["state"], "queued")
            self.assertEqual(result, await service.submit(uid, upload(book, digest)))
            self.assertEqual(list(Path(folder).iterdir()), [Path(folder) / str(uid)])
            with self.assertRaises(HTTPException) as conflict:
                await service.submit(uid, upload(b"", "a" * 64))
            self.assertEqual(conflict.exception.status_code, 409)
            with self.assertRaises(HTTPException) as incomplete:
                await service.submit(uuid4(), upload(book[:10], digest))
            self.assertEqual(incomplete.exception.status_code, 400)
            self.assertEqual(list(Path(folder).iterdir()), [Path(folder) / str(uid)])
