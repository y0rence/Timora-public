"""Групповые PDF в приложении iOS. Группа и роль берутся из профиля на сервере."""
import base64
import binascii
from contextlib import closing
import uuid

from fastapi import APIRouter, HTTPException, Request, Response
from pydantic import BaseModel, Field

import roles
import sqlite_db
from app_bridge import device_profile, _device_or_401

router = APIRouter(prefix="/api/app/textbooks")
MAX_BYTES = 24 * 1024 * 1024
_db_path = ""


def configure(path):
    global _db_path
    _db_path = path
    with closing(sqlite_db.connect(path)) as db, db:
        db.execute("""CREATE TABLE IF NOT EXISTS group_textbooks(
            id TEXT PRIMARY KEY, institution TEXT NOT NULL, cohort TEXT NOT NULL,
            title TEXT NOT NULL, pdf BLOB NOT NULL)""")
        db.execute("CREATE INDEX IF NOT EXISTS idx_textbooks_group ON group_textbooks(institution, cohort)")


def membership(request):
    return member(device_profile(_device_or_401(request)))


def member(user_id):
    card = roles.card(user_id)
    if card and card["verified"] and not card["blocked"]:
        return card["institution"], card["group"], card["role"] == "starosta"
    return "", "", False


@router.post("/list")
def list_books(request: Request):
    return list_for(membership(request))


def list_for(member):
    institution, cohort, can_publish = member
    with closing(sqlite_db.connect(_db_path)) as db:
        rows = db.execute("SELECT id,title FROM group_textbooks WHERE institution=? AND cohort=? ORDER BY rowid DESC",
                          (institution, cohort))
        return {"items": [{"id": r["id"], "title": r["title"]} for r in rows], "canPublish": can_publish}


class Upload(BaseModel):
    title: str = Field(min_length=1, max_length=120)
    pdf: str = Field(max_length=MAX_BYTES * 4 // 3)


@router.post("/upload")
def upload(payload: Upload, request: Request):
    return upload_for(payload, membership(request))


def upload_for(payload, member):
    institution, cohort, allowed = member
    if not allowed or not institution or not cohort:
        raise HTTPException(403, "Загружать учебники группы может староста.")
    title = payload.title.strip()
    try:
        pdf = base64.b64decode(payload.pdf, validate=True)
    except (ValueError, binascii.Error):
        raise HTTPException(400, "Не удалось прочитать PDF.") from None
    if not title or not pdf.startswith(b"%PDF-") or b"%%EOF" not in pdf[-1024:]:
        raise HTTPException(400, "Проверьте название и формат PDF.")
    with closing(sqlite_db.connect(_db_path)) as db, db:
        db.execute("BEGIN IMMEDIATE")
        size = db.execute("SELECT coalesce(sum(length(pdf)),0) FROM group_textbooks WHERE institution=? AND cohort=?",
                          (institution, cohort)).fetchone()[0]
        if size + len(pdf) > 512 * 1024 * 1024:
            raise HTTPException(409, "Хранилище группы заполнено.")
        book_id = uuid.uuid4().hex
        db.execute("INSERT INTO group_textbooks VALUES(?,?,?,?,?)", (book_id, institution, cohort, title, pdf))
    return {"id": book_id, "title": title}


class RemoveBook(BaseModel):
    id: str = Field(pattern=r"^[0-9a-f]{32}$")


@router.post("/remove")
def remove_book(payload: RemoveBook, request: Request):
    return remove_for(payload, membership(request))


def remove_for(payload, member):
    institution, cohort, allowed = member
    if not allowed or not institution or not cohort:
        raise HTTPException(403, "Удалять учебники группы может староста.")
    with closing(sqlite_db.connect(_db_path)) as db, db:
        db.execute("DELETE FROM group_textbooks WHERE id=? AND institution=? AND cohort=?",
                   (payload.id, institution, cohort))
    return {"ok": True}


@router.get("/{book_id}")
def download(book_id: str, request: Request):
    return download_for(book_id, membership(request))


def download_for(book_id, member):
    institution, cohort, _ = member
    with closing(sqlite_db.connect(_db_path)) as db:
        row = db.execute("SELECT pdf FROM group_textbooks WHERE id=? AND institution=? AND cohort=?",
                         (book_id, institution, cohort)).fetchone()
    if row is None:
        raise HTTPException(404, "Учебник не найден.")
    return Response(row["pdf"], media_type="application/pdf", headers={"Cache-Control": "private, no-store"})
