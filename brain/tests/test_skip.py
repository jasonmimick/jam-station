"""One press of next = one skip, even when liquidsoap is slow to answer."""
import socket
import threading

from app import channels, config


def _fake_liquidsoap(reply: bytes | None):
    """A telnet server that records each command and answers with `reply` (None = never answers)."""
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen()
    got = []

    def serve():
        while True:
            try:
                c, _ = srv.accept()
            except OSError:
                return
            got.append(c.recv(4096).decode())
            if reply is not None:
                c.sendall(reply)
                c.close()
            # else: hold the connection open and say nothing (liquidsoap mid-crossfade)

    threading.Thread(target=serve, daemon=True).start()
    return srv, got


def test_slow_answer_is_one_skip_not_two(monkeypatch):
    srv, got = _fake_liquidsoap(None)
    monkeypatch.setattr(config, "LIQUIDSOAP_HOST", "127.0.0.1")
    monkeypatch.setattr(config, "LIQUIDSOAP_TELNET_PORT", srv.getsockname()[1])
    monkeypatch.setattr(channels, "SKIP_REPLY_TIMEOUT", 0.3)       # keep the test fast
    assert channels.skip("jam") is True
    srv.close()
    assert [g.split("\n")[0] for g in got] == ["out_jam.skip"]      # no flush_and_skip on top


def test_unknown_command_falls_back(monkeypatch):
    srv, got = _fake_liquidsoap(b"ERROR: unknown command\r\nEND\r\n")
    monkeypatch.setattr(config, "LIQUIDSOAP_HOST", "127.0.0.1")
    monkeypatch.setattr(config, "LIQUIDSOAP_TELNET_PORT", srv.getsockname()[1])
    assert channels.skip("jam") is False
    srv.close()
    assert [g.split("\n")[0] for g in got] == ["out_jam.skip", "jam.flush_and_skip"]
