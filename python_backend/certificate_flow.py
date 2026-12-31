"""Общие статусы справок и журнал отправки заявок СибГУТИ и НГМУ."""
from collections import Counter
from contextlib import closing
import hashlib
import json
import re
import time
from uuid import uuid4

import field_crypto
import sqlite_db


def stage(status: str) -> str:
    text = (status or "").casefold().replace("ё", "е")
    if any(word in text for word in ("отклон", "отказ", "отмен", "аннулир")):
        return "rejected"
    if re.search(r"\bне\s+(?:готов|выдан|получен|подписан|исполнен|выполнен)", text):
        return "processing"
    if any(word in text for word in ("выдан", "получен", "вручен", "закрыт")):
        return "issued"
    if re.search(r"\b(?:готов|подписан|исполнен|выполнен)[аоы]?\b", text):
        return "ready"
    if any(word in text for word in ("работ", "обработ", "рассмотр", "готовит", "подготов", "оформл", "подпис", "исполнени")):
        return "processing"
    return "submitted"


def _normalized(value: str) -> str:
    return " ".join(value.casefold().replace("ё", "е").split())


def matching(orders: list[dict], kind: str, amount: int):
    for item in orders:
        if (_normalized(item.get("type") or "") == _normalized(kind)
                and str(item.get("amount") or "1").strip() == str(amount)):
            identity = "id:" + str(item["task_id"]) if item.get("task_id") else "date:" + str(item.get("created") or "")
            yield hashlib.sha256(identity.encode()).hexdigest(), item


def baseline(orders: list[dict], kind: str, amount: int) -> dict[str, int]:
    return dict(Counter(key for key, _ in matching(orders, kind, amount)))


def new_order(previous: dict[str, int], orders: list[dict], kind: str, amount: int):
    seen = Counter()
    rejected = None
    for key, item in matching(orders, kind, amount):
        seen[key] += 1
        if seen[key] <= previous.get(key, 0):
            continue
        if stage(item.get("status", "")) != "rejected":
            return item
        rejected = item
    return rejected


class OrderBusy(Exception):
    """У этой справки уже есть свежая попытка заказа."""


class OrderJournal:
    """SQLite координирует процессы, использующие одну базу Timora."""

    def __init__(self, path: str, login: str, institution: str = "ngmu"):
        self.path = path
        self.institution = institution
        self.account = field_crypto.blind(login, f"{institution}-certificate-order")

    def history(self, orders):
        if self.institution != "sibsutis":
            return orders
        # У СибГУТИ task_id пропадает вместе с кнопкой отмены.
        return [dict(item, task_id=None) for item in orders if str(item.get("amount") or "").strip()]

    def _connect(self):
        db = sqlite_db.connect(self.path, timeout=5, row=False)
        try:
            db.execute("CREATE TABLE IF NOT EXISTS ngmu_order_attempts ("
                       "account TEXT, kind TEXT, token TEXT, amount INTEGER, state TEXT, "
                       "expires REAL, baseline TEXT, PRIMARY KEY(account, kind))")
        except BaseException:
            db.close()
            raise
        return db

    def reserve(self, kind: str, amount: int) -> str:
        now = time.time()
        token = uuid4().hex
        with closing(self._connect()) as db, db:
            db.execute("DELETE FROM ngmu_order_attempts WHERE expires<=?", (now,))
            created = db.execute("INSERT OR IGNORE INTO ngmu_order_attempts VALUES(?,?,?,?,?,?,?)",
                                 (self.account, kind, token, amount, "preparing", now + 120, "{}")).rowcount
            if not created:
                raise OrderBusy()
        return token

    def sending(self, token: str, previous: dict[str, int]) -> None:
        now = time.time()
        with closing(self._connect()) as db, db:
            changed = db.execute("UPDATE ngmu_order_attempts SET state='sending', expires=?, baseline=? "
                                 "WHERE account=? AND token=? AND state='preparing' AND expires>?",
                                 (now + 900, json.dumps(previous), self.account, token, now)).rowcount
            if not changed:
                raise OrderBusy()

    def complete(self, token: str, state: str) -> None:
        with closing(self._connect()) as db, db:
            if state == "confirmed":
                db.execute("UPDATE ngmu_order_attempts SET state='confirmed', expires=?, baseline='{}' "
                           "WHERE account=? AND token=? AND state='sending'",
                           (time.time() + 180, self.account, token))
            else:
                db.execute("DELETE FROM ngmu_order_attempts WHERE account=? AND token=? "
                           "AND (state='preparing' OR (?='rejected' AND state='sending'))",
                           (self.account, token, state))

    def reconcile(self, orders: list[dict]) -> None:
        with closing(self._connect()) as db:
            attempts = db.execute("SELECT kind, amount, token, baseline FROM ngmu_order_attempts "
                                  "WHERE account=? AND state='sending' AND expires>?",
                                  (self.account, time.time())).fetchall()
        for kind, amount, token, saved in attempts:
            found = new_order(json.loads(saved), self.history(orders), kind, amount)
            if found:
                self.complete(token, "rejected" if stage(found.get("status", "")) == "rejected" else "confirmed")
