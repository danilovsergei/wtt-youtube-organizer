---
name: wtt-build-and-deploy
description: >-
  Use this skill whenever building Android APKs, compiling and restarting the
  local WTT streaming server, running the project verification suites, or
  running Flutter E2E tests on an Android emulator in wtt-youtube-organizer.
---

# WTT Build, Verification & Local Deploy Runbook

Exact commands and toolchains for `/home/geonix/Build/wtt-youtube-organizer`.

## Tool Paths

- Flutter: `/home/geonix/Build/flutter/bin/flutter`
- Dart: `/home/geonix/Build/flutter/bin/dart`
- ADB: `/home/geonix/Android/sdk/platform-tools/adb` (not in default `$PATH`)
- Android Emulator: `/home/geonix/Android/sdk/emulator/emulator`
- ML Python venv: `/home/geonix/Build/wtt-youtube-organizer/qwen_venv/bin/python3`
- Go / CLI Python venv: `/usr/bin/go`, `/home/geonix/Build/wtt-youtube-organizer/.venv/bin/python`

## Verification

```bash
# Fast local verification across Frontend, wtt_server, Go, and ML Extractor
./verify_all.sh

# Include live Supabase RPC (create_device_pairing) + local update feed checks
./verify_all.sh --live
```

- Frontend UI + Linux E2E: `cd frontend && ./verify_ui.sh`
- `wtt_server` unit tests: `cd wtt_server && /home/geonix/Build/flutter/bin/dart test`

## Building Android APKs

```bash
cd /home/geonix/Build/wtt-youtube-organizer/frontend

# 1. Universal release APK (arm64-v8a + armeabi-v7a + x86_64 -> bin/wtt-organizer-release.apk)
./build_android.sh

# 2. Pixel 9 arm64-only APK (smaller ~51MB -> bin/wtt-organizer-pixel9.apk)
./build_android.sh --pixel9
```

- `build_android.sh` writes per-APK metadata to `bin/.<apk_name>.version.json` and `bin/.build_version.json`.
- **Order matters for phone update feed:** Run `--pixel9` *after* universal if both are rebuilt, or leave `pixel9` older only when intentionally serving universal; `wtt-streaming-server` compares freshness across both.
- **Google TV Streamer (32-bit ARM `armeabi-v7a`):** Never deploy `--pixel9` (`arm64-v8a` only) to Google TV Streamer; use `bin/wtt-organizer-release.apk` or `--tv`.

## Deploying Local Streaming Server (`wtt_stream_proxy.service`)

Whenever `wtt_server/` changes:

```bash
./wtt_server/deploy_local.sh
```

This runs `dart test`, AOT-compiles to `/home/geonix/bin/wtt-streaming-server.new`, atomically moves it to `/home/geonix/bin/wtt-streaming-server`, restarts `systemctl --user restart wtt_stream_proxy.service`, and verifies `/health` and `/api/updates/latest`.

## Android VM E2E Testing

- Available AVDs: `Android_TV_1080p` (wide TV/sidebar layout) and `Pixel_9_Pro_XL` (phone layout).
- Tests expecting the desktop/TV sidebar (like `integration_test/device_pairing_e2e_test.dart` and `frontend/verify_android_vm.sh`) must target `Android_TV_1080p`:

```bash
export PATH="/home/geonix/Android/sdk/platform-tools:/home/geonix/Android/sdk/emulator:$PATH"
nohup emulator -avd Android_TV_1080p -no-window -no-audio -no-boot-anim -gpu swiftshader >/tmp/emulator_tv.log 2>&1 </dev/null &
adb wait-for-device
# Wait for sys.boot_completed == 1, then target the emulator explicitly (-d emulator-5554)
cd /home/geonix/Build/wtt-youtube-organizer/frontend
/home/geonix/Build/flutter/bin/flutter test integration_test/device_pairing_e2e_test.dart -d emulator-5554 --timeout=120s
adb -s emulator-5554 emu kill
```
