"""The loopback HTTP/1.1 server the bench of hyper measures both sides against (see bench/workloads.lua).

    python3 -u server.py        # prints its port on the first line, then serves on 127.0.0.1

One process, one event loop, keep-alive: what a client does with a connection (reuse it, or open a new one for each
request) is its own. Only Python's standard library, and only the loopback address.
"""

import asyncio
import os

UNIT = b"hyper-bench-0123456789abcdef\n"  # bench/workloads.lua's `unit`
IDLE_SECONDS = 60


def body(n):
    return (UNIT * (n // len(UNIT) + 1))[:n]


def reply(status, reason, payload, extra=b""):
    head = b"HTTP/1.1 %d %s\r\ncontent-type: application/octet-stream\r\ncontent-length: %d\r\n%s\r\n"
    return head % (status, reason, len(payload), extra) + payload


async def handle(reader, writer):
    try:
        while True:
            head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), IDLE_SECONDS)
            lines = head.decode("latin-1").split("\r\n")
            method, path, _ = lines[0].split(" ", 2)
            headers = {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in lines[1:] if line)}
            payload = await reader.readexactly(int(headers.get("content-length", "0")))
            idle.cancel()
            arm()
            if path.startswith("/body/"):
                answer = reply(200, b"OK", body(int(path[6:])))
            elif path.startswith("/redirect/"):
                answer = reply(302, b"Found", b"moved", b"location: /body/%s\r\n" % path[10:].encode())
            elif path == "/echo" and method == "POST":
                answer = reply(200, b"OK", payload)
            elif path == "/quit":
                writer.write(reply(200, b"OK", b"bye", b"connection: close\r\n"))
                await writer.drain()
                os._exit(0)
            else:
                answer = reply(404, b"Not Found", b"not found")
            writer.write(answer)
            await writer.drain()
            if headers.get("connection", "").lower() == "close":
                break
    except (asyncio.IncompleteReadError, asyncio.TimeoutError, ConnectionError):
        pass
    finally:
        writer.close()


def arm():
    global idle
    idle = asyncio.get_running_loop().call_later(IDLE_SECONDS, os._exit, 0)


async def main():
    server = await asyncio.start_server(handle, "127.0.0.1", 0)
    print(server.sockets[0].getsockname()[1], flush=True)
    arm()
    async with server:
        await server.serve_forever()


asyncio.run(main())
