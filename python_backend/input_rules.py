"""
Правила для входных данных API: длина и допустимые символы проверяются до бизнес-логики.

Pydantic отклоняет запрос с 422 ещё до обработчика — в базу и во внешние сервисы (ЭИОС, Telegram)
не уходят строки на мегабайт и управляющие символы; ФИО очищаются от угловых скобок.
"""

from __future__ import annotations

import re
from typing import Annotated

from pydantic import AfterValidator, StringConstraints

_CONTROL = {chr(code) for code in range(32)} | {"\x7f"}


def _no_control(value: str) -> str:
    if any(char in _CONTROL for char in value):
        raise ValueError("недопустимые символы")
    return value


def _clean_name(value: str) -> str:
    """ФИО и имена: управляющие символы и угловые скобки выбрасываем, а не отклоняем запрос —
    имя из Telegram вида «<3 Маша» не должно ломать синхронизацию профиля."""
    return " ".join("".join(char for char in value if char not in _CONTROL and char not in "<>").split())


def _email_or_empty(value: str) -> str:
    """Почта неверного формата не сохраняется (в базу не попадает мусор), но и не роняет запрос."""
    value = value.strip()
    return value if _EMAIL.match(value) else ""


_EMAIL = re.compile(r"^[^@\s<>]{1,64}@[^@\s<>]+\.[^@\s<>]{2,}$")


# Подписанные данные Telegram/VK: обычно до 2 КБ.
InitData = Annotated[str, StringConstraints(max_length=8192)]
# Логин ЭИОС: почта или табельный номер.
Login = Annotated[str, StringConstraints(strip_whitespace=True, max_length=128), AfterValidator(_no_control)]
# Пароль не обрезаем по краям: пробел может быть его частью.
Password = Annotated[str, StringConstraints(max_length=256), AfterValidator(_no_control)]
Email = Annotated[str, StringConstraints(strip_whitespace=True, max_length=254), AfterValidator(_email_or_empty)]
PersonName = Annotated[str, StringConstraints(max_length=128), AfterValidator(_clean_name)]
TelegramUsername = Annotated[str, StringConstraints(strip_whitespace=True, max_length=64,
                                                    pattern=r"^@?[A-Za-z0-9_]{0,64}$")]
Short = Annotated[str, StringConstraints(strip_whitespace=True, max_length=64), AfterValidator(_no_control)]
Text = Annotated[str, StringConstraints(max_length=4000)]
