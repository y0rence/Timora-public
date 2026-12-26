"""Textbooks and lesson practice for the authenticated Telegram and VK mini apps."""

from fastapi import APIRouter, HTTPException
from pydantic import Field

import mini_app
import roles
import study_practice as practice
import textbooks
from mini_app import SessionPayload

router = APIRouter(prefix="/api/mini", tags=["mini-app"])


def _owner(payload: SessionPayload) -> str:
    return mini_app._profile_id(mini_app._user(payload.initData))


class BookScope(SessionPayload):
    expectedInstitution: str | None = Field(None, max_length=80)
    expectedGroup: str | None = Field(None, max_length=200)


def _book_member(payload: BookScope) -> tuple[str, str, bool]:
    member = textbooks.member(_owner(payload))
    institution, group, _ = member
    if not group and payload.expectedGroup is not None:
        raise HTTPException(403, "Подтвердите участие в группе через старосту или код группы, чтобы открыть общие учебники.")
    if ((payload.expectedInstitution is not None and payload.expectedInstitution.strip().lower() != institution.lower())
            or (payload.expectedGroup is not None and roles.norm_group(payload.expectedGroup) != roles.norm_group(group))):
        raise HTTPException(409, "Учебники доступны в своей учебной группе. Переключитесь на неё в профиле.")
    return member


class BookUpload(BookScope, textbooks.Upload):
    pass


class BookID(BookScope, textbooks.RemoveBook):
    pass


class DeckList(SessionPayload, practice.ListDecks):
    pass


class DeckID(SessionPayload, practice.DeckID):
    pass


class Deck(SessionPayload, practice.Deck):
    pass


class Quiz(SessionPayload, practice.QuizRequest):
    pass


@router.post("/textbooks/list")
def book_list(payload: BookScope):
    return textbooks.list_for(_book_member(payload))


@router.post("/textbooks/upload")
def book_upload(payload: BookUpload):
    return textbooks.upload_for(payload, _book_member(payload))


@router.post("/textbooks/remove")
def book_remove(payload: BookID):
    return textbooks.remove_for(payload, _book_member(payload))


@router.post("/textbooks/pdf")
def book_pdf(payload: BookID):
    return textbooks.download_for(payload.id, _book_member(payload))


@router.post("/study-practice/list")
def deck_list(payload: DeckList):
    return practice.decks_for(payload, practice.scope_for(_owner(payload)))


@router.post("/study-practice/get")
def deck_get(payload: DeckID):
    return practice.get_for(payload, practice.scope_for(_owner(payload)))


@router.post("/study-practice/publish")
def deck_publish(payload: Deck):
    return practice.publish_for(payload, practice.scope_for(_owner(payload)))


@router.post("/study-practice/remove")
def deck_remove(payload: DeckID):
    return practice.remove_for(payload, practice.scope_for(_owner(payload)))


@router.post("/study-practice/quiz")
async def quiz(payload: Quiz):
    mini_app._user(payload.initData)
    return await practice.generate_quiz(payload)
