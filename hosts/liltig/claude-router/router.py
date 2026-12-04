#!/usr/bin/env python3
"""Model-name router for Claude Code.

Point ANTHROPIC_BASE_URL at this proxy. Requests whose JSON body has a "model"
starting with one of the --local-prefix values go to the local backend;
everything else (including unparsable bodies and body-less requests) goes to
Anthropic. Bodies and responses are forwarded as raw bytes, so SSE streaming
and compression pass through untouched. Standard library only.
"""
import argparse
import http.client
import itertools
import json
import re
import select
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

# RFC 7230 hop-by-hop headers, never forwarded in either direction.
HOP_BY_HOP = {
    "connection", "keep-alive", "proxy-authenticate", "proxy-authorization",
    "te", "trailer", "transfer-encoding", "upgrade", "proxy-connection",
}
CHUNK = 16 * 1024
MAX_BODY = 256 * 1024 * 1024
# Per-request id for the outcome log; next() on itertools.count is atomic.
REQ_IDS = itertools.count(1)

# In auto mode Claude Code asks the Anthropic API to review tool calls: the request carries
# a top-level `safeguards` field and the stream's message_delta answers in
# `safeguard_results`. The local backend runs no review. A reply without an answer makes
# Claude Code conclude that the whole session has none, so it stops asking and the actions
# of the Claude model need approval too, for as long as that process lives. So the router
# adds a per-call "skipped" answer to every local reply: no server review for this call, and
# the session keeps its review for the calls the API did see.
SSE_EVENT_END = re.compile(rb"\r?\n\r?\n")
NOT_REVIEWED = {"type": "skipped"}
# Bytes held back while waiting for the end of an SSE event; a larger event is not the stream
# this class expects, so it is relayed untouched from then on.
MAX_EVENT = 1024 * 1024


class SkippedReview:
    """Rewrites a local SSE stream so its message_delta carries safeguard_results with
    "skipped" for every tool_use block of the reply. Whole events are held back, one at a
    time, so the stream stays incremental. A reply that already has an answer, an event that
    does not parse, and a stream without event boundaries pass unchanged."""

    def __init__(self):
        self.buf = b""
        self.tool_ids = []
        self.active = True

    def feed(self, chunk):
        if not self.active:
            return chunk
        self.buf += chunk
        out = []
        while (m := SSE_EVENT_END.search(self.buf)) is not None:
            out.append(self.event(self.buf[:m.end()]))
            self.buf = self.buf[m.end():]
        if len(self.buf) > MAX_EVENT:
            self.active = False
            out.append(self.buf)
            self.buf = b""
        return b"".join(out)

    def finish(self):
        rest, self.buf = self.buf, b""
        return rest

    def event(self, raw):
        parts = raw.split(b"\n")
        i = next((n for n, line in enumerate(parts) if line.startswith(b"data:")), None)
        if i is None:
            return raw
        cr = b"\r" if parts[i].endswith(b"\r") else b""
        try:
            data = json.loads(parts[i][5:])
        except ValueError:
            return raw
        if not isinstance(data, dict):
            return raw
        block = data.get("content_block")
        if (data.get("type") == "content_block_start" and isinstance(block, dict)
                and block.get("type") == "tool_use" and isinstance(block.get("id"), str)):
            self.tool_ids.append(block["id"])
            return raw
        delta = data.get("delta")
        if data.get("type") != "message_delta" or not isinstance(delta, dict) \
                or "safeguard_results" in delta:
            return raw
        delta["safeguard_results"] = [{
            "type": "dangerous_tool_use",
            "status": {"type": "available",
                       "tool_uses": {t: NOT_REVIEWED for t in self.tool_ids}}}]
        parts[i] = b"data: " + json.dumps(data, separators=(",", ":")).encode() + cr
        return b"\n".join(parts)


class Backend:
    def __init__(self, url):
        u = urlsplit(url)
        self.url = url.rstrip("/")
        self.tls = u.scheme == "https"
        self.host = u.hostname
        self.port = u.port or (443 if self.tls else 80)
        self.host_header = u.netloc
        self.prefix = u.path.rstrip("/")

    def connect(self, timeout):
        cls = http.client.HTTPSConnection if self.tls else http.client.HTTPConnection
        return cls(self.host, self.port, timeout=timeout)


class Handler(BaseHTTPRequestHandler):
    # Close after every request: no keep-alive state to get wrong, and a
    # close-delimited body is valid for streaming responses of unknown length.
    protocol_version = "HTTP/1.0"
    server_version = "claude-router/1.0"

    def log_message(self, fmt, *args):
        pass  # replaced by explicit route logging

    # -- request body ------------------------------------------------------
    def read_body(self):
        te = self.headers.get("Transfer-Encoding", "").lower()
        if "chunked" in te:
            buf = bytearray()
            while True:
                line = self.rfile.readline(1024).split(b";")[0].strip()
                size = int(line or b"0", 16)
                if size == 0:
                    while self.rfile.readline(1024) not in (b"\r\n", b"\n", b""):
                        pass  # trailers
                    return bytes(buf)
                buf += self.rfile.read(size)
                self.rfile.readline(8)  # CRLF after chunk
                if len(buf) > MAX_BODY:
                    raise ValueError("body too large")
        length = int(self.headers.get("Content-Length") or 0)
        if length < 0:
            raise ValueError("negative Content-Length")
        if length > MAX_BODY:
            raise ValueError("body too large")
        return self.rfile.read(length) if length else b""

    # -- routing -----------------------------------------------------------
    def pick(self, body):
        cfg = self.server.cfg
        model = None
        if body:
            try:
                data = json.loads(body)
                if isinstance(data, dict) and isinstance(data.get("model"), str):
                    model = data["model"]
            except (ValueError, UnicodeDecodeError):
                pass  # unparsable -> default backend
        local = model is not None and model.startswith(tuple(cfg.local_prefix))
        return (cfg.local if local else cfg.default), model

    # -- local-only request fixups ----------------------------------------
    @staticmethod
    def adapt_local(body):
        """Claude Code puts role="system" messages inside `messages`, which the
        Anthropic API accepts but many chat templates (Qwen's included) reject
        unless the system message comes first. Leading ones are hoisted into the
        top-level `system` field. Later ones become role="user" where they stand:
        hoisting them would grow `system` mid-conversation and shift every token
        after it, so halogen re-prefilled the whole history on each new one.
        The `safeguards` field is dropped too, because halogen cannot act on it, see
        SkippedReview. Returns (body, number hoisted, number converted, whether
        `safeguards` was there); the body is untouched when there is nothing to change."""
        try:
            data = json.loads(body)
            msgs = data["messages"]
            is_sys = [isinstance(m, dict) and m.get("role") == "system" for m in msgs]
        except (ValueError, KeyError, TypeError):
            return body, 0, 0, False
        review = data.pop("safeguards", None) is not None
        lead = 0
        while lead < len(msgs) and is_sys[lead]:
            lead += 1
        # An empty system entry (Claude Code's per-turn effort marker) says nothing, and an empty user message would be rejected.
        later = [(m, s) for m, s in zip(msgs[lead:], is_sys[lead:]) if not (s and not m.get("content"))]
        converted = sum(s for _, s in later)
        if not lead and len(later) == len(msgs) - lead and not converted and not review:
            return body, 0, 0, False
        blocks = []
        for m in msgs[:lead]:
            c = m.get("content")
            if isinstance(c, str):
                blocks.append({"type": "text", "text": c})
            elif isinstance(c, list):
                blocks.extend(c)
        if lead:
            sysf = data.get("system")
            if isinstance(sysf, str):
                sysf = [{"type": "text", "text": sysf}]
            data["system"] = (sysf or []) + blocks
        data["messages"] = [dict(m, role="user") if s else m for m, s in later]
        return json.dumps(data).encode(), lead, converted, review

    # -- proxying ----------------------------------------------------------
    def proxy(self):
        try:
            body = self.read_body()
        except (ValueError, OSError) as e:
            return self.fail(400, f"bad request body: {e}")

        req_id = next(REQ_IDS)
        t_start = time.monotonic()  # outcome timings start when the body is read
        backend, model = self.pick(body)
        kind = "LOCAL" if backend is self.server.cfg.local else "DEFAULT"
        sys.stderr.write(f"{self.command} {self.path} model={model!r} -> "
                         f"{kind} {backend.url} id={req_id}\n")

        review = False
        if kind == "LOCAL":
            body, hoisted, converted, review = self.adapt_local(body)
            if hoisted:
                sys.stderr.write(f"hoisted {hoisted} system message(s) into `system`\n")
            if converted:
                sys.stderr.write(f"converted {converted} system message(s) to user in place\n")
            if review:
                sys.stderr.write("dropped `safeguards`; the reply marks its tool calls not reviewed\n")

        headers = {}
        for k, v in self.headers.items():
            lk = k.lower()
            if lk in HOP_BY_HOP or lk in ("host", "content-length"):
                continue
            headers[k] = v
        headers["Host"] = backend.host_header
        if body or self.command in ("POST", "PUT", "PATCH"):
            headers["Content-Length"] = str(len(body))

        conn = backend.connect(self.server.cfg.timeout)
        done = threading.Event()  # set by this thread when the request is over
        gone = threading.Event()  # set by the watcher when the client hung up

        def log_gone(stage):
            sys.stderr.write(f"client gone {kind} id={req_id} after "
                             f"{time.monotonic() - t_start:.1f}s ({stage}); upstream closed\n")

        def watch_client():
            # Claude Code hangs up without the router noticing while it is
            # blocked in getresponse()/read1(). Poll the client socket and, on
            # EOF or reset, shut down the upstream socket so the main thread
            # wakes with an error and closes the upstream instead of letting
            # the server keep generating for an abandoned request.
            while not done.is_set():
                try:
                    readable = select.select([self.connection], [], [], 0.5)[0]
                except OSError:
                    return  # socket closed underneath us; request is over anyway
                if not readable:
                    continue
                try:
                    data = self.connection.recv(1, socket.MSG_PEEK)
                except OSError:
                    data = b""
                if not data:
                    if done.is_set():
                        return  # request finished first; the client closing is normal
                    gone.set()
                    sock = conn.sock  # the main thread may close conn and clear it
                    try:
                        if sock is not None:
                            sock.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
                    return
                # pipelined bytes the main thread has not read yet; don't spin
                time.sleep(0.5)

        try:
            conn.request(self.command, backend.prefix + self.path, body or None, headers)
            threading.Thread(target=watch_client, daemon=True).start()
            resp = conn.getresponse()
        except (OSError, http.client.HTTPException) as e:
            done.set()
            conn.close()
            if gone.is_set():
                log_gone("waiting for upstream headers")
                self.close_connection = True  # client is gone; no 502 to write
                return
            return self.fail(502, f"upstream {backend.url} unreachable: {e}")
        first_byte = time.monotonic() - t_start

        sent = 0
        skip = None
        if (review and resp.status == 200 and not resp.getheader("Content-Encoding")
                and "text/event-stream" in (resp.getheader("Content-Type") or "")):
            skip = SkippedReview()
        try:
            self.send_response_only(resp.status, resp.reason)
            for k, v in resp.getheaders():
                if k.lower() in HOP_BY_HOP or (skip and k.lower() == "content-length"):
                    continue
                self.send_header(k, v)
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.flush()
            # read1 returns whatever is available, so SSE events are relayed
            # as they arrive. Raw bytes: Content-Encoding is left untouched.
            while True:
                chunk = resp.read1(CHUNK)
                if not chunk:
                    if skip:
                        tail = skip.finish()
                        self.wfile.write(tail)
                        sent += len(tail)
                    break
                out = skip.feed(chunk) if skip else chunk
                self.wfile.write(out)
                self.wfile.flush()
                sent += len(out)
        except (BrokenPipeError, ConnectionResetError):
            log_gone("streaming")  # client went away; closing upstream aborts generation
        except (OSError, http.client.HTTPException) as e:
            if gone.is_set():
                log_gone("streaming")  # watcher closed the upstream socket; client is gone
            else:
                sys.stderr.write(f"stream error from {backend.url}: {e}\n")
        else:
            if gone.is_set():
                log_gone("streaming")  # read1 hit EOF caused by the watcher's shutdown
            else:
                sys.stderr.write(f"done {kind} id={req_id} status={resp.status} "
                                 f"{time.monotonic() - t_start:.1f}s "
                                 f"first-byte={first_byte:.1f}s sent={sent}B\n")
        finally:
            done.set()  # stops the watcher; nothing to join, it is a daemon thread
            conn.close()
            self.close_connection = True

    def fail(self, status, msg):
        payload = json.dumps({"type": "error",
                              "error": {"type": "api_error", "message": msg}}).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(payload)
        except OSError:
            pass
        self.close_connection = True

    do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = do_HEAD = proxy


class Server(ThreadingHTTPServer):
    daemon_threads = True
    request_queue_size = 64


def main():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--listen", default="127.0.0.1:8090")
    p.add_argument("--local", default="http://127.0.0.1:8731")
    p.add_argument("--default", default="https://api.anthropic.com")
    p.add_argument("--local-prefix", action="append", default=None,
                   help="model-name prefix routed to --local (repeatable; default: qwen)")
    p.add_argument("--timeout", type=float, default=3600,
                   help="upstream socket timeout in seconds (local generation can be slow)")
    cfg = p.parse_args()
    cfg.local_prefix = cfg.local_prefix or ["qwen"]
    cfg.local, cfg.default = Backend(cfg.local), Backend(cfg.default)
    host, _, port = cfg.listen.rpartition(":")
    srv = Server((host or "127.0.0.1", int(port)), Handler)
    srv.cfg = cfg
    sys.stderr.write(f"listening on {cfg.listen}; prefixes {cfg.local_prefix} -> "
                     f"{cfg.local.url}, else {cfg.default.url}\n")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
