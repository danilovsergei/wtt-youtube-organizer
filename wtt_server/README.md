# Streaming Proxy Server (`wtt_server/`)

Optional pure-Dart HTTP range proxy and UDP discovery daemon (`wtt-streaming-server`, default HTTP port `8080` and UDP port `8081`). You only need this server if you turn on `Home Streaming Proxy` in `TT Organizer Hosted` or on Linux Flatpak.

For the Android foreground-service wrapper (`bin/wtt-server.apk`), see [../wtt_server_app/README.md](../wtt_server_app/README.md).

## How it works

`wtt-streaming-server` resolves YouTube manifests with `yt-dlp` (which must be installed on the host) and serves video/audio bytes over HTTP range requests so clients without `yt-dlp` can play adaptive streams. When GoogleVideo returns HTTP 403 on a newly extracted URL (within `freshStreamWindow`, default `15s`), the server retries up to 2 times with a fixed 1.5s delay; on persistent 403/410 responses, it evicts cached URLs and re-extracts a fresh manifest (with one more 1.5s retry if the fresh URL returns 403).

It also serves `/health` and `/api/updates/latest` using the sidecar files written by `frontend/build_android.sh`.

## Initial setup (one-time)

### 1. Prerequisites

- Dart SDK (`dart`).
- `yt-dlp` installed on the host.
- Optional: `wtt_stream_proxy.service` systemd user unit on Linux if using `deploy_local.sh`.

### 2. Build the binary

For manual runs (skip this if using `deploy_local.sh`, which compiles automatically):

```bash
cd wtt_server
dart compile exe bin/main.dart -o wtt-streaming-server
```

## Regular usage

### Local systemd deploy

On a Linux host with the `wtt_stream_proxy.service` systemd user unit, `deploy_local.sh` runs unit tests, compiles the AOT binary to `$HOME/bin/wtt-streaming-server` (overridable via `TARGET_BIN`), restarts the service, and verifies `/health` and `/api/updates/latest`:

```bash
./wtt_server/deploy_local.sh
```

### Run manually

```bash
cd wtt_server
./wtt-streaming-server --port 8080 --udp-port 8081 --cookies ~/.config/wtt-youtube-organizer/youtube_cookies.txt
```

`--cookies` is optional and only needed when YouTube requires authentication.

## Tests

```bash
./verify_all.sh --suite wtt_server
# or from wtt_server/:
dart test
```

## Host-specific caveats

- `wtt_server/deploy_local.sh` installs to `$HOME/bin/wtt-streaming-server` (overridable via `TARGET_BIN`) and restarts `wtt_stream_proxy.service`. It falls back to `dart` on `PATH` if `$HOME/Build/flutter/bin/dart` does not exist.
- `.agents/delivery.json` uses a machine-specific Dart path for the `wtt_server` suite with no `PATH` fallback; on another machine, run `dart test` directly or update `.agents/delivery.json`.
