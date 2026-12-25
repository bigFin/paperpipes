# SPDX-License-Identifier: GPL-3.0-only
"""Run under dbus-run-session; use only a private Wayland and synthetic audio graph."""
import contextlib
import ctypes
import fcntl
import json
import math
import os
from pathlib import Path
import re
import select
import shutil
import signal
import socket
import struct
import subprocess as sp
import sys
import tempfile
import termios
import time
import wave
from types import SimpleNamespace

import app_capture_fixture

BIN = Path(sys.argv[1]).resolve()


def call(*argv):
    return sp.check_output(argv, text=True, timeout=6)


def wait_for(check, description, timeout=8):
    deadline = time.monotonic() + timeout
    while True:
        value = check()
        if value:
            return value
        assert time.monotonic() < deadline, description
        time.sleep(0.04)


@contextlib.contextmanager
def process(*argv, **kwargs):
    p = sp.Popen(argv, **kwargs)
    try:
        yield p
    finally:
        if p.poll() is None:
            p.terminate()
            try:
                p.wait(timeout=5)
            except sp.TimeoutExpired:
                p.kill()
                p.wait(timeout=5)
                raise


def ignore_sigchld():
    signal.signal(signal.SIGCHLD, signal.SIG_IGN)


@contextlib.contextmanager
def app(*args, path=None, trace=None, inherit_ignored_sigchld=False, wayland_debug=False, managed=False, stdin=None, extra=None):
    read, write = os.pipe2(os.O_CLOEXEC)
    if managed:
        args = ("--live-control", *args)
        if stdin is None:
            stdin = sp.PIPE
    prefix = () if trace is None else trace_args(trace)
    child_env = dict(os.environ) if path is None else dict(os.environ, PATH=str(path))
    child_env.update(extra or {})
    if wayland_debug:
        child_env["WAYLAND_DEBUG"] = "client"
    with os.fdopen(read, "rb", buffering=0) as reader, tempfile.TemporaryFile() as log:
        try:
            with process(*prefix, BIN, "--status-fd", str(write), "--seed", "7", *args,
                         pass_fds=(write,), stderr=log, env=child_env, stdin=stdin,
                         preexec_fn=ignore_sigchld if inherit_ignored_sigchld else None) as child:
                os.close(write)
                write = -1

                def logs():
                    return os.pread(log.fileno(), os.fstat(log.fileno()).st_size, 0)

                def ready():
                    assert select.select([reader], [], [], 8)[0], logs()
                    assert reader.readline() == b"READY\n", logs()
                    return reader

                yield child, ready, logs
        finally:
            if write != -1:
                os.close(write)


def graph():
    return json.loads(call("pw-dump", "-N"))


def properties(obj):
    return obj.get("info", {}).get("props", {})


def capture_links(pid):
    objects = graph()
    clients = {o["id"] for o in objects if o["type"].endswith(":Client")
               and str(properties(o).get("application.process.id")) == str(pid)}
    recordings = {o["id"] for o in objects if o["type"].endswith(":Node")
                  and properties(o).get("client.id") in clients
                  and properties(o).get("media.class") == "Stream/Input/Audio"}
    ports = {o["id"]: properties(o)["port.name"] for o in objects if o["type"].endswith(":Port")}
    return [(link["output-node-id"], ports.get(link["output-port-id"]), link["state"])
            for obj in objects if obj["type"].endswith(":Link")
            for link in (obj["info"],) if link["input-node-id"] in recordings]


def node(name):
    return next((o["id"] for o in graph() if o["type"].endswith(":Node")
                 and properties(o).get("node.name") == name), None)


def create(name, kind):
    call("pw-cli", "create-node", "adapter", "{ factory.name = support.null-audio-sink"
         f" node.name = {name} media.class = {kind} audio.position = [ FL FR ] object.linger = true }}")
    return wait_for(lambda: node(name), name)


def children(pid):
    return [int(n) for n in Path(f"/proc/{pid}/task/{pid}/children").read_text().split()]


def helper_pid(parent, name):
    for pid in children(parent):
        try:
            exe = os.readlink(f"/proc/{pid}/exe")
            argv0 = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0", 1)[0]
            if Path(exe).name in (name, "." + name + "-wrapped") or Path(os.fsdecode(argv0)).name == name:
                return pid
        except FileNotFoundError:
            pass


def child_mask(pid):
    status = Path(f"/proc/{pid}/status").read_text()
    return int(re.search(r"^SigBlk:\s*([0-9a-f]+)", status, re.M)[1], 16)


def trace_args(path):
    # Do not use -v: execve's environment is intentionally not decoded.
    return ("strace", "--kill-on-exit", "-f", "-e", "trace=execve,connect", "-s", "192", "-o", path)


def assert_silent_trace(trace, description):
    trace_text = trace.read_text()
    execs = [line for line in trace_text.splitlines() if "execve(" in line]
    sockets = re.findall(r'sun_path="[^"]*pipewire[^\"]*"', trace_text)
    helpers = [line for line in execs if re.search(r'(?:wpctl|pw-dump|pw-record)"', line)]
    assert execs and not helpers and not sockets, (description, helpers, sockets)
    print(f"{description}: {len(helpers)} helper execs, {len(sockets)} PipeWire connects", flush=True)


def silent_checks(root):
    trace = root / "trace"
    with app(trace=trace) as (tracer, ready, _):
        ready()
        traced, = children(tracer.pid)
        assert children(traced) == []
        os.kill(traced, signal.SIGTERM)
        assert tracer.wait(timeout=6) == 0
    assert_silent_trace(trace, "default Wayland")
    sp.run([*trace_args(trace), BIN, "--preview-live", "--test-beat", "--frames", "3"],
           stdout=sp.DEVNULL, check=True, timeout=8)
    assert_silent_trace(trace, "synthetic preview")


def routing_checks(sink, mic):
    with app("--audio", "--camera", "orbit", "--finish", "metallic", "--theme", "sunset") as (child, ready, logs):
        ready()
        pid = wait_for(lambda: capture_pid(child, logs), "desktop pw-record")
        links = wait_for(lambda: pair(pid), "desktop stereo monitor links")
        assert {(n, port) for n, port, _ in links} == {(sink, "monitor_FL"), (sink, "monitor_FR")}, links
        print(f"desktop {links}", flush=True)
        call("pw-cli", "destroy", str(sink))
        wait_for(lambda: not capture_links(pid), "desktop monitor links removed")
        for _ in range(12):
            assert not capture_links(pid) and node("pp.mic") == mic and child.poll() is None
            time.sleep(0.05)
        child.terminate()
        assert child.wait(timeout=5) == 0 and not Path(f"/proc/{pid}").exists()
    print("desktop sink removal: 12 graph samples with 0 capture links; virtual mic stayed available", flush=True)
    with app("--audio", "--audio-source", "desktop") as (child, ready, logs):
        ready()
        assert b"desktop capture unavailable" in logs() and not children(child.pid), logs()
    print("desktop startup with no sink: 0 recorder children despite available mic", flush=True)
    with app("--audio", "--audio-source", "mic", "--camera", "drift", "--finish", "matte", "--theme", "nord") as (child, ready, logs):
        ready()
        pid = wait_for(lambda: capture_pid(child, logs), "explicit mic pw-record")
        links = wait_for(lambda: pair(pid), "mic stereo links")
        assert all(n == mic for n, _, _ in links), links
        child.terminate()
        assert child.wait(timeout=5) == 0 and not Path(f"/proc/{pid}").exists()
    print(f"explicit virtual mic {links}; clean stop reaped pw-record", flush=True)


def pair(pid):
    links = capture_links(pid)
    return links if len(links) == 2 and all(state == "active" for _, _, state in links) else None


def capture_pid(child, logs):
    assert b"continuing without audio" not in logs(), logs()
    return helper_pid(child.pid, "pw-record")


def screenshot():
    ppm = sp.check_output(["grim", "-t", "ppm", "-"], timeout=5)
    header = b"P6\n640 360\n255\n"
    assert ppm.startswith(header) and len(ppm) == len(header) + 640 * 360 * 3, ppm[:80]
    return ppm[len(header):]


def visual_checks(root, sink):
    frames = []
    for camera, finish in (("static", "glossy"), ("orbit", "metallic"), ("drift", "matte")):
        with app("--theme", "nord", "--camera", camera, "--finish", finish, "--freeze-at", "650") as (_, ready, _):
            ready()
            frame = screenshot()
            assert sum(frame) > 10000 and frame == screenshot()
            frames.append(frame)
    assert len(set(frames)) == 3
    print("private Wayland screenshots: 3 distinct nonblank camera/finish poses", flush=True)

    tone = root / "synthetic-bass.wav"
    with wave.open(str(tone), "wb") as wav:
        wav.setparams((2, 2, 48000, 0, "NONE", "not compressed"))
        pcm = bytearray()
        for i in range(3 * 48000):
            t = i / 48000
            phase = t % (60 / 124)
            gain = min(1, phase / 0.02) * math.exp(-phase / 0.11)
            sample = int(22000 * gain * math.sin(2 * math.pi * 55 * t))
            pcm.extend(struct.pack("<hh", sample, sample))
        wav.writeframes(pcm)
    with app("--audio", "--theme", "nord", "--finish", "matte", "--freeze-at", "650") as (child, ready, logs):
        ready()
        pid = wait_for(lambda: capture_pid(child, logs), "desktop capture before tone")
        links = wait_for(lambda: pair(pid), "monitor before tone")
        assert all(n == sink for n, _, _ in links), links
        silent = screenshot()
        lit = sum(any(silent[i:i + 3]) for i in range(0, len(silent), 3))
        assert lit > 100 and silent == screenshot()
        baseline = sum(silent)
        with process("pw-play", "--target", "pp.sink", tone) as player:
            def brighter():
                lift = (sum(screenshot()) - baseline) / (lit * 3)
                return lift if lift > 3 else None

            lift = wait_for(brighter, "synthetic PCM did not brighten the Wayland surface", timeout=4)
            assert player.wait(timeout=6) == 0
        wait_for(lambda: screenshot() == silent, "lighting did not return to exact silence", timeout=5)
    print(f"virtual sink PCM: live Wayland brightened +{lift:.2f} RGB out of 255, then returned to exact silence", flush=True)


def app_routing_checks(root):
    args = ("--freeze-at", "650", "--finish", "matte")
    with app(*args) as (_, ready, _):
        ready()
        silent = screenshot()
        assert sum(silent) > 10000 and silent == screenshot()
    lit = sum(any(silent[i:i + 3]) for i in range(0, len(silent), 3))
    baseline = sum(silent)

    @contextlib.contextmanager
    def launch(label, name, env):
        capture = ("--audio", "--audio-app", name) if name is not None else ()
        with app(*args, *capture, extra=env) as (child, ready, logs):
            ready()

            def frame():
                assert child.poll() is None, (label, logs())
                assert not children(child.pid), "native app capture must not spawn audio tools"
                return screenshot()

            def loud():
                lift = (sum(frame()) - baseline) / (lit * 3)
                return f'+{lift:.2f} RGB' if lift > 3 else None

            client = SimpleNamespace(quiet=lambda: frame() == silent, loud=loud)
            yield client
            child.terminate()
            assert child.wait(timeout=5) == 0, logs()
            stderr = logs()
            client.logs = lambda: stderr

    evidence = os.getenv("PAPERPIPES_APP_EVIDENCE")
    app_capture_fixture.verify(root / "native", os.environ, launch, evidence=Path(evidence) if evidence else None)


def missing_checks(root):
    path = root / "helpers"
    path.mkdir()
    with app("--audio", path=path, inherit_ignored_sigchld=True) as (child, ready, logs):
        ready()
        assert b"WpctlNotFound" in logs() and children(child.pid) == [], logs()
        child.terminate()
        assert child.wait(timeout=5) == 0, logs()
    print("inherited SIGCHLD=SIG_IGN, missing wpctl: 0 children, 0 zombies, exit 0", flush=True)
    (path / "wpctl").symlink_to(shutil.which("wpctl"))
    with app("--audio", path=path, inherit_ignored_sigchld=True) as (child, ready, logs):
        ready()
        wait_for(lambda: b"continuing without audio" in logs() and children(child.pid) == [], "reap missing pw-record")
        assert b"capture unavailable" not in logs(), logs()
        child.terminate()
        assert child.wait(timeout=5) == 0, logs()
    print("inherited SIGCHLD=SIG_IGN, missing pw-record: 0 children, 0 zombies, exit 0", flush=True)
    return path


def live_control_checks(sink):
    def expect(reader, line, logs):
        assert select.select([reader], [], [], 5)[0], logs()[-2000:]
        actual = reader.readline()
        assert actual == line, (actual, line)

    with app("--audio", "--freeze-at", "650", managed=True, wayland_debug=True) as (child, ready, logs):
        reader = ready()
        pid = wait_for(lambda: capture_pid(child, logs), "recorder before live STYLE")
        initial_links = wait_for(lambda: pair(pid), "monitor before live STYLE")
        assert all(n == sink for n, _, _ in initial_links)
        original = screenshot()
        changed = []
        for command, reply in (
            (b"STYLE 1 theme=sunset camera=orbit finish=metallic speed=2.0 pipes=4 joints=teapot\n", b"OK 1\n"),
            (b"RESET 2 seed=42\n", b"OK 2\n"),
            (b"STYLE 3 speed=99\n", b"ERR 3 InvalidSpeed\n"),
        ):
            previous = screenshot()
            child.stdin.write(command)
            child.stdin.flush()
            expect(reader, reply, logs)
            if reply.startswith(b"OK"):
                def different():
                    scene = screenshot()
                    assert sum(scene) > 10000, "live control showed a blank frame"
                    return scene if scene != previous else None

                scene = wait_for(different, "live command did not draw a new frame")
                changed.append(sum(any(a != b for a, b in zip(scene[i:i+3], previous[i:i+3]))
                                   for i in range(0, len(scene), 3)))
                assert scene != original
            else:
                time.sleep(0.12)
                assert screenshot() == previous, "invalid STYLE partially changed the scene"
            assert child.poll() is None and capture_pid(child, logs) == pid and pair(pid) == initial_links
            print(f"live control: {reply.decode().strip()}", flush=True)

        # The existing layer and buffers are retained; no NULL-buffer commit
        # can withdraw the surface while a style is being swapped.
        trace = logs()
        assert trace.count(b".get_layer_surface(") == 1
        assert not re.search(rb"wl_surface[@#]\d+\.attach\((?:nil|null|\(nil\))", trace, re.I)
        child.stdin.write(b"STYLE 4 " + b"x" * 8192 + b"\nSTYLE 5 speed=.25\nRESET 6\nSTYLE 7")
        child.stdin.close()
        for line in (b"ERR 4 LineTooLong\n", b"OK 5\n", b"OK 6\n", b""):
            expect(reader, line, logs)
        assert child.wait(timeout=5) == 0 and not Path(f"/proc/{pid}").exists()
        print(f"live control: PID {child.pid}, recorder PID {pid} and stereo links unchanged; "
              f"{changed} changed pixels; one layer, no detach; ordered EOF exit 0", flush=True)

    with app("--freeze-at", "650", managed=True) as (child, ready, _):
        reader = ready()
        assert fcntl.fcntl(reader, fcntl.F_SETPIPE_SZ, 4096) == 4096
        child.stdin.write((b"STYLE " + b"1" * 3000 + b"\n") * 2)
        begin = time.monotonic()
        child.stdin.close()
        assert child.wait(timeout=5) == 0
        elapsed = time.monotonic() - begin
        assert 1.8 < elapsed < 3.5, elapsed
        assert reader.read() == b"OK " + b"1" * 3000 + b"\n"
        print(f"live control: backpressured EOF exited 0 in {elapsed:.3f}s", flush=True)


def half_close_check():
    parent, renderer = socket.socketpair()
    with parent, renderer, app("--freeze-at", "650", managed=True, stdin=renderer) as (child, ready, _):
        renderer.close()
        reader = ready()
        assert fcntl.fcntl(reader, fcntl.F_SETPIPE_SZ, 4096) == 4096
        # One 4096-byte reply fills the pipe exactly. The 4079-byte command
        # leaves room for the next two commands in the same 512-byte read:
        # one queues a blocked reply, and the other remains buffered.
        seq = b"1" * (4096 - len(b"ERR  UnknownCommand\n"))
        parent.sendall(b"X " + seq + b"\nSTYLE 2\nSTYLE 3\n")
        wait_for(lambda: struct.unpack("i", fcntl.ioctl(reader, termios.FIONREAD, b"\0" * 4))[0] == 4096,
                 "first reply did not fill the status pipe")
        begin = time.monotonic()
        parent.shutdown(socket.SHUT_WR)
        assert child.wait(timeout=4) == 0
        elapsed = time.monotonic() - begin
        assert 1.8 < elapsed < 3.5, elapsed
        assert reader.read() == b"ERR " + seq + b" UnknownCommand\n"
        print(f"live control: socket SHUT_WR with buffered commands and full 4096-byte status pipe exited 0 in {elapsed:.3f}s", flush=True)


def wayland_frame_times(log):
    tags = re.findall(rb"\[\s*([\d:.]+)\][^\n]*wl_surface[@#]\d+\.attach\(wl_buffer", log)
    times = []
    for tag in tags:
        fields = tag.split(b":")
        # libwayland uses either millisecond timestamps or HH:MM:SS.ffffff.
        if len(fields) == 1:
            times.append(float(fields[0]))
        else:
            hours, minutes, seconds = map(float, fields)
            times.append((hours * 3600 + minutes * 60 + seconds) * 1000)
    return times


def low_fps_check(root, path):
    start, done = root / "send-pcm", root / "pcm-written"
    recorder = path / "pw-record"
    # 300 timed packets of 480 stereo s16 frames (exactly 3 s, 576,000 B).
    # Blocking writes make backpressure observable in the recorded elapsed time.
    recorder.write_text(f"""#!{sys.executable}
import math, os, struct, time
from pathlib import Path
while not Path({str(start)!r}).exists():
    time.sleep(0.01)
begin = time.monotonic()
for packet in range(300):
    pcm = b''.join(struct.pack('<hh', s, s) for s in (
        int(16000 * math.sin(2 * math.pi * 55 * i / 48000))
        for i in range(packet * 480, (packet + 1) * 480)))
    assert os.write(1, pcm) == 1920
    time.sleep(max(0, begin + (packet + 1) / 100 - time.monotonic()))
Path({str(done)!r}).write_text(f'{{os.getpid()}} {{time.monotonic() - begin}}')
os.close(1)
time.sleep(30)  # EOF must retire this child even though the process is still alive.
""")
    recorder.chmod(0o755)
    with app("--audio", "--frame-rate", "1", "--freeze-at", "650", "--finish", "matte",
             path=path, inherit_ignored_sigchld=True, wayland_debug=True) as (child, ready, logs):
        ready()
        silent = screenshot()
        # Let startup configures settle before measuring audio-driven frames.
        # The compositor can configure the layer again after its first commit.
        time.sleep(0.25)
        assert sum(silent) > 10000 and silent == screenshot()
        startup_frames = wayland_frame_times(logs())
        assert startup_frames
        start.touch()
        wait_for(lambda: sum(screenshot()) > sum(silent) + 30000, "no reactive frame at 1 FPS", timeout=2)
        wait_for(lambda: done.exists() and done.stat().st_size, "1 FPS backpressured PCM producer", timeout=5)
        pid, span = done.read_text().split()
        assert 3 <= float(span) < 3.5, (span, logs()[-3000:])
        wait_for(lambda: b"PipeWire capture stopped" in logs() and not children(child.pid), "recorder EOF did not reap child")
        assert not Path(f"/proc/{pid}").exists()
        wait_for(lambda: screenshot() == silent, "1 FPS frozen frame did not clear after EOF", timeout=2)
        frames = wayland_frame_times(logs())[len(startup_frames) - 1:]
        gaps = [(b - a) % 86400000 for a, b in zip(frames, frames[1:])]
        assert len(frames) >= 3 and min(gaps) >= 995, (frames, logs()[-3000:])
        child.terminate()
        assert child.wait(timeout=5) == 0, logs()
    recorder.unlink()
    print(f"1 FPS: drained 576,000 PCM bytes in {float(span):.3f}s; {len(frames)} commits, "
          f"minimum gap {min(gaps):.2f} ms; inherited SIGCHLD=SIG_IGN recorder EOF reaped, exact silence, exit 0", flush=True)


def await_death(pid):
    def dead():
        child, status = os.waitpid(pid, os.WNOHANG)
        return (status,) if child else None

    status, = wait_for(dead, f"orphaned helper {pid} was not killed")
    assert os.WIFSIGNALED(status) and os.WTERMSIG(status) == signal.SIGKILL, status


def lifecycle_checks(path):
    # Adopt deliberately orphaned helpers so this fixture can reap them even
    # on systems with a PID 1 that does not clean up children promptly.
    libc = ctypes.CDLL(None, use_errno=True)
    assert libc.prctl(36, 1, 0, 0, 0) == 0, ctypes.get_errno()  # PR_SET_CHILD_SUBREAPER
    with app("--audio") as (child, ready, logs):
        ready()
        pid = wait_for(lambda: capture_pid(child, logs), "real pw-record before parent death")
        child.kill()
        assert child.wait(timeout=5) == -signal.SIGKILL
        await_death(pid)
    print("parent SIGKILL: pw-record received SIGKILL and was reaped", flush=True)

    # Real pw-record can install its own mask after exec. Use a helper that
    # leaves its inherited mask unchanged to test what the app passes down.
    recorder = path / "pw-record"
    sleeper = f'#!{shutil.which("bash")}\nexec {shutil.which("sleep")} 30\n'
    recorder.write_text(sleeper)
    recorder.chmod(0o755)
    with app("--audio", path=path, inherit_ignored_sigchld=True) as (child, ready, _):
        ready()
        pid = wait_for(lambda: helper_pid(child.pid, "sleep"), "pw-record with inherited mask")
        assert child_mask(pid) == 0
        child.terminate()
        assert child.wait(timeout=5) == 0 and not Path(f"/proc/{pid}").exists()
    print("inherited SIGCHLD=SIG_IGN: pw-record signal mask 0; normal exit reaped it", flush=True)

    wpctl = path / "wpctl"
    wpctl.unlink()
    wpctl.write_text(sleeper)
    wpctl.chmod(0o755)
    start = time.monotonic()
    with app("--audio", path=path, inherit_ignored_sigchld=True) as (child, ready, logs):
        pid = wait_for(lambda: helper_pid(child.pid, "sleep"), "hung wpctl")
        assert child_mask(pid) == 0
        wait_for(lambda: b"WpctlTimeout" in logs(), "wpctl timeout", timeout=5)
        elapsed = time.monotonic() - start
        ready()
        assert 1.9 <= elapsed < 3 and children(child.pid) == [], (elapsed, logs())
        child.terminate()
        assert child.wait(timeout=5) == 0, logs()
    print(f"inherited SIGCHLD=SIG_IGN, hung wpctl: {elapsed:.3f}s timeout; signal mask 0, 0 children, exit 0", flush=True)
    with app("--audio", path=path) as (child, _, logs):
        pid = wait_for(lambda: helper_pid(child.pid, "sleep"), "wpctl before shutdown")
        child.terminate()
        assert child.wait(timeout=1.5) == 0 and not Path(f"/proc/{pid}").exists(), logs()
    print("SIGTERM during wpctl lookup: exit 0, helper reaped before timeout", flush=True)
    with app("--audio", path=path) as (child, _, _):
        pid = wait_for(lambda: helper_pid(child.pid, "sleep"), "wpctl before parent death")
        child.kill()
        assert child.wait(timeout=5) == -signal.SIGKILL
        await_death(pid)
    print("parent SIGKILL: wpctl received SIGKILL and was reaped", flush=True)


def interrupt(*_):
    raise KeyboardInterrupt


def policy_ready():
    try:
        return "Settings" in call("wpctl", "status")
    except sp.CalledProcessError:
        return False


def compositor_ready(root):
    return next((p for p in root.glob("wayland-*") if p.is_socket()), None)


signal.signal(signal.SIGTERM, interrupt)
with tempfile.TemporaryDirectory(prefix="pp-pw-") as tmp:
    root = Path(tmp)
    for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK", "I3SOCK",
                "PIPEWIRE_CONFIG_DIR", "WIREPLUMBER_CONFIG_DIR", "PIPEWIRE_REMOTE", "PULSE_SERVER"):
        os.environ.pop(key, None)
    os.environ.update(HOME=tmp, XDG_RUNTIME_DIR=tmp, XDG_CONFIG_HOME=tmp, XDG_CACHE_HOME=tmp,
                      XDG_DATA_HOME=tmp, XDG_STATE_HOME=tmp, PIPEWIRE_RUNTIME_DIR=tmp,
                      PIPEWIRE_CORE="pipewire-0", GIO_USE_VFS="local", LIBGL_ALWAYS_SOFTWARE="1",
                      WLR_BACKENDS="headless", WLR_HEADLESS_OUTPUTS="1", WLR_RENDERER="pixman")
    config = root / "sway.conf"
    config.write_text("xwayland disable\noutput * mode 640x360\n")
    with process("sway", "-c", config), process("pipewire"):
        wayland = wait_for(lambda: compositor_ready(root), "private Sway socket")
        os.environ["WAYLAND_DISPLAY"] = wayland.name
        wait_for(lambda: (root / "pipewire-0").is_socket(), "private PipeWire socket")
        # Policy only: no device discovery and no physical microphone or sink.
        with process("wireplumber", "--profile=policy"):
            wait_for(policy_ready, "WirePlumber policy")
            sink = create("pp.sink", "Audio/Sink")
            mic = create("pp.mic", "Audio/Source/Virtual")
            call("wpctl", "set-default", str(sink))
            call("wpctl", "set-default", str(mic))
            silent_checks(root)
            routing_checks(sink, mic)
            sink = create("pp.sink", "Audio/Sink")
            call("wpctl", "set-default", str(sink))
            visual_checks(root, sink)
            app_routing_checks(root)
            live_control_checks(sink)
            half_close_check()
            path = missing_checks(root)
            low_fps_check(root, path)
            lifecycle_checks(path)
print("Private PipeWire verification passed", flush=True)
