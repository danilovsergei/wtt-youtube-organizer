# Android Server Companion (`wtt_server_app/`)

Wraps `wtt_server/` inside an Android foreground service (`io.github.danilovsergei.wtt.server`) and builds `bin/wtt-server.apk`. Running the proxy in a separate companion APK keeps `yt-dlp` and Python out of the player app.

For proxy behavior and the desktop/NAS daemon, see [../wtt_server/README.md](../wtt_server/README.md).

## Initial setup (one-time)

- Flutter SDK and Android SDK/NDK (`build_server.sh` uses `flutter` from `PATH` or `$HOME/Build/flutter/bin/flutter`).

## Regular build

Run from the repository root:

```bash
./wtt_server_app/build_server.sh
```

Outputs `bin/wtt-server.apk` and writes `bin/.server_build_version.json` with `build_number`, `git_commit`, and `timestamp`.

## Tests

```bash
./verify_all.sh --suite wtt_server_app
# or from wtt_server_app/:
flutter analyze --no-fatal-infos
```

`wtt_server_app/` currently has no `test/` directory; `.agents/delivery.json` runs `flutter analyze --no-fatal-infos` and skips `flutter test` when `test/` is absent.

## Host-specific caveats

- `wtt_server_app/build_server.sh` falls back to `flutter` on `PATH` if `$HOME/Build/flutter/bin/flutter` does not exist, and does not read `frontend/.env`.
- `.agents/delivery.json` uses a machine-specific Flutter path for the `wtt_server_app` suite; on another machine, run `flutter analyze --no-fatal-infos` directly or update `.agents/delivery.json`.
