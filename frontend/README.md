# Frontend Clients (`frontend/`)

Single Flutter codebase for Web (GitHub Pages), Linux Flatpak (`io.github.danilovsergei.wtt`), the Google Play Android build (`TT Match Organizer`), and the GitHub Android build (`TT Organizer Hosted`). Run all commands below from the repository root unless noted otherwise. Android and Flatpak outputs go into `bin/` (Web builds go into `frontend/build/web/`).

For the overall architecture, see [../BUILDING.md](../BUILDING.md).

## Initial setup (one-time)

### 1. Prerequisites

- Flutter SDK (and Android SDK/NDK for Android builds).
- Docker, `flatpak-builder`, `flatpak`, and a local `flutter_linux_builder` Docker image for Linux Flatpak builds.

### 2. Optional OAuth config (`frontend/.env`)

Create `frontend/.env` with `SUPABASE_OAUTH_CLIENT_ID` if you want to override the default OAuth client ID in `frontend/lib/services/supabase_management_service.dart`. Both `frontend/build_android.sh` and `frontend/build_flatpak.sh` read `frontend/.env`; `.github/workflows/flutter-pages.yml` does not pass it.

### 3. Release signing

Both `frontend/android/app/build.gradle.kts` and `wtt_server_app/android/app/build.gradle.kts` read release signing credentials from environment variables (`ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`) or an untracked `android/key.properties` file (`storeFile`, `storePassword`, `keyAlias`, `keyPassword`). When none are set, local release builds fall back to the Android debug key; providing only a subset fails the Gradle build. GitHub Actions release builds require all four repository secrets (`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`).

## Regular builds

Build scripts share `scripts/ram_guard.sh` to throttle parallel jobs, Gradle workers/Xmx, and Docker memory under low RAM and avoid overlapping heavy builds. Still run Flatpak and Android builds sequentially, because `build_flatpak.sh` runs `flutter clean` inside Docker.

### Android (`frontend/build_android.sh`)

`frontend/build_android.sh` builds two Gradle flavors defined in `frontend/android/app/build.gradle.kts`:

- `play` builds **TT Match Organizer** (`io.github.danilovsergei.wtt`) with `IS_PLAY_STORE=true`. It excludes `libmpv`, FFmpeg, `libplayer`, `libmediakitandroidhelper`, and `libc++_shared` `.so` libraries and hides Proxy, Timeout, and App Updates from Quick Menu; `REQUEST_INSTALL_PACKAGES`, `usesCleartextTraffic`, the `io.github.danilovsergei.wtt.server` package query, and `FileProvider` are declared only in `frontend/android/app/src/github/AndroidManifest.xml`.
- `github` (default) builds **TT Organizer Hosted** (`io.github.danilovsergei.wtt.github`) with `IS_PLAY_STORE=false`. It defaults to the built-in YouTube WebView on Android and lets you turn on `Home Streaming Proxy` in Quick Menu to switch to native MPV with a `yt-dlp` streaming server (see [../wtt_server/README.md](../wtt_server/README.md)).

Play Store edition (`TT Match Organizer`):

```bash
# Universal APK (local testing) -> bin/wtt-organizer-play.apk
./frontend/build_android.sh --play

# arm64-only APK -> bin/wtt-organizer-play-pixel9.apk
./frontend/build_android.sh --play --pixel9

# Android App Bundle for Google Play upload -> bin/wtt-organizer-play.aab
./frontend/build_android.sh --play --aab
```

GitHub edition (`TT Organizer Hosted`):

```bash
# Universal APK (phones + 32-bit Android TV) -> bin/wtt-organizer-release.apk
./frontend/build_android.sh

# Smaller arm64-only APK -> bin/wtt-organizer-pixel9.apk
./frontend/build_android.sh --pixel9

# Android TV APK (arm + arm64) -> bin/wtt-organizer-tv.apk (also copied to bin/wtt-organizer-tv-11.apk)
./frontend/build_android.sh --tv

# x64 emulator APK -> bin/wtt-organizer-emulator.apk
./frontend/build_android.sh --emulator

# Optional debug install over adb (APKs only, not --aab)
./frontend/build_android.sh --debug --install
```

Use the universal APK or `--tv` for 32-bit `armeabi-v7a` Android TV boxes; `--pixel9` is `arm64-v8a` only. Each build writes a metadata sidecar at `bin/.<output-name>.version.json`, and GitHub APK builds also update `bin/.build_version.json` for the local `wtt_server` update feed.

### Linux Flatpak

```bash
./frontend/build_flatpak.sh
```

Compiles the Linux release binary inside the `flutter_linux_builder` Docker image, runs `flatpak-builder` and a Deno/`yt-dlp_linux` sandbox check, writes `frontend/wtt.flatpak` and `bin/wtt.flatpak`, and replaces any existing user install of `io.github.danilovsergei.wtt`. Flatpak bundles `deno` and `yt-dlp_linux` for standalone playback alongside optional proxy mode.

### Web

```bash
cd frontend
flutter pub get
flutter build web --release --base-href /wtt-youtube-organizer/
```

The output goes to `frontend/build/web/`.

### GitHub Actions

- `.github/workflows/ci.yml` runs analysis and tests for `frontend`, `wtt_server`, `wtt_server_app`, Go CLI/API, `ocr_extractor`, and `scripts/ram_guard_test.sh` on pushes to `main` and pull requests.
- `.github/workflows/flutter-pages.yml` builds and deploys the Web app on pushes to `main` touching `frontend/**` (or the workflow itself).
- `.github/workflows/release.yml` is a manual (`workflow_dispatch`) release pipeline that generates release notes with `git-cliff` and publishes `wtt.flatpak`, `wtt-organizer-release.apk`, `wtt-organizer-tv.apk`, `wtt-streaming-server-linux-x64`, and `wtt-server.apk`.

## Tests

```bash
./verify_all.sh --suite frontend
# or from frontend/ (matching .agents/delivery.json):
flutter test test/unit/ test/widgets/ test/f5_refresh_test.dart
```

Running bare `flutter test` also executes four extra top-level test files in `frontend/test/` (`fullscreen_hotkey_test.dart`, `grouping_test.dart`, `proxy_aware_ytdlp_test.dart`, `widget_test.dart`).

## Host-specific caveats

- `frontend/build_android.sh` downloads `libmpv` v0.41 native libraries for the `github` flavor only (first build requires network access) and patches `~/.pub-cache/hosted/pub.dev/media_kit-*/lib/src/player/native/core/execmem_restriction.dart` to avoid a Dart FFI trampoline crash on 32-bit ARM TV boxes. It falls back to `flutter` on `PATH` if `$HOME/Build/flutter/bin/flutter` does not exist.
- ABI flags like `--pixel9` are ignored with `--aab` because `build_android.sh` only passes `--target-platform` for APK builds.
- `.agents/delivery.json` uses a machine-specific Flutter path for the `frontend` suite with no `PATH` fallback; on another machine, run `flutter test test/unit/ test/widgets/ test/f5_refresh_test.dart` directly or update `.agents/delivery.json`.
