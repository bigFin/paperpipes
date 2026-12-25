# SPDX-License-Identifier: GPL-3.0-only
"""Run under dbus-run-session with a private headless Sway."""
import contextlib
import json
import os
from pathlib import Path
import re
import select
import signal
import subprocess as sp
import sys
import tempfile
import time


def interrupt(*_):
    raise KeyboardInterrupt


@contextlib.contextmanager
def process(*args, **kwargs):
    child = sp.Popen(args, **kwargs)
    try:
        yield child
    finally:
        child.terminate()
        try:
            child.wait(timeout=5)
        except sp.TimeoutExpired:
            child.kill()
            child.wait()
            raise


def output(name, action):
    result = sp.check_output(["swaymsg", "-r", "output", name, action], timeout=5)
    assert all(item["success"] for item in json.loads(result)), result


@contextlib.contextmanager
def client(*args, disconnect=False, full=False):
    read, write = os.pipe2(os.O_NONBLOCK)
    with os.fdopen(read, "rb", buffering=0) as reader, tempfile.TemporaryFile() as log:
        if disconnect:
            reader.close()
        if full:
            with contextlib.suppress(BlockingIOError):
                while True:
                    os.write(write, b"." * 4096)
        with process(sys.argv[1], "--status-fd", str(write), *args,
                     pass_fds=(write,), stderr=log, env=dict(os.environ, WAYLAND_DEBUG="client")) as child:
            os.close(write)
            offset = 0

            def expect(event, targets=0):
                nonlocal offset
                if event is None:
                    assert not select.select([reader], [], [], 0.3)[0], "unexpected transition"
                    return
                assert select.select([reader], [], [], 10)[0], event
                data = reader.read(1024)
                trace = os.pread(log.fileno(), log.tell() - offset, offset)
                offset += len(trace)
                assert data == event + b"\n", (data, trace[-1500:])
                # Ignore empty layer setup commits. Count distinct surfaces
                # with a real buffer attached and committed by the time READY arrives.
                surfaces = set()
                for match in re.finditer(rb"(wl_surface[@#]\d+)\.attach\(wl_buffer", trace):
                    if match[1] + b".commit()" in trace[match.end():]:
                        surfaces.add(match[1])
                assert len(surfaces) >= targets, trace[-2000:]
                assert not select.select([reader], [], [], 0.2)[0], "duplicate status or EOF"
                print(args, event.decode(), flush=True)

            yield expect
            assert child.poll() is None
            child.terminate()
            assert child.wait(timeout=5) == 0


def live_style():
    read, write = os.pipe()
    with os.fdopen(read, "rb", buffering=0) as status, tempfile.TemporaryFile() as log:
        with process(sys.argv[1], "--status-fd", str(write), "--live-control", "--seed", "7",
                     "--freeze-at", "250", pass_fds=(write,), stdin=sp.PIPE, stderr=log,
                     env=dict(os.environ, WAYLAND_DEBUG="client")) as child:
            os.close(write)

            def expect(reply):
                assert select.select([status], [], [], 10)[0], reply
                got = status.readline()
                assert got == reply + b"\n", (got, reply)

            def send(cmd, reply):
                child.stdin.write(cmd + b"\n")
                child.stdin.flush()
                expect(reply)

            def snap(name):
                return sp.check_output(["grim", "-t", "ppm", "-o", name, "-"], timeout=5)

            def await_frame(name, predicate):
                deadline = time.monotonic() + 5
                while True:
                    frame = snap(name)
                    magic, dimensions, maximum, pixels = frame.split(b"\n", 3)
                    assert magic == b"P6" and maximum == b"255", frame[:32]
                    assert dimensions == sizes[name]
                    if any(pixels) and predicate(frame):
                        return frame
                    assert child.poll() is None and time.monotonic() < deadline, name
                    time.sleep(0.03)

            a, b = "HEADLESS-1", "HEADLESS-2"
            sizes = {a: b"640 360", b: b"511 287"}
            expect(b"READY")
            original = {name: await_frame(name, lambda _: True) for name in (a, b)}
            send(b"STYLE 01 joints=crystal", b"OK 01")
            crystal = {name: await_frame(name, lambda f: f != original[name]) for name in (a, b)}
            send(b"STYLE 2 radius=1.75 camera-speed=4", b"OK 2")
            thick = {name: await_frame(name, lambda f: f != crystal[name]) for name in (a, b)}
            send(b"STYLE 3 glow=on", b"OK 3")
            lit = {name: await_frame(name, lambda f: f != thick[name]) for name in (a, b)}
            send(b"STYLE 4 radius=0.5 joints=classic glow=maybe", b"ERR 4 InvalidGlow")
            assert all(snap(name) == lit[name] for name in (a, b)), "rejected STYLE changed the scene"
            send(b"STYLE 5 glow=off", b"OK 5")
            for name in (a, b):
                await_frame(name, lambda f: f == thick[name])
            send(b"STYLE 6 glow=on", b"OK 6")
            for name in (a, b):
                await_frame(name, lambda f: f == lit[name])
            output(b, "disable")
            output(b, "enable")
            await_frame(b, lambda f: f == lit[b])
            send(b"STYLE 7 theme=catppuccin joints=gear pulse=1.2", b"OK 7")
            geared = {name: await_frame(name, lambda f: f != lit[name]) for name in (a, b)}
            send(b"STYLE 8 theme=dracula pulse=2.5", b"ERR 8 InvalidPulse")
            send(b"STYLE 9 theme=classic joints=classic radius=1 camera-speed=1 glow=off pulse=0", b"OK 9")
            for name in (a, b):
                await_frame(name, lambda f: f == original[name])

            # Toggle pulse alone on the frozen scene: verify successive animated
            # frames differ, then disable pulse=0 and verify exact restore + idle.
            send(b"STYLE 10 pulse=1.2", b"OK 10")
            pulse_1 = {name: await_frame(name, lambda f: f != original[name]) for name in (a, b)}
            pulse_2 = {name: await_frame(name, lambda f: f != pulse_1[name] and f != original[name]) for name in (a, b)}
            for name in (a, b):
                await_frame(name, lambda f: f != pulse_2[name] and f != pulse_1[name])
            send(b"STYLE 11 pulse=0", b"OK 11")
            for name in (a, b):
                await_frame(name, lambda f: f == original[name])
            time.sleep(0.10)
            quiet_offset = log.tell()
            time.sleep(0.25)
            idle_trace = os.pread(log.fileno(), log.tell() - quiet_offset, quiet_offset)
            assert b".commit()" not in idle_trace and b".attach(" not in idle_trace, idle_trace[-1000:]
            assert all(snap(name) == original[name] for name in (a, b))

            child.stdin.close()
            assert child.wait(timeout=5) == 0
            print("live STYLE: crystal, gear, isolated frozen pulse animation + idle restore, radius, glow off/on, invalid STYLE, output reconnect and exact visual restore on two outputs", flush=True)


signal.signal(signal.SIGTERM, interrupt)
with tempfile.TemporaryDirectory() as root:
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK", "I3SOCK"):
        os.environ.pop(key, None)
    os.environ.update(HOME=root, XDG_RUNTIME_DIR=root, XDG_CONFIG_HOME=root,
                      XDG_CACHE_HOME=root, XDG_DATA_HOME=root, XDG_STATE_HOME=root,
                      WLR_BACKENDS="headless", WLR_HEADLESS_OUTPUTS="2",
                      WLR_RENDERER="pixman", LIBGL_ALWAYS_SOFTWARE="1")
    config = Path(root, "config")
    config.write_text("xwayland disable\noutput HEADLESS-1 mode --custom 640x360\n"
                      "output HEADLESS-2 mode --custom 511x287\n")
    with process("sway", "-c", str(config)) as sway:
        deadline = time.monotonic() + 10
        while True:
            sockets = list(Path(root).glob("wayland-*"))
            ipc = list(Path(root).glob("sway-ipc.*.sock"))
            if ipc and any(p.is_socket() for p in sockets):
                break
            assert sway.poll() is None and time.monotonic() < deadline
            time.sleep(0.05)
        os.environ.update(WAYLAND_DISPLAY=next(p.name for p in sockets if p.is_socket()),
                          SWAYSOCK=str(ipc[0]))
        with client() as expect:
            expect(b"READY", 2)
            output("HEADLESS-1", "disable")
            expect(None)
            output("HEADLESS-2", "disable")
            expect(b"WAITING_FOR_OUTPUT")
            with client() as empty:
                empty(b"WAITING_FOR_OUTPUT")
            output("HEADLESS-1", "enable")
            expect(b"READY", 1)
        with client("--output", "MISSING-1") as expect:
            expect(b"WAITING_FOR_OUTPUT")
        with client("--output", "HEADLESS-2", "--screensaver") as expect:
            expect(b"WAITING_FOR_OUTPUT")
            output("HEADLESS-2", "enable")
            expect(b"READY", 1)
            output("HEADLESS-2", "disable")
            expect(b"WAITING_FOR_OUTPUT")
            output("HEADLESS-2", "enable")
            expect(b"READY", 1)
        with client("--output", "MISSING-1", disconnect=True):
            time.sleep(0.5)
        with client("--output", "MISSING-1", full=True):
            time.sleep(0.5)
        live_style()
