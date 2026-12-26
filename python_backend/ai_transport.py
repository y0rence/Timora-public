"""HTTPS transport for user supplied AI endpoints; resolve once, connect by IP."""

import asyncio
import ipaddress
import socket

import httpx


def public_address(value: str) -> bool:
    try:
        address = ipaddress.ip_address(value)
    except ValueError:
        return False
    if not address.is_global or address.is_multicast:
        return False
    if isinstance(address, ipaddress.IPv6Address):
        # Embedded IPv4/transition networks must not provide a route to local IPv4.
        if address.ipv4_mapped:
            return public_address(str(address.ipv4_mapped))
        if address.sixtofour or address.teredo or address in ipaddress.ip_network("64:ff9b::/96"):
            return False
    return True


async def public_addresses(host: str, port: int) -> list[str]:
    # The asyncio resolver runs blocking DNS outside the request event loop.
    # Crucially, only numeric addresses from this result reach the transport.
    try:
        async with asyncio.timeout(5):
            infos = await asyncio.get_running_loop().getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except (OSError, TimeoutError):
        raise httpx.ConnectError("AI endpoint DNS unavailable") from None
    addresses = list(dict.fromkeys(info[4][0] for info in infos))
    if not addresses or not all(public_address(address) for address in addresses):
        raise httpx.ConnectError("AI endpoint must resolve to public addresses")
    return addresses


class PublicAPITransport(httpx.AsyncBaseTransport):
    def __init__(self, transport=None):
        self.transport = transport if transport is not None else httpx.AsyncHTTPTransport(
            trust_env=False, limits=httpx.Limits(max_keepalive_connections=0),
        )

    async def handle_async_request(self, request):
        url = request.url
        if url.scheme != "https" or not url.host or url.username or url.password:
            raise httpx.ConnectError("AI endpoint must be a public HTTPS URL")
        addresses = await public_addresses(url.host, url.port or 443)
        error = None
        for address in addresses:
            # Host and TLS SNI/certificate verification retain the original name.
            # No hostname is resolved again by HTTPX, nor by an environment proxy.
            pinned = httpx.Request(
                request.method, url.copy_with(host=address), headers=request.headers,
                stream=request.stream,
                extensions={**request.extensions, "sni_hostname": url.raw_host.decode("ascii")},
            )
            try:
                return await self.transport.handle_async_request(pinned)
            except (httpx.ConnectError, httpx.ConnectTimeout) as exc:
                error = exc  # Connect failed before sending the request body.
        raise httpx.ConnectError("AI endpoint connection failed") from error

    async def aclose(self):
        await self.transport.aclose()
