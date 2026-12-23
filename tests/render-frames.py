# SPDX-License-Identifier: GPL-3.0-only
"""Exercise offline rendering, recovery, and FFmpeg with no desktop session."""
import hashlib
import json
import math
import os
from pathlib import Path
import re
import select
import signal
import struct
import subprocess as sp
import sys
import tempfile
import wave

BIN = str(Path(sys.argv[1]).resolve())
ENV = dict(os.environ, LIBGL_ALWAYS_SOFTWARE="1", XDG_RUNTIME_DIR="/nonexistent-paperpipes")
for key in ("DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "PIPEWIRE_REMOTE", "PULSE_SERVER"):
    ENV.pop(key, None)


def run(*args, **kwargs):
    return sp.run(args, env=ENV, timeout=30, check=True, **kwargs)


def png(path, joint):
    with path.open("wb") as output:
        run(BIN, "--joints", joint, "--theme", "everforest", "--finish", "matte", "--camera", "orbit",
            "--seed", "7", "--export-still-png", "1280", "720", stdout=output, stderr=sp.DEVNULL)
    return run("magick", path, "-depth", "8", "rgba:-", stdout=sp.PIPE).stdout


def kick_fixture(path):
    """The first hit lasts 8 ms and fits entirely between 30 FPS ticks."""
    with wave.open(str(path), "wb") as wav:
        wav.setparams((2, 2, 48000, 0, "NONE", "not compressed"))
        data = bytearray()
        for i in range(96000):
            t = i / 48000
            short = t - 0.042
            start = max((p for p in (0.25, 0.70, 1.15, 1.60) if p <= t), default=-1)
            phase = t - start
            sample = int(30000 * (math.sin(2 * math.pi * 60 * short) if 0 <= short < 0.008 else
                                   min(1, phase / 0.008) * math.exp(-phase / 0.055) * math.sin(2 * math.pi * 60 * phase)))
            if start < 0 and not 0 <= short < 0.008:
                sample = 0
            data.extend(struct.pack("<hh", sample, -sample))
        wav.writeframes(data)


def renderer_checks(root, wav):
    path = root / "calls.log"
    geometry = ("--render-frames", "97x65", "--fps", "30", "--seed", "7", "--no-msaa")
    stream = run("strace", "--kill-on-exit", "-f", "-e", "trace=execve,connect", "-o", path,
                 BIN, *geometry, "--audio-wav", wav, capture_output=True).stdout
    trace = path.read_text()
    assert "execve(" in trace and not re.search(r"(?:wayland-|pipewire-|pw-record|wpctl)", trace)
    header, _, video = stream.partition(b"\n")
    assert header == b"paperpipes-render/1 97 65 30 60 rgba8"
    size = 97 * 65 * 4
    assert len(video) == 60 * size
    assert len({hashlib.sha256(video[i:i+size]).digest() for i in range(0, len(video), size)}) == 60
    assert video == run(BIN, *geometry, "--audio-wav", wav, "--raw-rgba", capture_output=True).stdout
    silent = run(BIN, *geometry, "--duration", "0.1", "--raw-rgba", capture_output=True).stdout
    assert len(silent) == size * 3 and video[:size] == silent[:size]
    amplitude = sum(video[size:2*size]) - sum(silent[size:2*size])
    assert amplitude > 100, amplitude
    trimmed = run(BIN, *geometry, "--audio-wav", wav, "--duration", "0.035", "--raw-rgba", capture_output=True).stdout
    assert trimmed == silent[:2*size], "the last partial frame used samples past --duration"
    still = run(BIN, "--seed", "7", "--no-msaa", "--freeze-at", "0", "--export-still-png", "97", "65",
                capture_output=True).stdout
    first = run("magick", "png:-", "-depth", "8", "rgba:-", input=still, stdout=sp.PIPE).stdout
    assert video[:size] == first
    print(f"{header.decode()}: {len(video)} bytes, 60 distinct frames, byte-identical raw replay, "
          f"first frame matches PNG, 8 ms anti-phase hit lifted RGB sum by {amplitude}, partial-frame trim exact; "
          "no Wayland/PipeWire calls")

    for sig in (None, signal.SIGPIPE):
        with sp.Popen([BIN, *geometry], env=ENV, stdout=sp.PIPE, stderr=sp.DEVNULL) as child:
            try:
                assert select.select([child.stdout], [], [], 5)[0]
                assert child.stdout.readline() == b"paperpipes-render/1 97 65 30 150 rgba8\n"
                if sig is None:
                    child.stdout.close()
                else:
                    child.send_signal(sig)
                assert child.wait(timeout=5) == 0
            finally:
                if child.poll() is None:
                    child.kill()
            print(f"offline {'closed reader' if sig is None else sig.name}: exit 0")
    fifo = root / "not-a-file.wav"
    os.mkfifo(fifo)
    bad = sp.run([BIN, *geometry, "--audio-wav", fifo], env=ENV, timeout=5, capture_output=True)
    assert bad.returncode != 0 and bad.stdout == b"" and b"WavNotRegularFile" in bad.stderr
    with open("/dev/full", "wb") as full:
        bad = sp.run([BIN, *geometry, "--duration", "0.01"], env=ENV, timeout=5, stdout=full, stderr=sp.PIPE)
        assert bad.returncode != 0 and b"NoSpaceLeft" in bad.stderr
    print("offline FIFO rejected without a header; /dev/full is a write error")


def ffmpeg_check(wav, mp4):
    with sp.Popen([BIN, "--render-frames", "320x180", "--fps", "30", "--audio-wav", wav,
                   "--theme", "everforest", "--joints", "teapot", "--camera", "orbit", "--raw-rgba"],
                  stdout=sp.PIPE, env=ENV) as render:
        try:
            run("ffmpeg", "-v", "error", "-y", "-f", "rawvideo", "-pixel_format", "rgba", "-video_size", "320x180",
                "-framerate", "30", "-i", "-", "-i", wav, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac",
                "-shortest", mp4, stdin=render.stdout)
            assert render.wait(timeout=5) == 0
        finally:
            if render.poll() is None:
                render.kill()
    probe = json.loads(run("ffprobe", "-v", "error", "-count_frames", "-show_streams", "-show_format", "-of", "json", mp4,
                           stdout=sp.PIPE).stdout)
    vid, aud = probe["streams"]
    assert (vid["codec_name"], vid["width"], vid["height"], vid["r_frame_rate"], vid["nb_read_frames"]) == ("h264", 320, 180, "30/1", "60")
    assert aud["codec_name"] == "aac" and aud["sample_rate"] == "48000" and aud["channels"] == 2
    assert float(probe["format"]["duration"]) == float(vid["duration"]) == float(aud["duration"]) == 2.0
    run("ffmpeg", "-v", "error", "-xerror", "-i", mp4, "-map", "0:v", "-map", "0:a", "-f", "null", "-")
    print(f"FFmpeg decoded {vid['nb_read_frames']} H.264 frames, {aud['nb_read_frames']} AAC frames, 320×180 at 30 FPS, "
          f"{probe['format']['duration']}s, {mp4.stat().st_size} bytes")


def check(root):
    teapot, mixed = root / "teapot.png", root / "mixed.png"
    a, b = png(teapot, "teapot"), png(mixed, "mixed")
    assert len(a) == len(b) == 1280 * 720 * 4 and set(a[3::4]) == set(b[3::4]) == {255}
    lit = sum(bool(r or g or b) for r, g, b in zip(a[0::4], a[1::4], a[2::4]))
    changed = sum(x != y for x, y in zip(struct.iter_unpack("I", a), struct.iter_unpack("I", b)))
    assert lit > 10000 and changed > 1000
    print(f"seed 7 teapot PNG: {lit} lit pixels, {changed} differ from mixed; SHA-256 {hashlib.sha256(teapot.read_bytes()).hexdigest()}")
    wav = root / "2s-kick.wav"
    kick_fixture(wav)
    renderer_checks(root, wav)
    ffmpeg_check(wav, root / "pipes.mp4")


if len(sys.argv) > 2:
    root = Path(sys.argv[2]).resolve()
    root.mkdir(parents=True, exist_ok=True)
    check(root)
else:
    with tempfile.TemporaryDirectory(prefix="pp-offline-") as temp:
        check(Path(temp))
