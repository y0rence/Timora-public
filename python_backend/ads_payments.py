"""Two-stage YooKassa checkout. Only verified provider responses change payment state."""

from __future__ import annotations

import re
import time
from urllib.parse import urlsplit

from ads_orders import OrderError, rubles

PROVIDER_ID = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")


class PaymentError(RuntimeError):
    pass


def https_url(value):
    parts = urlsplit(value)
    return parts.scheme == "https" and bool(parts.hostname) and parts.username is None and "\\" not in value


class YooKassa:
    def __init__(self, client, shop_id, secret, return_url):
        if not shop_id or not secret or not https_url(return_url):
            raise ValueError("YooKassa configuration is incomplete")
        self.client = client
        self.auth = (shop_id, secret)
        self.return_url = return_url

    async def request(self, method, path, *, key=None, body=None, params=None):
        response = await self.client.request(
            method, "https://api.yookassa.ru/v3/" + path, auth=self.auth,
            headers={"Idempotence-Key": key} if key else None, json=body, params=params,
            timeout=15, follow_redirects=False,
        )
        if not response.is_success:
            raise PaymentError(f"YooKassa HTTP {response.status_code}")
        return response.json()

    @staticmethod
    def verify_payment(payment, order):
        payment_id = payment.get("id", "")
        if not PROVIDER_ID.fullmatch(payment_id) or (order["payment_id"] and payment_id != order["payment_id"]):
            raise PaymentError("Payment identifier mismatch")
        if payment.get("metadata", {}).get("timora_ads_order") != order["id"]:
            raise PaymentError("Payment order mismatch")
        if payment.get("amount") != {"value": rubles(order["total"]), "currency": "RUB"}:
            raise PaymentError("Payment amount mismatch")
        if payment.get("status") == "succeeded" and payment.get("paid") is not True:
            raise PaymentError("Payment is not confirmed")

    async def checkout(self, orders, order):
        if order["payment_id"]:
            return order
        if order["state"] != "checkout" or order["hold_until"] <= time.time():
            raise OrderError("Бронь истекла. Создайте новый заказ.")
        payment = await self.request("POST", "payments", key=order["id"] + "-create", body={
            "amount": {"value": rubles(order["total"]), "currency": "RUB"},
            "capture": False,
            "confirmation": {"type": "redirect", "return_url": self.return_url},
            "description": f"Timora Ads · {order['quantity']} слот(а) · {order['days']} дн. · {order['id']}",
            "metadata": {"timora_ads_order": order["id"]},
        })
        self.verify_payment(payment, order)
        url = (payment.get("confirmation") or {}).get("confirmation_url")
        if url and not https_url(url):
            raise PaymentError("Invalid checkout address")
        return orders.payment_created(order["id"], payment["id"], url)

    async def refresh(self, orders, order):
        if order["state"] == "refunding":
            return await self.refund(orders, order)
        if not order["payment_id"]:
            if order["state"] != "checkout" or order["hold_until"] <= time.time():
                return
            order = await self.checkout(orders, order)
        order_id, payment_id = order["id"], order["payment_id"]
        if not PROVIDER_ID.fullmatch(payment_id):
            raise PaymentError("Invalid saved payment identifier")
        path = f"payments/{payment_id}"
        payment = await self.request("GET", path)
        self.verify_payment(payment, order)
        if payment["status"] == "waiting_for_capture":
            if orders.start_capture(order_id):
                payment = await self.request("POST", path + "/capture", key=order_id + "-capture", body={})
            elif orders.get(order_id)["state"] in ("expired", "checkout"):
                payment = await self.request("POST", path + "/cancel", key=order_id + "-cancel", body={})
            else:
                return
            self.verify_payment(payment, order)
        if payment["status"] == "succeeded":
            orders.payment_succeeded(order_id)
        elif payment["status"] == "canceled":
            orders.payment_canceled(order_id)

    async def refresh_topup(self, wallet, topup, *, create=False):
        if topup["state"] != "pending":
            return topup
        identifier = topup["id"]
        payment_id = topup["payment_id"]
        if payment_id:
            if not PROVIDER_ID.fullmatch(payment_id):
                raise PaymentError("Invalid wallet payment identifier")
            payment = await self.request("GET", "payments/" + payment_id)
        elif create:
            payment = await self.request("POST", "payments", key=identifier + "-wallet", body={
                "amount": {"value": rubles(topup["total"]), "currency": "RUB"},
                "capture": True,
                "confirmation": {"type": "redirect", "return_url": self.return_url},
                "description": "Пополнение рекламного баланса Timora Ads · " + identifier,
                "metadata": {"timora_ads_order": identifier},
            })
        else:
            return topup
        self.verify_payment(payment, topup)
        if not payment_id:
            url = (payment.get("confirmation") or {}).get("confirmation_url")
            if url and not https_url(url):
                raise PaymentError("Invalid wallet checkout address")
            topup = wallet.attach(identifier, payment["id"], url)
        wallet.finish(identifier, payment["id"], payment["status"])
        return wallet.get(identifier, topup["owner"])

    async def refund(self, orders, order):
        order_id, payment_id, refund_id = order["id"], order["payment_id"], order["refund_id"]
        if not payment_id or not PROVIDER_ID.fullmatch(payment_id) or (refund_id and not PROVIDER_ID.fullmatch(refund_id)):
            raise PaymentError("Invalid saved refund reference")
        amount = {"value": rubles(order["total"]), "currency": "RUB"}
        if refund_id:
            refund = await self.request("GET", f"refunds/{refund_id}")
        else:
            listed = await self.request("GET", "refunds", params={"payment_id": payment_id, "limit": 10})
            refund = next((row for row in listed.get("items", []) if row.get("amount") == amount), None)
            if refund is None:
                refund = await self.request("POST", "refunds", key=order_id + "-refund",
                                            body={"payment_id": payment_id, "amount": amount})
        if (refund.get("payment_id") != payment_id or refund.get("amount") != amount
                or not PROVIDER_ID.fullmatch(refund.get("id", ""))):
            raise PaymentError("Refund does not match the order")
        orders.refund_status(order_id, refund["id"], refund.get("status"))
