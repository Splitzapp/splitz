#!/usr/bin/env python3
"""The relay's state file: one writer at a time, and no save lost to an error.

Ordered by events rather than sleeps, against the module's own `flush`.

Usage: python3 tools/relay/test_server.py
"""
import http.client
import json
import os
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import server  # noqa: E402

CH = "a" * 64


def frame(tag):
    """A blob of the shortest length a relay takes: `tag`, then `A`s."""
    return tag + "A" * (server.MIN_BLOB_CHARS - len(tag))


def stamp(channel, blobs, bits):
    """The first nonce from zero whose stamp has `bits` leading zero bits."""
    n = 0
    while server.work_done(channel, blobs, str(n)) < bits:
        n += 1
    return str(n)


def short_stamp(channel, blobs, bits):
    """A nonce whose stamp has exactly `bits - 1` leading zero bits."""
    n = 0
    while server.work_done(channel, blobs, str(n)) != bits - 1:
        n += 1
    return str(n)


def reset(state_file):
    server.STATE_FILE = state_file
    server.CHANNELS.clear()
    server.DIRTY.clear()
    server.json = json


def a_stop_during_a_save_keeps_every_push():
    """The flush on stop waits for a save under way, then writes what came after."""
    with tempfile.TemporaryDirectory() as d:
        state = os.path.join(d, "s.json")
        reset(state)
        server.CHANNELS[CH] = ["old"]
        server.DIRTY.set()

        in_dump = threading.Event()
        release = threading.Event()
        saver_thread = threading.current_thread()  # replaced below

        class Held:
            def __getattr__(self, name):
                return getattr(json, name)

            def dump(self, obj, f):
                if threading.current_thread() is saver_thread:
                    f.write('{"' + CH + '": ["old", ')
                    f.flush()
                    in_dump.set()
                    release.wait()
                    f.write("]}")
                    f.flush()
                    return
                json.dump(obj, f)

        server.json = Held()
        # Daemons, and the held save released on the way out, so a failed
        # assertion ends the run rather than leaving a thread waiting.
        saving = threading.Thread(target=server.flush, daemon=True)
        saver_thread = saving
        saving.start()
        assert in_dump.wait(5), "the save never started"

        # A push lands mid-save, then the stop arrives.
        with server.LOCK:
            server.CHANNELS[CH].append("later")
        server.DIRTY.set()
        stopping = threading.Thread(target=server.flush, daemon=True)
        try:
            stopping.start()
            stopping.join(0.3)
            assert stopping.is_alive(), "the stop wrote while a save was under way"
        finally:
            release.set()
        saving.join(5)
        stopping.join(5)
        with open(state, encoding="utf-8") as f:
            held = json.load(f)
        assert held == {CH: ["old", "later"]}, held
        assert not os.path.exists(state + ".tmp")


def a_failed_save_is_tried_again():
    """A save the disk refuses leaves the store marked, so the next one writes it."""
    with tempfile.TemporaryDirectory() as d:
        state = os.path.join(d, "s.json")
        reset(state)
        server.CHANNELS[CH] = ["one"]
        server.DIRTY.set()
        os.chmod(d, stat.S_IRUSR | stat.S_IXUSR)
        try:
            server.flush()
            raise AssertionError("a refused write was not reported")
        except OSError:
            pass
        finally:
            os.chmod(d, stat.S_IRWXU)
        assert server.DIRTY.is_set(), "the refused save was forgotten"
        server.flush()
        with open(state, encoding="utf-8") as f:
            assert json.load(f) == {CH: ["one"]}


def a_stop_by_any_signal_keeps_the_last_push():
    """INT, TERM (`kill`) and HUP (a closed terminal) all end through the
    flush, so a push made just before the stop is in the state file."""
    here = os.path.dirname(os.path.abspath(__file__))
    for stop in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        with tempfile.TemporaryDirectory() as d:
            state = os.path.join(d, "s.json")
            relay = subprocess.Popen(
                [sys.executable, os.path.join(here, "server.py"), "--port", "0",
                 "--state-file", state],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                origin = relay.stdout.readline().split()[-1]
                push = urllib.request.Request(
                    f"{origin}/c/{CH}",
                    data=json.dumps({"blobs": [frame(stop.name)],
                                     "work": stamp(CH, [frame(stop.name)], 16)}).encode(),
                    method="POST",
                )
                with urllib.request.urlopen(push, timeout=10) as answer:
                    assert answer.status == 200
                relay.send_signal(stop)
                try:
                    code = relay.wait(30)
                except subprocess.TimeoutExpired:
                    relay.kill()
                    raise AssertionError(
                        f"{stop.name}: the relay did not stop in 30 s; "
                        f"stderr: {relay.stderr.read()[-500:]}"
                    )
                assert code == 0, f"{stop.name}: exit {code}"
            finally:
                if relay.poll() is None:
                    relay.kill()
                relay.stdout.close()
                relay.stderr.close()
            with open(state, encoding="utf-8") as f:
                assert json.load(f) == {CH: [frame(stop.name)]}, stop.name


def a_push_carries_enough_work():
    """§15.5. Unstamped, short, replayed for other blobs, or not a nonce is
    refused; a stamp at the bits asked, sized to the push, is stored; the
    legacy flag takes an unstamped push."""
    assert stamp(CH, ["x"], 16) == "127719"
    assert stamp(CH, ["x", "y"], 16) == "103390"
    # 75445 stamps ["x"] with exactly 15 leading zero bits: one short of 16.
    assert server.work_done(CH, ["x"], "75445") == 15
    # One list of blobs re-split into another is another stamp.
    assert server.work_done(CH, ["a", "b"], stamp(CH, ["a\nb"], 16)) < 16
    assert server.work_bits(0, 1, 16) == 16 and server.work_bits(1024, 1, 16) == 16
    assert server.work_bits(1025, 1, 16) == 17 and server.work_bits(2049, 1, 16) == 18
    # A blob is a unit however short; characters past the blobs' units set
    # the bits as before. Pinned alike in splitz-host's relay_work tests.
    assert [server.work_bits(c, n, 16) for c, n in
            ((0, 0), (55, 1), (110, 2), (165, 3), (220, 4), (275, 5))] == [16, 16, 17, 18, 18, 19]
    assert server.work_bits(2840, 2, 16) == 18
    assert stamp(CH, ["x" * 55], 16) == "2534"
    assert stamp(CH, ["d" * 55], 16) == "154370"
    assert stamp(CH, ["d" * 55], 17) == "200972"
    assert stamp(CH, ["a" * 55, "b" * 55], 16) == "52630"
    assert stamp(CH, ["a" * 55, "b" * 55], 17) == "225636"
    assert server.work_base(0, 512) == 16 and server.work_base(256, 512) == 20
    assert server.work_base(511, 512) == 23
    assert server.NONCE.fullmatch("568171") and not server.NONCE.fullmatch("568171\n")
    assert server.CHANNEL.fullmatch(CH) and not server.CHANNEL.fullmatch(CH + "\n")
    assert server.BLOB.fullmatch("AZaz09-_") and not server.BLOB.fullmatch("AZ=")
    here = os.path.dirname(os.path.abspath(__file__))

    def post(origin, body):
        request = urllib.request.Request(
            f"{origin}/c/{CH}", data=json.dumps(body).encode(), method="POST")
        try:
            with urllib.request.urlopen(request, timeout=10) as answer:
                return answer.status, json.load(answer)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

    for legacy in (False, True):
        relay = subprocess.Popen(
            [sys.executable, os.path.join(here, "server.py"), "--port", "0"]
            + (["--legacy-unstamped"] if legacy else []),
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            origin = relay.stdout.readline().split()[-1]
            if legacy:
                assert post(origin, {"blobs": [frame("old")]})[0] == 200
                # The shortest blob is the rule for an unstamped push too.
                assert post(origin, {"blobs": [frame("old")[1:]]})[0] == 400
                continue
            u, s, r, x = frame("u"), frame("s"), frame("r"), frame("x")
            assert post(origin, {"blobs": [u]}) == (
                428, {"error": "a push carries work", "work": 16})
            assert post(origin, {"blobs": [s], "work": short_stamp(CH, [s], 16)})[0] == 428
            assert post(origin, {"blobs": [r], "work": stamp(CH, [x], 16)})[0] == 428
            assert post(origin, {"blobs": [x], "work": "abc"})[0] == 400
            assert post(origin, {"blobs": [x], "work": 2534})[0] == 400
            assert post(origin, {"blobs": [x], "work": None})[0] == 400
            # A nonce or a channel is read whole: a trailing newline is not one.
            assert post(origin, {"blobs": [x], "work": stamp(CH, [x], 16) + "\n"})[0] == 400
            # A blob is base64url with no padding and at least the shortest
            # frame; anything else is no client's, alone or beside a good one.
            for junk in ("a=", "a b", "é", "\U0001F600", "", "x" * 54,
                         x + "=", x + " ", x + "é"):
                for blobs in ([junk], [x, junk]):
                    assert post(origin, {"blobs": blobs, "work": stamp(CH, blobs, 17)})[0] == 400, junk
            assert post(origin, {"blobs": [x], "work": stamp(CH, [x], 16)}) == (
                200, {"ok": True})
            # Two shortest blobs are two units: 16 bits is short, 17 holds.
            two = [frame("one"), frame("two")]
            assert post(origin, {"blobs": two, "work": short_stamp(CH, two, 17)})[0] == 428
            assert post(origin, {"blobs": two, "work": stamp(CH, two, 17)}) == (200, {"ok": True})
            big = ["b" * 2049]
            assert post(origin, {"blobs": big, "work": short_stamp(CH, big, 18)})[0] == 428
            assert post(origin, {"blobs": big, "work": stamp(CH, big, 18)})[0] == 200
        finally:
            relay.kill()
            relay.wait()
            relay.stdout.close()
            relay.stderr.close()



def a_body_is_framed_by_digits():
    """A length or chunk size that is not plain digits is refused with 400
    and stored nothing: a negative one would read past the size limit."""
    import socket
    here = os.path.dirname(os.path.abspath(__file__))
    relay = subprocess.Popen(
        [sys.executable, os.path.join(here, "server.py"), "--port", "0", "--max-body", "1000"],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    try:
        origin = relay.stdout.readline().split()[-1]
        host, port = origin.split("//")[1].split(":")

        def raw(headers, body):
            with socket.create_connection((host, int(port)), timeout=10) as c:
                c.sendall((f"POST /c/{CH} HTTP/1.1\r\nHost: x\r\n" + headers
                           + "Connection: close\r\n\r\n").encode() + body)
                c.shutdown(socket.SHUT_WR)
                reply = b""
                while chunk := c.recv(65536):
                    reply += chunk
            return int(reply.split(b" ", 2)[1])

        def body(blobs):
            return json.dumps({"blobs": blobs, "work": stamp(CH, blobs, 16)}).encode()

        def chunked(data, size_field):
            return size_field + b"\r\n" + data + b"\r\n0\r\n\r\n"

        big = body(["b" * 2000])  # over the 1000-byte limit
        assert raw(f"Content-Length: {len(big)}\r\n", big) == 413
        for declared in ("-1", "+5", " -1", "1e3", "abc", "0x10", "-0"):
            assert raw(f"Content-Length: {declared}\r\n", big) == 400, declared
        for size in (b"-1", b"-7d0", b"+7d0", b"0x7d0", b"zz"):
            assert raw("Transfer-Encoding: chunked\r\n", chunked(big, size)) == 400, size
        # Nothing refused above was stored.
        with urllib.request.urlopen(f"{origin}/c/{CH}", timeout=10) as answer:
            assert json.load(answer) == {"blobs": []}
        ok = body([frame("x")])
        assert raw(f"Content-Length: {len(ok)}\r\n", ok) == 200
        assert raw("Transfer-Encoding: chunked\r\n", chunked(ok, b"%x" % len(ok))) == 200
        assert raw("Transfer-Encoding: chunked\r\n", chunked(ok, b"%X;ext=1" % len(ok))) == 200
        # A chunk-size line is read to at most LINE_BYTES: at the bound it is
        # read, one past it is refused, whatever follows.
        edge = server.LINE_BYTES - len(b"%x;\r\n" % len(ok))
        at = b"%x;" % len(ok) + b"e" * edge
        assert raw("Transfer-Encoding: chunked\r\n", chunked(ok, at)) == 200
        assert raw("Transfer-Encoding: chunked\r\n", chunked(ok, at + b"e")) == 400
        # A line never ended is answered once LINE_BYTES of it are read, not
        # after the client stops sending: the connection stays open here.
        for head in (b"%x;" % len(ok), b"%x\r\n" % len(ok) + ok):
            with socket.create_connection((host, int(port)), timeout=10) as c:
                c.sendall((f"POST /c/{CH} HTTP/1.1\r\nHost: x\r\n"
                           "Transfer-Encoding: chunked\r\n\r\n").encode()
                          + head + b"e" * (2 * server.LINE_BYTES))
                c.settimeout(5)
                assert c.recv(64).split(b" ", 2)[1] == b"400", head[:8]
        # Nothing about a push is written to the relay's output.
        relay.kill()
        relay.wait()
        assert relay.stdout.read() == "", "the relay logged a push"
    finally:
        relay.kill()
        relay.wait()
        relay.stdout.close()
        relay.stderr.close()


def a_page_holds_blobs_up_to_its_bound():
    """§15.5: blobs while each costs its characters plus 3, at most
    PAGE_BYTES, and at least one."""
    edge = server.PAGE_BYTES
    try:
        server.PAGE_BYTES = 16
        blobs = ["aaaa", "bbbbbbbbbb", "cc", "dddddd"]  # cost 7, 13, 5, 9
        assert server.page(blobs, 0) == {"blobs": ["aaaa"], "next": 1}
        assert server.page(blobs, 1) == {"blobs": ["bbbbbbbbbb"], "next": 2}
        assert server.page(blobs, 2) == {"blobs": ["cc", "dddddd"]}
        assert server.page(blobs, 4) == {"blobs": []}
        assert server.page(blobs, 99) == {"blobs": []}
        # Exactly the bound fits; one byte over starts a new page.
        assert server.page(["a" * 5, "b" * 5], 0) == {"blobs": ["a" * 5, "b" * 5]}
        assert server.page(["a" * 5, "b" * 6], 0) == {"blobs": ["a" * 5], "next": 1}
        # A blob alone over the bound is still a page of one.
        assert server.page(["z" * 40, "y"], 0) == {"blobs": ["z" * 40], "next": 1}
    finally:
        server.PAGE_BYTES = edge
    # At the real bound, 127 blobs at the blob ceiling fit and a 128th does not.
    full = ["x" * server.MAX_BLOB_CHARS] * 128
    assert server.page(full, 0)["next"] == 127


def a_channel_is_sent_without_being_copied():
    """§15.5's answers, whole and by page: the bytes `json.dumps` writes, and
    twelve clients that ask for a large channel and read nothing hold no copy
    of it here."""
    here = os.path.dirname(os.path.abspath(__file__))
    big = [f"{i:08d}" + "Z" * (server.MAX_BLOB_CHARS - 8) for i in range(320)]
    held = {CH: big, "b" * 64: [frame("one")], "c" * 64: [frame(str(i)) for i in range(2500)]}
    with tempfile.TemporaryDirectory() as d:
        state = os.path.join(d, "s.json")
        with open(state, "w", encoding="utf-8") as f:
            json.dump(held, f)
        relay = subprocess.Popen(
            [sys.executable, os.path.join(here, "server.py"), "--port", "0", "--state-file", state],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            # A relay that loaded a store says so before it names its origin.
            origin = next(w for line in relay.stdout for w in line.split() if w.startswith("http://"))

            def get(path):
                with urllib.request.urlopen(origin + path, timeout=20) as answer:
                    return answer.read()

            for channel in (*held, "d" * 64):
                blobs = held.get(channel, [])
                assert get(f"/c/{channel}") == json.dumps({"blobs": blobs}).encode()
                for start in (0, 1, len(blobs), len(blobs) + 5):
                    want = json.dumps(server.page(blobs, start)).encode()
                    assert get(f"/c/{channel}?from={start}") == want, (channel[0], start)

            def rss():
                return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(relay.pid)])) >> 10

            host, port = origin.split("//")[1].split(":")
            for query in ("", "?from=0"):
                before = rss()
                waiting = []
                for _ in range(12):
                    c = http.client.HTTPConnection(host, int(port), timeout=20)
                    c.request("GET", f"/c/{CH}{query}")
                    waiting.append((c, c.getresponse()))
                grown = rss() - before
                for c, _ in waiting:
                    c.close()
                assert grown < 32, f"{query or 'whole'}: {grown} MiB for 12 unread answers"
        finally:
            relay.kill()
            relay.wait()
            relay.stdout.close()
            relay.stderr.close()


def connections_are_bounded():
    """At most `max_connections` threads, whatever clients do with their
    connections: an honest one is answered while the others never finish a
    request, and is closed at once, not left waiting, while every one held is
    being answered."""
    import socket
    reset(None)
    server.CHANNELS[CH] = ["Z" * server.MAX_BLOB_CHARS] * 320
    server.CHANNELS["b" * 64] = [frame("one")]
    relay = server.Server(("127.0.0.1", 0), server.Relay, 4)
    errors = []
    relay.handle_error = lambda *_: errors.append(sys.exc_info()[1])
    before = threading.active_count()
    threading.Thread(target=relay.serve_forever, daemon=True).start()
    opened = []

    def client(sent=b""):
        c = socket.create_connection(relay.server_address, timeout=10)
        opened.append(c)
        c.sendall(sent)
        return c

    def honest():
        c = http.client.HTTPConnection(*relay.server_address, timeout=10)
        try:
            c.request("GET", f"/c/{'b' * 64}")
            answer = c.getresponse()
            return answer.status, json.loads(answer.read())["blobs"]
        finally:
            c.close()

    def settled(count):
        for _ in range(500):
            if len(relay._open) == count:
                return True
            threading.Event().wait(0.01)
        return False

    head = f"POST /c/{CH} HTTP/1.1\r\nHost: x\r\n".encode()
    unfinished = {
        "silent": b"",
        "half a header": head[:20],
        "half a body": head + b"Content-Length: 1000\r\n\r\n{",
        "half a chunk": head + b"Transfer-Encoding: chunked\r\n\r\nff\r\nab",
        "an oversize body": head + b"Content-Length: 999999999\r\n\r\nab",
        "a kept connection": f"GET /c/{'b' * 64} HTTP/1.1\r\nHost: x\r\n\r\n".encode(),
    }
    try:
        for name, sent in unfinished.items():
            for _ in range(20):
                client(sent)
            assert honest() == (200, [frame("one")]), name
            assert len(relay._open) <= 4, name
        # The accepting thread, four connections, and any being closed.
        for _ in range(500):
            if threading.active_count() - before <= 5:
                break
            threading.Event().wait(0.01)
        assert threading.active_count() - before <= 5
        for c in opened:
            c.close()
        assert settled(0)

        # The one awaited longest makes room; one that came later finishes.
        ask = f"GET /c/{'b' * 64} HTTP/1.1\r\nHost: x\r\n\r\n".encode()
        waiting = []
        for n in range(4):
            waiting.append(client(ask[:20]))
            assert settled(n + 1)
        client(ask[:20])
        assert waiting[0].recv(1) == b""
        for c in waiting[1:]:
            c.sendall(ask[20:])
            assert c.recv(15) == b"HTTP/1.1 200 OK"
        for c in opened:
            c.close()
        assert settled(0)

        # Four clients that ask for 20 MiB and read none of it.
        answering = [client(f"GET /c/{CH} HTTP/1.1\r\nHost: x\r\n\r\n".encode())
                     for _ in range(4)]
        for c in answering:     # the answer has begun
            assert c.recv(1, socket.MSG_PEEK) == b"H"
        late = client()
        late.settimeout(2)      # a hang fails here, before any timeout does
        try:
            assert late.recv(1) == b""
        except ConnectionError:
            pass
        # None of the four was cut short for it.
        for c in answering:
            assert c.recv(15) == b"HTTP/1.1 200 OK"
        answering[0].close()
        assert settled(3)
        assert honest() == (200, [frame("one")])
        # Only a client that went away: no fault of the handler's own.
        assert all(isinstance(e, OSError) for e in errors), errors
    finally:
        for c in opened:
            c.close()
        relay.shutdown()
        relay.server_close()
        reset(None)


def binding_needs_no_name_lookup():
    """The relay prints its port once bound, with no reverse DNS lookup of
    the host first: one stalls on some resolvers past a caller's wait."""
    import socket
    looked_up = []

    def refuse(*args):
        looked_up.append(args)
        raise OSError("no lookup")

    real = socket.getfqdn
    socket.getfqdn = refuse
    try:
        for host in ("127.0.0.1", "localhost"):
            s = server.Server((host, 0), server.Relay)
            try:
                assert s.server_name == s.server_address[0] == "127.0.0.1"
                assert s.server_port == s.server_address[1] > 0
            finally:
                s.server_close()
    finally:
        socket.getfqdn = real
    assert looked_up == []


if __name__ == "__main__":
    for test in (
        binding_needs_no_name_lookup,
        a_page_holds_blobs_up_to_its_bound,
        a_channel_is_sent_without_being_copied,
        connections_are_bounded,
        a_push_carries_enough_work,
        a_body_is_framed_by_digits,
        a_stop_during_a_save_keeps_every_push,
        a_failed_save_is_tried_again,
        a_stop_by_any_signal_keeps_the_last_push,
    ):
        test()
        print(f"ok  {test.__name__}")
