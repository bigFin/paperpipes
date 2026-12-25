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
ENV["LIBGL_ALWAYS_SOFTWARE"] = "1"
SPEC = ("--theme", "everforest", "--joints", "mixed", "--seed", "7",
        "--speed", "1.5", "--pipe-count", "4")
HEADER = b"paperpipes-live/1 384 216 rgba8\n"
FRAME_SIZE = 384 * 216 * 4
THEMES = ("classic", "jade", "everforest", "cyber", "copper", "mono", "nord", "sunset")
CAMERAS = ("static", "orbit", "drift")
FINISHES = ("glossy", "matte", "metallic")


def run(*args, binary=BIN):
    return sp.run([binary, *args], env=ENV, capture_output=True, check=True, timeout=20).stdout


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
    for theme in THEMES:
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


def test_still_matrix():
    digests, populations = set(), []
    for theme in THEMES:
        for camera in CAMERAS:
            for finish in FINISHES:
                png = run("--seed", "7", "--theme", theme, "--joints", "mixed",
                          "--camera", camera, "--finish", finish,
                          "--export-still-png", "192", "108")
                rgba = png_rgba(png)
                assert len(rgba) == 192 * 108 * 4
                lit = lit_pixels(rgba)
                digest = hashlib.sha256(rgba).digest()
                assert lit > 100 and digest not in digests, (theme, camera, finish, lit)
                digests.add(digest)
                populations.append(lit)
    print(f"{len(digests)} distinct nonblank stills (8 themes × 3 cameras × 3 finishes); "
          f"lit pixels {min(populations)}–{max(populations)}")


def test_baseline(baseline):
    for name, theme in (("default", ()), ("classic", ("--theme", "classic")),
                        ("jade", ("--theme", "jade")), ("mixed", ("--joints", "mixed")),
                        ("jade mixed", ("--theme", "jade", "--joints", "mixed"))):
        for mode, args in (("4x MSAA", ("--export-still-png", "640", "360")),
                           ("no MSAA", ("--no-msaa", "--freeze-at", "839", "--export-still-png", "271", "401"))):
            flags = ("--seed", "2", *theme, *args)
            candidate, original = run(*flags), run(*flags, binary=baseline)
            assert candidate == original, (name, mode)
            explicit = run(*flags, "--camera", "static", "--finish", "glossy")
            assert explicit == original, (name, mode, "explicit defaults")
            print(f"baseline {name:7} {mode}: {len(original):6d} identical PNG bytes; "
                  f"SHA-256 {hashlib.sha256(original).hexdigest()}")
        stream = ("--seed", "2", *theme, "--preview-live", "--frames", "6")
        candidate, original = run(*stream), run(*stream, binary=baseline)
        assert candidate == original and len(frames(candidate, 384, 216, 6)) == 6
        print(f"baseline {name:7} preview: {len(candidate)} identical bytes across 6 frames; "
              f"SHA-256 {hashlib.sha256(candidate).hexdigest()}")


def frames(data, width, height, count):
    header = f"paperpipes-live/1 {width} {height} rgba8\n".encode()
    size = width * height * 4
    assert data.startswith(header) and len(data) == len(header) + count * size
    return [data[i:i + size] for i in range(len(header), len(data), size)]


def test_preview_controls():
    width, height = 256, 145
    opts = ("--theme", "nord", "--seed", "7", "--no-msaa", "--pipe-count", "4")
    hashes = set()
    for camera in CAMERAS:
        for finish in FINISHES:
            style = (*opts, "--camera", camera, "--finish", finish)
            data = run("--preview-live", *style, "--width", str(width), "--height", str(height),
                       "--fps", "12", "--frames", "3")
            images = frames(data, width, height, 3)
            assert min(map(lit_pixels, images)) > 20 and len(set(images)) == 3, (camera, finish)
            still = run(*style, "--freeze-at", "0", "--export-still-png", str(width), str(height))
            assert images[0] == png_rgba(still), (camera, finish)
            hashes.add(hashlib.sha256(images[0]).digest())
    assert len(hashes) == 9
    print("9 distinct camera/finish previews: 3 nonblank frames each; all 9 initial frames match their PNG")


def test_crystal_glow_parity():
    w, h, count = 97, 65, 21
    still = ("--export-still-png", str(w), str(h))
    style = ("--seed", "7", "--theme", "vapor", "--joints", "crystal", "--camera",
             "orbit", "--camera-speed", "3.1", "--speed", "1.5", "--pipe-radius", "1.75")
    for mode in ((), ("--no-msaa", "--wireframe", "--test-beat")):
        flags = (*style, *mode, "--glow")
        preview = frames(run("--preview-live", "--width", str(w), "--height", str(h),
                             "--fps", "25", "--frames", str(count), *flags), w, h, count)
        offline = run("--render-frames", f"{w}x{h}", "--fps", "25", "--duration", "0.81",
                      "--raw-rgba", *flags)
        assert b"".join(preview) == offline, mode  # Fractional growth ticks land on integers at frames 5, 10, …
        assert min(map(lit_pixels, preview)) > 20 and len(set(preview)) == count
        assert preview[0] == png_rgba(run(*still, "--freeze-at", "0", *flags))
        unlit = png_rgba(run(*still, "--freeze-at", "0", *style, *mode))
        assert lit_pixels(preview[0]) > lit_pixels(unlit), "glow should spread beyond the geometry"
        print(f"crystal/glow {mode or 'solid MSAA'}: {count} distinct frames match offline byte-for-byte, first matches PNG")

    def scene(joints, radius, theme="vapor", *extra):
        return png_rgba(run(*still, "--seed", "7", "--freeze-at", "1000", "--no-msaa",
                            "--theme", theme, "--joints", joints, "--pipe-radius", radius, *extra))

    thin, thick = scene("crystal", "0.5"), scene("crystal", "2")
    assert lit_pixels(thick) > lit_pixels(thin) and scene("classic", "2") != thick
    halo_vapor = scene("crystal", "2", "vapor", "--glow")
    halo_cyber = scene("crystal", "2", "cyber", "--glow")
    assert lit_pixels(halo_vapor) > lit_pixels(thick) and halo_vapor != halo_cyber
    print(f"crystal radius endpoints: {lit_pixels(thin)} vs {lit_pixels(thick)} lit pixels; vapor glow: {lit_pixels(halo_vapor)}")

    controls = ("--seed", "7", "--joints", "crystal", "--no-msaa", "--render-frames", f"{w}x{h}",
                "--fps", "25", "--duration", "0.81", "--raw-rgba")
    for camera in CAMERAS:
        slow, fast = (run(*controls, "--camera", camera, "--camera-speed", rate) for rate in ("0.25", "4"))
        assert slow[:w * h * 4] == fast[:w * h * 4], camera
        assert (slow == fast) == (camera == "static"), camera
    print("camera-speed endpoints preserve opening poses and change only moving-camera streams")


def test_gear_pulse_and_themes():
    listed = run("--list-themes").decode().splitlines()
    assert listed == [
        "classic", "jade", "everforest", "cyber", "copper", "mono", "nord", "sunset",
        "tokyo", "amber", "vapor", "aurora", "catppuccin", "gruvbox", "dracula", "rosepine",
    ], listed
    for bad in (("--list-themes", "--list-themes"), ("--list-themes", "--theme", "tokyo"),
                ("--theme", "tokyo", "--list-themes"), ("--no-msaa", "--list-themes")):
        res = sp.run([BIN, *bad], env=ENV, capture_output=True, timeout=10)
        assert res.returncode == 2 and res.stdout == b"" and b"ConflictingListThemesOptions" in res.stderr, bad

    for cw, ch in ((640, 360), (360, 640)):
        for cam in CAMERAS:
            edge_rgba = png_rgba(run("--seed", "0", "--joints", "gear", "--pipe-radius", "2",
                                     "--camera", cam, "--freeze-at", "74",
                                     "--export-still-png", str(cw), str(ch)))
            assert lit_pixels(edge_rgba) > 1000
            stride = cw * 4
            top = edge_rgba[:stride]
            bottom = edge_rgba[(ch - 1) * stride:]
            left = b"".join(edge_rgba[y * stride:y * stride + 3] for y in range(ch))
            right = b"".join(edge_rgba[(y + 1) * stride - 4:(y + 1) * stride - 1] for y in range(ch))
            assert not any(top[:cw * 4:4]) and not any(top[1:cw * 4:4]) and not any(top[2:cw * 4:4]), (cw, ch, cam, "top")
            assert not any(bottom[:cw * 4:4]) and not any(bottom[1:cw * 4:4]) and not any(bottom[2:cw * 4:4]), (cw, ch, cam, "bottom")
            assert not any(left) and not any(right), (cw, ch, cam, "sides")
    w, h, count = 97, 65, 12
    base = ("--seed", "7", "--theme", "tokyo", "--joints", "gear", "--camera", "orbit", "--no-msaa")
    clean = run("--render-frames", f"{w}x{h}", "--fps", "30", "--duration", "0.4", "--raw-rgba", *base)
    zero = run("--render-frames", f"{w}x{h}", "--fps", "30", "--duration", "0.4", "--raw-rgba", *base, "--pulse", "0.0")
    assert clean == zero, "pulse 0.0 must preserve existing render byte-for-byte"
    pulsed = run("--render-frames", f"{w}x{h}", "--fps", "30", "--duration", "0.4", "--raw-rgba", *base, "--pulse", "1.2")
    preview = frames(run("--preview-live", "--width", str(w), "--height", str(h), "--fps", "30",
                         "--frames", str(count), *base, "--pulse", "1.2"), w, h, count)
    assert b"".join(preview) == pulsed and pulsed != clean
    assert preview[0] == png_rgba(run("--export-still-png", str(w), str(h), "--freeze-at", "0", *base, "--pulse", "1.2"))
    beat_pulsed = run("--render-frames", f"{w}x{h}", "--fps", "30", "--duration", "0.4", "--raw-rgba",
                      *base, "--pulse", "1.2", "--test-beat")
    assert sum(pulsed) > sum(clean) and sum(beat_pulsed[:w * h * 4]) > sum(pulsed[:w * h * 4])

    means = set()
    for theme in ("catppuccin", "gruvbox", "dracula", "rosepine"):
        rgba = png_rgba(run("--seed", "7", "--theme", theme, "--joints", "gear", "--pulse", "1.2",
                            "--export-still-png", "160", "90"))
        assert lit_pixels(rgba) > 100
        means.add(tuple(sum(rgba[i::4]) for i in range(3)))
    assert len(means) == 4
    print(f"list-themes (16), gear+tokyo+pulse 1.2 parity, pulse 0.0 identity, and 4 new curated themes verified")


def test_beat():
    width, height, count = 192, 108, 32
    style = (*SPEC, "--camera", "static", "--finish", "matte")
    stream = ("--preview-live", *style, "--width", str(width), "--height", str(height),
              "--fps", "60", "--frames", str(count))
    silent = frames(run(*stream), width, height, count)
    beat_bytes = run(*stream, "--test-beat")
    assert beat_bytes == run(*stream, "--test-beat")
    beat = frames(beat_bytes, width, height, count)

    def lifts(reference, reactive):
        lit = lit_pixels(reference)
        assert lit > 20 and lit_pixels(reactive) == lit, "geometry differs between audio modes"
        delta = sum(sum(reactive[i::4]) - sum(reference[i::4]) for i in range(3))
        return delta / (lit * 3)

    first, trough, second = (lifts(silent[i], beat[i]) for i in (0, 20, 29))
    assert min(first, second) > 5 and min(first, second) > 3 * trough, (first, trough, second)
    still = ("--export-still-png", str(width), str(height), *style)
    still_lift = lifts(png_rgba(run(*still)), png_rgba(run(*still, "--test-beat")))
    assert still_lift > 5, still_lift
    print(f"124 BPM mean RGB lift on lit pixels: first kick +{first:.2f}, trough +{trough:.2f}, "
          f"second kick +{second:.2f}; still kick +{still_lift:.2f} (out of 255); 32 frames replay identically")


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
    test_still_matrix()
    if len(sys.argv) > 2:
        test_baseline(Path(sys.argv[2]).resolve())
    test_preview_controls()
    test_crystal_glow_parity()
    test_gear_pulse_and_themes()
    test_beat()
    test_stream()
    test_orientation_and_pace()
    test_shutdown()
