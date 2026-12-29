# Build Guide

Commands below assume you run them from the repository root. Build outputs go into `bin/`.

## Prerequisites

- Flutter SDK (and Android SDK/NDK for Android builds).
- Docker and `flatpak-builder` for the Linux Flatpak bundle.
- Optional: `frontend/.env` with `SUPABASE_OAUTH_CLIENT_ID` if you want 1-click Supabase OAuth compiled in.

Both `./frontend/build_android.sh` and `./frontend/build_flatpak.sh` read `SUPABASE_OAUTH_CLIENT_ID` from `frontend/.env` when present. `./wtt_server_app/build_server.sh` does not read `frontend/.env`.

## Android builds

`frontend/build_android.sh` builds two Gradle flavors defined in `frontend/android/app/build.gradle.kts`:

- `play` builds **TT Match Organizer** (`io.github.danilovsergei.wtt`) with `IS_PLAY_STORE=true`. It excludes `libmpv`, FFmpeg, `libplayer`, and `libc++_shared` `.so` libraries, omits `REQUEST_INSTALL_PACKAGES`, `usesCleartextTraffic`, the `io.github.danilovsergei.wtt.server` package query, and `FileProvider` (all declared only in `frontend/android/app/src/github/AndroidManifest.xml`), and hides Proxy, Timeout, and App Updates from Quick Menu.
- `github` (default) builds **TT Organizer Hosted** (`io.github.danilovsergei.wtt.github`) with `IS_PLAY_STORE=false`. It defaults to the built-in YouTube WebView on Android and lets you turn on `Home Streaming Proxy` in Quick Menu to switch to native MPV with a `yt-dlp` streaming server.

### Play Store edition (`TT Match Organizer`)

```bash
# Universal APK (for local testing) -> bin/wtt-organizer-play.apk
./frontend/build_android.sh --play

# arm64-only APK -> bin/wtt-organizer-play-pixel9.apk
./frontend/build_android.sh --play --pixel9

# Android App Bundle for Google Play upload -> bin/wtt-organizer-play.aab
./frontend/build_android.sh --play --aab
```

### GitHub edition (`TT Organizer Hosted`)

```bash
# Universal APK (phones + 32-bit Android TV) -> bin/wtt-organizer-release.apk
./frontend/build_android.sh

# Smaller arm64-only APK -> bin/wtt-organizer-pixel9.apk
./frontend/build_android.sh --pixel9

# Android TV APK (arm + arm64) -> bin/wtt-organizer-tv.apk (also copied to bin/wtt-organizer-tv-11.apk)
./frontend/build_android.sh --tv

# Optional debug install over adb
./frontend/build_android.sh --debug --install
```

`--install` only works with APK builds, not `--aab`. Always use the universal APK or `--tv` for 32-bit `armeabi-v7a` Android TV hardware; `--pixel9` is `arm64-v8a` only.

Each build writes a metadata sidecar at `bin/.<output-name>.version.json`. GitHub APK builds also update `bin/.build_version.json` for the local `wtt_server` update feed.

## Optional streaming server (for `TT Organizer Hosted`)

These are only needed if you turn on `Home Streaming Proxy`:

```bash
# Android companion server APK -> bin/wtt-server.apk
./wtt_server_app/build_server.sh

# Local desktop Dart streaming daemon (tests, compiles, restarts wtt_stream_proxy.service)
./wtt_server/deploy_local.sh
```

## Linux Flatpak

```bash
./frontend/build_flatpak.sh
```

This compiles the Linux release binary inside the `flutter_linux_builder` Docker image, runs `flatpak-builder`, writes `bin/wtt.flatpak`, and installs it for your user. Do not run `build_flatpak.sh` in parallel with `build_android.sh`, because the Docker step runs `flutter clean`.

## Web

```bash
cd frontend
flutter build web --release --base-href /wtt-youtube-organizer/
```

The output goes to `frontend/build/web/`.

## Tests

```bash
# Run all configured suites
./verify_all.sh

# Or run a single suite (frontend, wtt_server, go, ml_extractor, wtt_server_app)
./verify_all.sh --suite frontend
```

## Current limitations

- `frontend/android/app/build.gradle.kts` currently signs release builds with the Android debug key. Configure a real upload keystore before uploading `bin/wtt-organizer-play.aab` to Google Play Console.
- `frontend/build_android.sh` downloads `libmpv` v0.41 native libraries for the `github` flavor only, so the first GitHub build needs network access.
- `frontend/build_flatpak.sh` uses a local `flutter_linux_builder` Docker image and expects `flatpak-builder` and `flatpak` on the host.
- ABI flags like `--pixel9` are ignored with `--aab` because `build_android.sh` only passes `--target-platform` for APK builds.
- Several local helper scripts contain hardcoded host paths (`/home/geonix/Build/flutter/bin/...`, `/home/geonix/.pub-cache/...`, and `/home/geonix/bin/wtt-streaming-server` with systemd unit `wtt_stream_proxy.service`), so adjust those paths if building on a different machine.
