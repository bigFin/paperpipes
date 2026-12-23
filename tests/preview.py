# SPDX-License-Identifier: GPL-3.0-only
"""Exercise the real headless EGL renderer and stdout wire protocol."""

from array import array
import fcntl
import hashlib
import os
from pathlib import Path
import select
import signal
import subprocess as sp
import sys
import tempfile
import termios
import time


BIN = str(Path(sys.argv[1]).resolve())
ENV = dict(os.environ)
for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET"):
    ENV.pop(key, None)
SPEC = ("--theme", "everforest", "--joints", "mixed", "--seed", "7",
        "--speed", "1.5", "--pipe-count", "4")
HEADER = b"paperpipes-live/1 384 216 rgba8\n"
FRAME_SIZE = 384 * 216 * 4


def run(*args):
    return sp.run([BIN, *args], env=ENV, capture_output=True, check=True, timeout=20).stdout


def read_exact(stream, size):
    chunks = []
    deadline = time.monotonic() + 10
    while size:
        wait = max(0, deadline - time.monotonic())
        assert select.select([stream], [], [], wait)[0], "timed out waiting for stdout"
        data = os.read(stream.fileno(), size)
        assert data, "premature EOF"
        chunks.append(data)
        size -= len(data)
    return b"".join(chunks)


def lit_pixels(rgba):
    assert set(rgba[3::4]) == {255}, "preview and PNG are opaque"
    return sum(bool(r or g or b) for r, g, b in zip(rgba[0::4], rgba[1::4], rgba[2::4]))


def png_rgba(png):
    return sp.check_output(["magick", "png:-", "-depth", "8", "rgba:-"], input=png, timeout=10)


def test_palettes():
    means = set()
    for theme in ("classic", "jade", "everforest", "cyber", "copper", "mono"):
        png = run("--seed", "7", "--theme", theme, "--joints", "mixed",
                  "--export-still-png", "384", "216")
        rgba = png_rgba(png)
        assert len(rgba) == 384 * 216 * 4
        lit = lit_pixels(rgba)
        assert lit > 100, (theme, lit)
        means_rgb = tuple(sum(rgba[i::4]) / (384 * 216) for i in range(3))
        assert means_rgb not in means, (theme, means_rgb)
        means.add(means_rgb)
        print(f"{theme:10} lit={lit:5d}, mean RGB=" + "/".join(f"{m:.4f}" for m in means_rgb))


def test_stream():
    data = run("--preview-live", *SPEC, "--frames", "6")
    assert data.startswith(HEADER), data[:len(HEADER)]
    assert len(data) == len(HEADER) + 6 * FRAME_SIZE
    frames = [data[i:i + FRAME_SIZE] for i in range(len(HEADER), len(data), FRAME_SIZE)]
    lit = [lit_pixels(frame) for frame in frames]
    assert min(lit) > 20 and len(set(frames)) == 6, lit
    assert data == run("--preview-live", *SPEC, "--frames", "6")
    print(f"{HEADER.rstrip().decode()}: 6 × {FRAME_SIZE} bytes; lit={lit}; deterministic replay")
    print("frame SHA-256 prefixes:", " ".join(hashlib.sha256(f).hexdigest()[:12] for f in frames))


def test_orientation_and_pace():
    w, h, fps = 97, 65, 8
    orientation_header = f"paperpipes-live/1 {w} {h} rgba8\n".encode()
    first_still = run(*SPEC, "--no-msaa", "--freeze-at", "0",
                      "--export-still-png", str(w), str(h))
    with sp.Popen([BIN, "--preview-live", *SPEC, "--no-msaa", "--width", str(w),
                   "--height", str(h), "--fps", str(fps), "--frames", "4"],
                  env=ENV, stdout=sp.PIPE, stderr=sp.DEVNULL) as child:
        try:
            assert read_exact(child.stdout, len(orientation_header)) == orientation_header
            first = read_exact(child.stdout, w * h * 4)
            start = time.monotonic()
            for _ in range(3):
                read_exact(child.stdout, w * h * 4)
            span = time.monotonic() - start
            assert span >= 0.30, span  # three intervals of 125 ms, with timer margin
            assert child.wait(timeout=5) == 0 and child.stdout.read() == b""
        finally:
            if child.poll() is None:
                child.kill()
    assert first == png_rgba(first_still)
    assert first != b"".join(
        first[i * w * 4:(i + 1) * w * 4] for i in reversed(range(h)))
    print(f"97x65 odd-size, no-MSAA first frame matches PNG byte-for-byte; 8 FPS span={span:.3f}s")


def test_shutdown():
    for sig in (None, signal.SIGINT, signal.SIGTERM, signal.SIGPIPE):
        with sp.Popen([BIN, "--preview-live", *SPEC], env=ENV, stdout=sp.PIPE,
                      stderr=sp.DEVNULL) as child:
            try:
                assert read_exact(child.stdout, len(HEADER)) == HEADER
                if sig == signal.SIGTERM:
                    frames = [read_exact(child.stdout, FRAME_SIZE) for _ in range(3)]
                    assert len(set(frames)) == 3
                # Verify the producer has filled the pipe before we stop it.
                capacity = fcntl.fcntl(child.stdout, fcntl.F_GETPIPE_SZ)
                pending = array("i", [0])
                deadline = time.monotonic() + 5
                while True:
                    fcntl.ioctl(child.stdout, termios.FIONREAD, pending, True)
                    if pending[0] >= capacity:
                        break
                    assert time.monotonic() < deadline and child.poll() is None, pending[0]
                    time.sleep(0.005)
                if sig is None:
                    child.stdout.close()
                else:
                    child.send_signal(sig)
                assert child.wait(timeout=5) == 0
            finally:
                if child.poll() is None:
                    child.kill()
        print(f"{'closed reader' if sig is None else sig.name} with a full {capacity}-byte pipe: exit 0")

    with open("/dev/full", "wb") as full, tempfile.TemporaryFile() as stderr:
        result = sp.run([BIN, "--preview-live", "--frames", "1"], env=ENV,
                        stdout=full, stderr=stderr, timeout=10)
        assert result.returncode != 0, "unexpected success after write error"
    print(f"/dev/full: exit {result.returncode} (write failure is not a clean stop)")


if __name__ == "__main__":
    test_palettes()
    test_stream()
    test_orientation_and_pace()
    test_shutdown()
