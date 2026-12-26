"""Short-lived receipts for replaying a completed mini-app link by the same identity."""

import hashlib
import time


def _key(code):
    return hashlib.sha256(code.strip().upper().encode()).hexdigest()


def prepare(connection):
    connection.execute("""CREATE TABLE IF NOT EXISTS mini_link_receipts (
        platform TEXT NOT NULL, digest TEXT NOT NULL, social_id INTEGER NOT NULL,
        device_id TEXT NOT NULL, expires REAL NOT NULL, PRIMARY KEY(platform, digest)
    )""")
    connection.execute("DELETE FROM mini_link_receipts WHERE expires <= ?", (time.time(),))


def find(connection, platform, code, user_id):
    row = connection.execute(
        "SELECT device_id FROM mini_link_receipts WHERE platform=? AND digest=? AND social_id=? AND expires>?",
        (platform, _key(code), user_id, time.time()),
    ).fetchone()
    return row[0] if row else None


def save(connection, platform, code, user_id, device_id):
    connection.execute("INSERT OR REPLACE INTO mini_link_receipts VALUES (?, ?, ?, ?, ?)",
                       (platform, _key(code), user_id, device_id, time.time() + 600))
