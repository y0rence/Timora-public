"""
Извлечение текста из вложений Timora AI — на сервере, чтобы работало даже с
текстовой моделью (у бесплатной qwen нет vision).

Поддержка: изображения (OCR через tesseract), PDF (pypdf), Word .docx,
.txt. Всё в памяти (без записи на диск → нет path traversal), с валидацией типа по
magic bytes и жёсткими лимитами размера/длины (защита от перерасхода и DoS).
"""

from __future__ import annotations

import base64
import io
import logging
import subprocess
import sys
import threading
import zipfile
from typing import Any, Optional
from xml.etree import ElementTree

log = logging.getLogger("native-api.attachments")

MAX_BYTES = 6 * 1024 * 1024      # один файл ≤ 6 МБ
MAX_TEXT_CHARS = 12_000          # столько текста максимум уходит модели с одного файла

# Разрешённые типы (allowlist). Всё остальное отклоняется.
IMAGE_MAGIC = [b"\xff\xd8\xff", b"\x89PNG\r\n\x1a\n", b"RIFF", b"GIF8"]
PDF_MAGIC = b"%PDF"
ZIP_MAGIC = b"PK\x03\x04"        # docx — это zip
# Разбираем только эти форматы картинок: TIFF, PPM, EPS и прочие декодеры Pillow с известными уязвимостями
# до файла не доходят, даже если клиент назвал его image/*. Картинка больше 40 Мп — отказ (защита от «бомбы»).
IMAGE_FORMATS = ("JPEG", "PNG", "WEBP", "GIF")
MAX_IMAGE_PIXELS = 40_000_000
# .docx распаковывается в памяти: архив на 6 МБ может развернуться в гигабайты («zip-бомба»).
MAX_DOCX_UNPACKED = 40 * 1024 * 1024


def _decode(data: str) -> bytes:
    """base64 (в т.ч. data-URL) → bytes, безопасно."""
    if not data:
        return b""
    if data.startswith("data:"):
        data = data.split(",", 1)[1] if "," in data else ""
    data = data.strip()
    if len(data) > 4 * ((MAX_BYTES + 2) // 3):
        return b""
    try:
        return base64.b64decode(data + "=" * (-len(data) % 4), validate=True)
    except Exception:
        return b""


def _looks_like_image(raw: bytes) -> bool:
    return any(raw.startswith(sig) for sig in IMAGE_MAGIC)


def _clip(text: str) -> str:
    text = (text or "").strip()
    return text[:MAX_TEXT_CHARS]


_PDF_SLOTS = threading.BoundedSemaphore(2)


class PdfBusy(Exception):
    """Оба обработчика PDF заняты."""


def _pdf_text(raw: bytes) -> str:
    if not _PDF_SLOTS.acquire(blocking=False):
        raise PdfBusy
    try:
        result = subprocess.run([sys.executable, __file__, "--pdf-worker"],
                                input=raw, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8)
        return result.stdout.decode("utf-8").strip() if result.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired, UnicodeError):
        return ""
    finally:
        _PDF_SLOTS.release()


def _pdf_worker(raw: bytes) -> str:
    from pypdf import PdfReader
    reader = PdfReader(io.BytesIO(raw))
    remaining = MAX_TEXT_CHARS
    chunks = []
    for index, page in enumerate(reader.pages):
        if index >= 30 or remaining <= 0:
            break
        text = (page.extract_text() or "")[:remaining]
        if text:
            chunks.append(text)
            remaining -= len(text) + 1
    return _clip("\n".join(chunks))


class _DocumentTree(ElementTree.TreeBuilder):
    def doctype(self, name, pubid, system):
        raise ValueError("DOCTYPE is not supported")


def _docx_text(raw: bytes) -> str:
    try:
        with zipfile.ZipFile(io.BytesIO(raw)) as archive:
            if sum(item.file_size for item in archive.infolist()) > MAX_DOCX_UNPACKED:
                log.warning("docx rejected: unpacked size over limit")
                return ""
            xml = archive.read("word/document.xml")
        parser = ElementTree.XMLParser(target=_DocumentTree())
        document = ElementTree.fromstring(xml, parser=parser)
        ns = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
        return _clip("\n".join("".join(node.text or "" for node in paragraph.iter(ns + "t"))
                               for paragraph in document.iter(ns + "p")))
    except Exception as error:
        log.warning("docx extract failed: %s", type(error).__name__)
        return ""


def _ocr_text(raw: bytes) -> str:
    try:
        from PIL import Image
        import pytesseract
        image = Image.open(io.BytesIO(raw), formats=IMAGE_FORMATS)
        if image.width * image.height > MAX_IMAGE_PIXELS:
            return ""
        image.load()  # валидация, что это реально картинка
        # Ограничиваем размер, чтобы OCR не жёг CPU.
        image.thumbnail((2000, 2000))
        return _clip(pytesseract.image_to_string(image, lang="rus+eng", timeout=6))
    except Exception as error:
        log.warning("ocr failed: %s", type(error).__name__)
        return ""


def extract(attachment: dict[str, Any], *, raise_pdf_busy: bool = False) -> Optional[dict[str, str]]:
    """Из вложения → {'name', 'text', 'type'} или None, если тип не поддержан/пусто.

    type: 'image' | 'pdf' | 'docx' | 'text'. text — извлечённое содержимое.
    """
    name = str(attachment.get("name") or "файл")[:120]
    mime = str(attachment.get("mime") or "").lower()
    kind = str(attachment.get("kind") or "").lower()

    # Уже готовый текст (клиент прислал .txt как текст).
    if kind == "text" and attachment.get("text"):
        return {"name": name, "text": _clip(str(attachment["text"])), "type": "text"}

    raw = _decode(str(attachment.get("data") or ""))
    if not raw or len(raw) > MAX_BYTES:
        return None

    # PDF
    if raw.startswith(PDF_MAGIC):
        try:
            text = _pdf_text(raw)
        except PdfBusy:
            if raise_pdf_busy:
                raise
            return None
        return {"name": name, "text": text, "type": "pdf"} if text else None

    # DOCX (zip с word/)
    if raw.startswith(ZIP_MAGIC):
        text = _docx_text(raw)
        return {"name": name, "text": text, "type": "docx"} if text else None

    # Изображение → OCR
    if _looks_like_image(raw):          # по содержимому, а не по заявленному типу
        text = _ocr_text(raw)
        return {"name": name, "text": text, "type": "image"}

    # Обычный текст
    if "text/plain" in mime or name.lower().endswith(".txt"):
        try:
            return {"name": name, "text": _clip(raw.decode("utf-8", "ignore")), "type": "text"}
        except Exception:
            return None

    return None  # неподдержанный тип — отклоняем


if __name__ == "__main__" and sys.argv[1:] == ["--pdf-worker"]:
    import resource

    resource.setrlimit(resource.RLIMIT_CPU, (5, 5))
    if sys.platform.startswith("linux"):
        memory = 256 * 1024 * 1024
        resource.setrlimit(resource.RLIMIT_AS, (memory, memory))
    try:
        raw = sys.stdin.buffer.read(MAX_BYTES + 1)
        if len(raw) > MAX_BYTES or not raw.startswith(b"%PDF-"):
            raise SystemExit(1)
        sys.stdout.buffer.write(_pdf_worker(raw).encode("utf-8"))
    except Exception:
        raise SystemExit(1) from None
