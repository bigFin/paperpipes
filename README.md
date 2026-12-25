# paperpipes

A native Wayland wallpaper and screensaver that grows 3D pipes, with an
offscreen preview stream for launchers such as RunePaper.
It needs Linux, EGL, OpenGL 3.3 Core, and a compositor with `wlr-layer-shell`,
`wl_compositor` v4 and `wl_output` v4. Fractional scaling uses `wp_viewporter`
and `wp_fractional_scale_v1` when available.

```sh
nix build .#default
./result/bin/paperpipes
./result/bin/paperpipes --screensaver --output DP-1 --theme jade --joints mixed
```

By default, every output shows the same scene on the background layer.
`--output NAME` follows a single connector. `--screensaver` selects a
click-through overlay: it does not lock the session, intercept input or
detect idle time. The launcher should stop it on activity. SIGINT and
SIGTERM exit cleanly.

When the compositor closes a layer, the engine releases that surface and
its output proxy without waiting for output removal. It will not reopen
the layer on the same global. Background mode waits for new outputs,
including reconnections. An overlay exits when its last selected layer
closes. Other displays keep their grown scene.

## Managed playback

Pass `--status-fd FD` with an inherited writable descriptor (decimal 3–2147483647),
normally the write end of a pipe. This option cannot be used with
`--export-still-png`, `--preview-live` or `--render-frames`. Read one newline-terminated ASCII event at a time:

- `WAITING_FOR_OUTPUT` means no target is connected after discovery, or the
  last target was removed or closed. In managed mode even an overlay stays
  alive and waits for a new output.
- `READY` means every current target has committed its first rendered frame.
  Targets are all outputs unless `--output NAME` selects one. This reports
  submission, not physical presentation.

An already connected target starts with `READY`, without a waiting event.
Events repeat only when the state changes. Drain the pipe while the engine
runs; closing the reader disables reporting without stopping playback.

Add `--live-control` to update a running Wayland instance through stdin. Send
newline-terminated commands (up to 4096 bytes before the newline), and read
the replies on `--status-fd` alongside the readiness events:

```text
STYLE 1 theme=sunset camera=orbit camera-speed=1.5 finish=metallic speed=2.0 pipes=4 radius=1.25 joints=gear wireframe=on glow=on pulse=1.2
RESET 2 seed=42
STYLE 3 speed=99
```

The replies are `OK 1`, `OK 2`, and `ERR 3 InvalidSpeed`. Sequence numbers
are echoed as written. STYLE applies all supplied keys together or none of
them, and keeps omitted values (`theme`, `joints`, `camera`, `camera-speed`,
`finish`, `speed`, `pipes`, `radius`, `wireframe`, `glow`, `pulse`). `wireframe` and
`glow` accept `on|off`, `true|false`, or `1|0`; `radius` accepts `0.5..2.0`;
`camera-speed` accepts `0.25..4.0`; `pulse` accepts `0.0..2.0`. STYLE preserves the grown route. Changes to
`joints` and `radius` update the visible geometry, while `pipes` changes how
unbuilt sections are scheduled. RESET replans with the supplied seed, or the
current seed if omitted, and honors the configured `--freeze-at`. Neither
command recreates the Wayland surfaces or restarts audio capture. Close stdin
to stop the app; it drains complete commands and replies in order, allowing
up to two seconds after a pipe hangup or socket write-half shutdown so an
unread status pipe cannot hold it open indefinitely. An unterminated final
line is ignored.

## Playback and stills

- `--seed U64` selects a repeatable route. Without it the engine picks a random seed.
- `--frame-rate FPS` caps Wayland playback at 1–1000 frames per second (default 30).
- `--speed 0.25..4.0` scales growth and camera motion (default `1.0`).
- `--camera-speed 0.25..4.0` scales `orbit` and `drift` camera motion
  independently of pipe growth (default `1.0`, multiplying `--speed`).
- `--pipe-radius 0.5..2.0` scales pipe, joint, and ornament thickness without
  changing the seeded walk or framing (default `1.0`).
- `--camera static` keeps the original fixed perspective and is the default
  in all modes. Choose `orbit` for a slow turntable around the lattice
  (80 seconds per turn at normal speed), or `drift` for a gentle 24-second
  float in elevation and direction. Stills and frozen scenes use the
  opening pose of the selected camera.
- `--finish glossy` (default) keeps each theme's original shading. `matte`
  gives the pipes soft ceramic lighting; `metallic` uses sharper reflections
  and more contrast at the edges. Both keep each pipe and fitting's colors.
- `--wireframe` renders the 3D pipe lattice, crystal and gear joints, and Utah Teapots as crisp
  OpenGL wireframe edges with brightened line shading. It works in live
  wallpaper/screensaver mode, `--preview-live`, `--render-frames`,
  `--export-still-png`, and live `STYLE wireframe=on|off` updates.
- `--glow` lights the edges facing away from the camera in the scene's palette
  and spreads that light into a soft halo. It's off by default and skips the
  extra render passes when disabled. It works across
  solid and `--wireframe` modes, all playback/export targets, and live
  `STYLE glow=on|off` updates.
- `--pulse 0.0..2.0` sends luminous energy rings in each pipe's palette colors
  traveling smoothly along the pipe length. It defaults to `0.0`, which skips
  the wave calculation so existing renders stay unchanged when omitted. Audio
  energy and beat kicks boost ring brightness and speed when `--audio`,
  `--beat-clock`, `--audio-wav`, or `--test-beat` is active. It works across
  live Wayland playback, `--preview-live`, `--render-frames`,
  `--export-still-png`, and live `STYLE pulse=...` updates.
- `--pipe-count 1..8` grows up to that many pipes in each batch (default `1`,
  the original sequential growth). Each growth tick adds a starting ball or
  one segment per active pipe. A pipe ends at a dead end or its seeded 110–200
  segment limit. Once the planned pipes fill at least 80% of the lattice, the
  scene dissolves in tiles and the next scene begins. Changing the count
  changes the order of growth, not the seeded routes.
- `--joints classic` uses toroidal turns. `mixed` substitutes balls and occasional
  legacy teapots. `teapot` keeps the varied elbows and balls and replaces about
  14% of the remaining elbows with the Utah Teapot. `crystal` places faceted
  jewel joints with flat faces and sharp highlights
  at every pipe corner. `gear` places extruded 12-tooth cogwheels with beveled
  central hubs at every pipe corner.
- `--list-themes` prints all 16 available theme names to stdout, one per line,
  and exits without opening Wayland or EGL. It must be passed as a standalone
  flag without other options. `--theme` changes colors and
  finishes without changing the walk:
  - `classic` (default): Windows 95 colors and the original lighting.
  - `jade`: Osaka Jade colors and the original lighting.
  - `everforest`: Everforest Dark Medium colors with matte finishes and cream fittings.
  - `cyber`: electric cyan, magenta, ultraviolet and cobalt with chrome fittings.
  - `copper`: copper, verdigris, brass and bronze with pewter fittings.
  - `mono`: silver, graphite, pearl and obsidian with polished steel fittings.
  - `nord`: frost blue, polar teal, pale ice and slate indigo with snow-silver fittings.
  - `sunset`: terracotta, coral, twilight magenta and deep plum with brushed gold fittings.
  - `tokyo`: Tokyo Night storm indigo, sky cyan, lavender, rose magenta and midnight indigo with periwinkle-silver fittings.
  - `amber`: warm CRT P3 amber, phosphor gold, burnt amber and cathode bronze with champagne fittings.
  - `vapor`: vaporwave aqua, neon pink, synth violet and seafoam mint with pastel sunset-chrome fittings.
  - `aurora`: northern lights emerald, glacial cyan, polar violet, boreal teal and lilac with glacial-silver fittings.
  - `catppuccin`: Catppuccin Mocha pastel teal, lavender, peach, pink and mauve with rosewater-pearl fittings.
  - `gruvbox`: warm amber, olive green, terracotta, bright gold and sage aqua with cream-brass fittings.
  - `dracula`: purple, neon pink, electric cyan, mint green and twilight indigo with moonlight-chrome fittings.
  - `rosepine`: dusty rose, pine teal, seaglass foam, iris lavender and crimson rose with brushed rose-gold fittings.
- `--freeze-at N` stops at N segments or the end of the first scene, whichever
  comes first. Frozen surfaces redraw only on configuration changes unless
  `--pulse` or audio reactivity was explicitly enabled; then only the lighting changes.
- `--no-msaa` requests exactly zero samples instead of 4× multisampling.
  If EGL cannot create the 4× configuration, context or surface, the engine
  releases those resources and retries once with a verified zero-sample config.
- `--export-still-png WIDTH HEIGHT` writes a PNG to stdout and exits. It uses
  a surfaceless EGL display with an offscreen pixel buffer, not a Wayland
  connection. Dimensions must be 1–16383 within driver limits. The default
  still stops at 1000 segments. Pixel rounding can differ between drivers.

```sh
./result/bin/paperpipes --seed 2 --freeze-at 1000 --theme classic \
  --export-still-png 1280 720 > pipes-classic.png
./result/bin/paperpipes --seed 2 --freeze-at 1000 --theme jade --joints mixed \
  --export-still-png 1280 720 > pipes-jade.png
./result/bin/paperpipes --theme nord --finish matte --camera drift --seed 7 \
  --export-still-png 1280 720 > pipes-nord.png
```

## Audio reactivity and beat clock (opt-in)

With none of `--audio`, `--test-beat`, or `--beat-clock`, PaperPipes never
connects to PipeWire, opens UDP sockets, or starts audio helpers. `--audio`
enables capture in live Wayland mode only. Desktop and mic capture use
`pw-record` (PipeWire) and `wpctl` (WirePlumber) on `PATH`. Per-app capture
loads `libpipewire-0.3.so.0` directly, first from the system library path and
then beside the PipeWire installation that supplies `pw-record` on `PATH`.

- `--audio` or `--audio --audio-source desktop` listens only to the monitor
  ports of the desktop's default output at startup. It never falls back to
  the microphone. If that output goes away, the renderer continues without
  audio; restart it to select a new output.
- `--audio --audio-source mic` explicitly opts into the default input. The
  renderer uses the audio only to compute the lighting and motion levels;
  it does not save or play the samples.
- `--audio --audio-app 'Firefox'` listens only to the named app's playback
  stream. The name must be 1 to 128 bytes without ASCII control characters.
  Matching ignores case and prefers exact matches over substrings,
  checking the application name, process binary and node name in that order.
  Ties go to the lowest PipeWire object serial. If the app is absent or closes,
  capture goes silent and waits for it to return, without switching to the
  microphone or desktop mix. Discovery and capture share one connection, so a
  server restart cannot retarget the old stream serial. This cannot be combined with `--audio-source mic`,
  `--test-beat`, `--export-still-png`, `--render-frames`, or `--preview-live`.
  Per-app capture stays silent and logs one warning if `PIPEWIRE_NODE` or
  `PIPEWIRE_AUTOCONNECT` is set (even to an empty value), or if `PIPEWIRE_PROPS`
  is non-empty. PipeWire can use those variables to override stream routing.
  Unset them before launching with `--audio-app`.
- `--beat-clock [PORT]` binds a nonblocking IPv4 loopback-only UDP socket on
  `127.0.0.1:PORT` (default `41920`, valid range `1024..65535`) to receive
  `PAPERBEAT/1` transport packets without opening PipeWire. It accepts both
  text (`PAPERBEAT/1 <bpm> <beat_pos> <quantum> <playing:0|1> <ts_ns> [source]`)
  and single-object JSON (`{"v":1,"bpm":124.0,"beat":64.5,"quantum":4.0,"playing":true,"ts_ns":...,"source":"..."}`)
  packets up to 256 bytes, validates BPM (`20..300`), quantum (`1..16`), and
  beat (`>= 0`), drains the full pending UDP queue, and uses kernel receive
  timestamps (`SO_TIMESTAMPNS`) to reject stale backlogs older than 2 seconds.
  Small phase drift slews smoothly; seeks and restarts snap immediately. When
  locked, beat impulses drive pipe growth bursts, lighting pulse, and camera
  energy; when packets stop for 2 seconds, the envelope fades cleanly to zero
  over 250 ms so pipes never stick pulsing. It works standalone in Wayland or
  `--preview-live` mode, merges cleanly with `--audio` in hybrid mode, and is
  rejected with `--render-frames`, `--export-still-png`, or `--test-beat`.
- `--test-beat` uses a deterministic 124 BPM envelope, without opening any
  audio device. It works in Wayland mode, still export (sampled near a kick
  peak), live preview, and offline render. It cannot be combined with `--audio`
  or `--beat-clock`.

Kicks briefly brighten the palette colors, and the moving cameras speed up
slightly with the overall audio level. Unavailable audio leaves the renderer
running silently.

## Live preview stream

```sh
./result/bin/paperpipes --preview-live --theme everforest --joints mixed \
  --seed 7 --speed 1.5 --pipe-count 4 --frames 6 > preview.rgba-stream
```

`--preview-live` uses the same offscreen EGL renderer as the PNG export and
does not connect to Wayland. `--width PX` and `--height PX` default to `384`
and `216` (each 1–16383, subject to driver limits); `--fps` defaults to `24`
and accepts `1..60`. `--frames N` writes exactly that many frames, for a
positive `N`, unless the stream is stopped first. Without it, playback runs
until the reader closes the pipe or the renderer receives SIGPIPE, SIGINT,
or SIGTERM. These stops exit successfully, even if the reader has stopped
draining stdout. A stopped stream can end in the middle of a frame.

Read one ASCII line `paperpipes-live/1 <width> <height> rgba8\n`, then read
`width * height * 4` bytes at a time. Frames are tightly packed RGBA8 in
top-to-bottom row order, like a decoded PNG. There are no per-frame headers
or delimiters. Logs go to stderr. Preview accepts the same theme, joints,
seed, speed, camera speed, pipe radius, pipe count, camera, finish, wireframe,
glow, pulse, beat clock, test beat, and MSAA switches as wallpaper mode, but rejects real audio capture and
`--status-fd`, `--output`, `--screensaver`, `--export-still-png`, `--freeze-at`,
and `--frame-rate`. Use `--fps` to set the preview frame rate.

## Offline WAV-synced rendering

`--render-frames WxH` renders without opening Wayland or PipeWire and runs
as fast as the renderer and stdout consumer allow. It defaults to 30 FPS
(`--fps 1..240`), seed `0`, and five seconds without audio. With `--audio-wav`,
the default duration is the WAV's length. The WAV must be a regular RIFF/WAVE
file with PCM16 or float32 samples, mono or stereo. `--duration SECONDS`
overrides the length (audio is cut or padded with silence); frame counts
round up to cover the chosen duration. Every frame uses the peak envelope
from its sample interval, so short kicks are not missed between frames.

The stream starts with `paperpipes-render/1 <W> <H> <FPS> <TOTAL_FRAMES> rgba8\n`
followed by tightly packed, top-to-bottom RGBA8 frames. Use `--raw-rgba` to
omit the header, for example when feeding FFmpeg. PaperPipes writes only the
video; FFmpeg reads and muxes the audio separately:

```sh
./result/bin/paperpipes --render-frames 320x180 --fps 30 --audio-wav kick.wav \
  --theme everforest --joints teapot --camera orbit --raw-rgba |
  ffmpeg -f rawvideo -pixel_format rgba -video_size 320x180 -framerate 30 -i - \
    -i kick.wav -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest pipes.mp4
```

Offline render accepts the scene style, wireframe, glow, pulse, speed, camera speed,
pipe radius, pipe count, and MSAA options,
and can use `--test-beat` instead of a WAV. It rejects Wayland capture and
controls, `--beat-clock`, `--freeze-at`, `--frame-rate`, PNG export, and live preview. Closing
the consumer or sending SIGPIPE stops the export successfully.

With the same explicit seed, dimensions, FPS, style, and silent or `--test-beat`
input, preview and offline rendering produce the same frames on the same GL
driver. The first frame matches a PNG exported with `--freeze-at 0` and the
same scene options.

## Development

```sh
nix develop -c zig build test --summary all
nix flake check
nix build . -L
# After nix build, with ImageMagick 7 and a working EGL driver:
bash tests/stills.sh ./result/bin/paperpipes
python3 tests/preview.py ./result/bin/paperpipes
# Requires sway, swaymsg, grim, dbus-run-session and Python 3
dbus-run-session -- python3 tests/status.py ./result/bin/paperpipes
# Additionally requires PipeWire tools, WirePlumber, strace, grim and cc
dbus-run-session -- python3 tests/verify-pipewire.py ./result/bin/paperpipes
# Offline WAV/FFmpeg and Utah mesh smoke test (requires ffmpeg, ffprobe, magick, strace)
python3 tests/render-frames.py ./result/bin/paperpipes
```

Pass a second PaperPipes binary to `tests/preview.py` to compare the default,
classic, jade and mixed PNG and preview bytes with a baseline built using the
same graphics stack.

The flake pins Zig 0.15.2 and provides Wayland, the protocol scanner, GLVND
and libpng, plus utf8proc for case-insensitive app names. After fetching the inputs and dependencies, use `nix build
--offline` or `nix run --offline .#build -- test`. The runtime still needs a
working EGL vendor driver.

`src/model.zig` plans a self-avoiding walk on a 15×11×15 lattice. Separate
random streams control routes, colors and joints. `src/mesh.zig` emits only
new rings into a retained CPU mesh. `src/renderer.zig` reserves GPU storage
per scene, uploads changed byte ranges and issues one indexed draw per
rendered output. `src/main.zig` shares that context and simulation across
outputs, polling Wayland and a signal file descriptor between frames.
Output removal and resize do not rebuild the scene. Losing the compositor
connection itself ends the process.

## Provenance and license

GPL-3.0-only; see `LICENSE`. The simulation, geometry and shaders are a
clean-room recreation of the Windows effect, based on our retained-mesh
Pipes prototype, not Microsoft code or assets. The Zig implementation adds
bounded runs, terminal balls and aspect-aware framing. Wayland, layer-shell,
EGL setup and build files are adapted from PaperToy. Protocol XML retains
its own notices; `wayland.xml` is from Wayland 1.24.0 for compatibility with
the pinned Zig scanner.
