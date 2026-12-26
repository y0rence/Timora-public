"""Accounting for Timora Ads prepaid advertising credits, in kopecks."""

import secrets
import time
from contextlib import closing

import sqlite_db

TOPUP_AMOUNTS = (50_000, 100_000, 250_000, 500_000)


def configure(db):
    db.execute("""CREATE TABLE IF NOT EXISTS ads_wallet(
        owner INTEGER NOT NULL, kind TEXT NOT NULL, ref TEXT NOT NULL, amount INTEGER NOT NULL,
        created_at REAL NOT NULL, PRIMARY KEY(kind,ref)
    )""")
    db.execute("CREATE INDEX IF NOT EXISTS ads_wallet_owner ON ads_wallet(owner,created_at)")
    db.execute("""CREATE TABLE IF NOT EXISTS ads_topups (
        id TEXT PRIMARY KEY, owner INTEGER NOT NULL, total INTEGER NOT NULL, created_at REAL NOT NULL,
        state TEXT NOT NULL DEFAULT 'pending', payment_id TEXT UNIQUE, payment_url TEXT
    )""")


def balance(db, owner):
    return db.execute("SELECT COALESCE(SUM(amount),0) FROM ads_wallet WHERE owner=?", (owner,)).fetchone()[0]


def entry(db, owner, kind, ref, amount, now):
    if amount:
        db.execute("INSERT INTO ads_wallet(owner,kind,ref,amount,created_at) VALUES(?,?,?,?,?)",
                   (owner, kind, ref, amount, now))


def topup(db, identifier, owner=None):
    row = db.execute("SELECT * FROM ads_topups WHERE id=?", (identifier,)).fetchone()
    if row is None or owner is not None and row["owner"] != owner:
        return None
    return dict(row)


class Wallet:
    def __init__(self, orders):
        self.orders = orders

    def summary(self, owner):
        with closing(sqlite_db.connect(self.orders.db_path)) as db:
            rows = db.execute("SELECT kind,amount,created_at FROM ads_wallet WHERE owner=? ORDER BY created_at DESC LIMIT 8",
                              (owner,)).fetchall()
            pending = db.execute("SELECT * FROM ads_topups WHERE owner=? AND state='pending' "
                                 "ORDER BY created_at DESC LIMIT 1", (owner,)).fetchone()
            return balance(db, owner), [dict(row) for row in rows], dict(pending) if pending else None

    def start(self, owner, amount):
        if amount not in TOPUP_AMOUNTS:
            raise ValueError("Выберите сумму пополнения.")
        now = time.time()
        with self.orders.transaction() as db:
            existing = db.execute("SELECT * FROM ads_topups WHERE owner=? AND state='pending' ORDER BY created_at DESC LIMIT 1",
                                  (owner,)).fetchone()
            if existing is not None:
                return dict(existing)
            identifier = secrets.token_hex(10)
            db.execute("INSERT INTO ads_topups(id,owner,total,created_at) VALUES(?,?,?,?)", (identifier, owner, amount, now))
            return topup(db, identifier, owner)

    def get(self, identifier, owner):
        with closing(sqlite_db.connect(self.orders.db_path)) as db:
            return topup(db, identifier, owner)

    def attach(self, identifier, payment_id, payment_url):
        with self.orders.transaction() as db:
            row = topup(db, identifier)
            if row and row["state"] == "pending" and row["payment_id"] is None:
                db.execute("UPDATE ads_topups SET payment_id=?,payment_url=? WHERE id=?",
                           (payment_id, payment_url, identifier))
            result = topup(db, identifier)
            if not result or result["payment_id"] != payment_id:
                raise ValueError("Платёж не соответствует пополнению.")
            return result

    def finish(self, identifier, payment_id, status):
        with self.orders.transaction() as db:
            row = topup(db, identifier)
            if not row or row["payment_id"] != payment_id or row["state"] != "pending":
                return
            if status == "succeeded":
                entry(db, row["owner"], "topup", identifier, row["total"], time.time())
                db.execute("UPDATE ads_topups SET state='paid',payment_url=NULL WHERE id=?", (identifier,))
            elif status == "canceled":
                db.execute("UPDATE ads_topups SET state='canceled',payment_url=NULL WHERE id=?", (identifier,))

    def pending(self):
        with self.orders.transaction() as db:
            # Without a provider link the customer cannot have paid. Never guess the state of a known payment.
            db.execute("UPDATE ads_topups SET state='canceled' WHERE state='pending' AND payment_id IS NULL AND created_at<?",
                       (time.time() - 1800,))
            return [dict(row) for row in db.execute("SELECT * FROM ads_topups WHERE state='pending'")]
