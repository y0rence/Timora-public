"""Bound request bodies and rate-limit state before parsing untrusted API input."""

import asyncio
import os
import time
from collections import deque

from starlette.responses import JSONResponse


def rate_allowed(buckets, key, limit, window, max_keys=10_000):
    now = time.monotonic()
    queue = buckets.pop(key, deque())
    cutoff = now - window
    while queue and queue[0] <= cutoff:
        queue.popleft()
    buckets[key] = queue
    while len(buckets) > max_keys:
        buckets.popitem(last=False)
    if len(queue) >= limit:
        return False
    queue.append(now)
    return True


SMALL_BODY_BYTES = 64 * 1024
# Пути с большим телом запроса и предел для каждого; остальным хватает 64 КБ.
LARGE_BODY_BYTES = {
    "/api/app/study-practice/quiz": 8 * 1024 * 1024 + 128 * 1024,
    "/api/app/study-practice/publish": 640 * 1024,
    "/api/app/textbooks/upload": 32 * 1024 * 1024 + 2048,
    "/api/mini/study-practice/quiz": 8 * 1024 * 1024 + 128 * 1024,
    "/api/mini/study-practice/publish": 640 * 1024,
    "/api/mini/textbooks/upload": 32 * 1024 * 1024 + 32 * 1024,
    "/api/ai/chat": 12 * 1024 * 1024,                  # вложения к вопросу (приложение Android)
    "/api/ai/stream": 12 * 1024 * 1024,
    "/api/app/sync/avatar/upload": 3 * 1024 * 1024,    # фото профиля: до 2 МБ, в base64
    "/api/mini/att/roster/preview": 4 * 1024 * 1024,   # список группы файлом: до 3 МБ в base64
    "/api/app/att/roster/preview": 4 * 1024 * 1024,
}


MAX_JSON_DEPTH = 32
MAX_JSON_ITEMS = 10_000


def json_too_complex(body: bytes, max_depth: int = MAX_JSON_DEPTH, max_items: int = MAX_JSON_ITEMS) -> bool:
    """Глубокая вложенность («[[[[…») роняет разбор рекурсией, а десятки тысяч мелких элементов
    в 64 КБ — нагрузка на проверку моделей. Считаем скобки и запятые вне строк, не разбирая JSON."""
    depth = items = 0
    in_string = escaped = False
    for byte in body:
        if in_string:
            if escaped:
                escaped = False
            elif byte == 0x5C:          # \
                escaped = True
            elif byte == 0x22:          # "
                in_string = False
            continue
        if byte == 0x22:
            in_string = True
        elif byte in (0x5B, 0x7B):      # [ {
            depth += 1
            if depth > max_depth:
                return True
        elif byte in (0x5D, 0x7D):      # ] }
            depth -= 1
        elif byte == 0x2C:              # ,
            items += 1
            if items > max_items:
                return True
    return False


class RequestSizeLimitMiddleware:
    """Допуск запросов до чтения тела: не больше max_in_flight одновременно, загрузок — max_large_in_flight.

    Очередь (Kimi QA 28.10, TQA-001): на утреннем всплеске запрос сверх 64 слотов раньше сразу получал 503,
    хотя обработка занимает миллисекунды — на L4 это было 4 % ответов. Теперь обычный запрос ждёт свободный
    слот до queue_wait секунд в очереди не длиннее max_waiting; тело в очереди не читается, так что память
    не растёт. Слот передаётся ожидающему по порядку. Крупные загрузки по-прежнему не ждут: им — сразу 503.
    Число слотов не увеличено: без профилирования продакшена это лишь перенесло бы нагрузку на базу.
    """

    def __init__(self, app, max_in_flight=64, max_large_in_flight=4, queue_wait=None, max_waiting=None):
        self.app = app
        self.max_in_flight = max_in_flight
        self.max_large_in_flight = max_large_in_flight
        self.queue_wait = float(os.environ.get("ADMISSION_QUEUE_WAIT", "2")) if queue_wait is None else queue_wait
        self.max_waiting = int(os.environ.get("ADMISSION_MAX_WAITING", "256")) if max_waiting is None else max_waiting
        self.in_flight = 0
        self.large_in_flight = 0
        self._waiters: deque = deque()

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        path = scope.get("path", "").rstrip("/")
        if path == "/health" or path == "/app" or path.startswith("/app/"):
            return await self.app(scope, receive, send)
        max_bytes = LARGE_BODY_BYTES.get(path, SMALL_BODY_BYTES)
        large = path in LARGE_BODY_BYTES
        # Admission happens before receive(): even chunked/slow uploads cannot
        # allocate an unbounded number of 12 MB buffers. The wait queue is bounded.
        # Separate upload slots leave capacity for schedules on shared campus NAT.
        if large and self.large_in_flight >= self.max_large_in_flight:
            return await self._busy(scope, receive, send)
        if self.in_flight < self.max_in_flight and not self._waiters:
            self.in_flight += 1
        elif large or not await self._wait_for_slot():
            return await self._busy(scope, receive, send)
        self.large_in_flight += int(large)
        try:
            if scope.get("method") not in ("POST", "PUT", "PATCH"):
                return await self.app(scope, receive, send)
            return await self._buffered_request(scope, receive, send, max_bytes)
        finally:
            self.large_in_flight -= int(large)
            self._release_slot()

    @staticmethod
    async def _busy(scope, receive, send):
        return await JSONResponse(
            {"detail": "Сервер занят. Попробуйте ещё раз через несколько секунд."},
            status_code=503, headers={"Retry-After": "2"},
        )(scope, receive, send)

    async def _wait_for_slot(self) -> bool:
        """Ждём, пока освободившийся слот передадут нам (in_flight при передаче не меняется)."""
        if self.queue_wait <= 0 or len(self._waiters) >= self.max_waiting:
            return False
        waiter = asyncio.get_running_loop().create_future()
        self._waiters.append(waiter)
        try:
            await asyncio.wait_for(asyncio.shield(waiter), self.queue_wait)
            return True
        except TimeoutError:
            if waiter.done() and not waiter.cancelled():
                return True                          # слот передали в последний момент
            waiter.cancel()
            return False
        except asyncio.CancelledError:
            if waiter.done() and not waiter.cancelled():
                self._release_slot()                 # слот уже наш — отдаём следующему
            else:
                waiter.cancel()
            raise
        finally:
            try:
                self._waiters.remove(waiter)
            except ValueError:
                pass

    def _release_slot(self) -> None:
        while self._waiters:
            waiter = self._waiters.popleft()
            if not waiter.done():
                waiter.set_result(None)              # слот переходит ожидающему
                return
        self.in_flight -= 1

    async def _buffered_request(self, scope, receive, send, max_bytes):
        headers = dict(scope.get("headers", []))
        try:
            length = int(headers.get(b"content-length", b"0"))
        except ValueError:
            return await JSONResponse({"detail": "invalid content length"}, status_code=400)(scope, receive, send)
        if length < 0 or length > max_bytes:
            return await JSONResponse({"detail": "request body is too large"}, status_code=413)(scope, receive, send)
        buffer, size = bytearray(), 0
        try:
            async with asyncio.timeout(15):
                while True:
                    message = await receive()
                    if message["type"] == "http.disconnect":
                        return
                    body = message.get("body", b"")
                    size += len(body)
                    if size > max_bytes:
                        return await JSONResponse({"detail": "request body is too large"}, status_code=413)(scope, receive, send)
                    buffer.extend(body)
                    if not message.get("more_body", False):
                        break
        except TimeoutError:
            return await JSONResponse({"detail": "request body timeout"}, status_code=408)(scope, receive, send)
        # Большие тела (вложения ИИ, фото, файлы) — это base64-строки за входом; сканируем обычные запросы.
        if len(buffer) <= SMALL_BODY_BYTES and json_too_complex(buffer):
            return await JSONResponse({"detail": "request is too complex"}, status_code=400)(scope, receive, send)
        delivered = False

        async def buffered_receive():
            nonlocal delivered
            if not delivered:
                delivered = True
                body = bytes(buffer)
                buffer.clear()
                return {"type": "http.request", "body": body, "more_body": False}
            return await receive()

        return await self.app(scope, buffered_receive, send)
