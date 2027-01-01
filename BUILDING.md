# Building and Running Locally

TT Match Organizer is split into UI clients (with an optional local streaming proxy) and a backend that scans WTT broadcasts into PostgreSQL. If you just want to install or use the app, start with [README.md](README.md).

## Architecture

```mermaid
flowchart LR
  YT["YouTube (@WTTGlobal)"] --> MF["Go CLI (matchfinder)"]
  MF --> OCR["Docker OCR + yt-dlp (ocr_extractor)"]
  OCR --> MF
  WTT["Official WTT CDN (wtt_api)"] --> MF
  MF --> DB["Supabase PostgreSQL (db/)"]
  DB --> UI["Flutter UI (frontend/)"]
  UI -. "optional (Hosted/Flatpak)" .-> SRV["wtt-streaming-server / wtt-server.apk"]
  SRV --> YT
```

## Components

### UI

- **Client apps (`frontend/`):** Single Flutter codebase targeting Web (GitHub Pages), Linux Flatpak (`io.github.danilovsergei.wtt` with `media_kit` / MPV), the Google Play Android build (`TT Match Organizer`, WebView only), and the GitHub Android build (`TT Organizer Hosted`, WebView by default with optional `libmpv` proxy mode). Build instructions, flavors, and CI workflows are in [frontend/README.md](frontend/README.md).
- **Optional streaming proxy (`wtt_server/`, `wtt_server_app/`):** Pure-Dart HTTP range proxy and UDP discovery daemon (`wtt-streaming-server`, default ports `8080` and `8081`). It can run either as standalone server or android companion APK (`wtt-server.apk`). Only needed if you enable `Home Streaming Proxy` in `TT Organizer Hosted` or Linux Flatpak. See [wtt_server/README.md](wtt_server/README.md) and [wtt_server_app/README.md](wtt_server_app/README.md).

### Backend

- **Go CLI and database (`cmd/wtt-youtube-organizer/`, `db/`, `tools/ytdlp-rookie/`):** `wtt-youtube-organizer` orchestrates Docker OCR jobs (`matchfinder`), aligns rounds against official WTT CDN results (`wtt` via `wtt_api/`), imports JSON into PostgreSQL (`db/importer/`), and deletes tournament data (`delete`). Also covers `db/migrations/` and the optional Rust Chrome cookie helper `ytdlp-rookie`.
  - [cmd/wtt-youtube-organizer/README.md](cmd/wtt-youtube-organizer/README.md): Build instructions (`./build.sh`), database migrations, `ytdlp-rookie` setup, and common `matchfinder`/`wtt`/`delete` workflows.
  - [cmd/wtt-youtube-organizer/matchfinder_cli/README.md](cmd/wtt-youtube-organizer/matchfinder_cli/README.md): Full `matchfinder` flag reference, VOD/live queue handling, and `settings.json` stream filtering.
  - [db/QUERIES.md](db/QUERIES.md): Example PostgreSQL queries for inspecting tournaments, videos, and extracted matches.
- **Docker OCR image (`ocr_extractor/`):** NVIDIA CUDA container running `yt-dlp` and fine-tuned `opendatalab/MinerU2.5-Pro-2605-1.2B` LoRA to extract scoreboard state and match start timestamps from WTT broadcasts.
  - [ocr_extractor/docker/cuda/README.md](ocr_extractor/docker/cuda/README.md): NVIDIA Container Toolkit setup, building the CUDA image with `build.py`, and running the container directly.
  - [ocr_extractor/README.md](ocr_extractor/README.md): Local Python environment, MinerU LoRA retraining, golden dataset mining, and ML unit tests.

## Verification

Run all six suites configured in `.agents/delivery.json` (`frontend`, `wtt_server`, `go`, `ml_extractor`, `wtt_server_app`, `ram_guard`):

```bash
./verify_all.sh
./verify_all.sh --suite go
./verify_all.sh --live
```

Build and test scripts share `scripts/ram_guard.sh`, which monitors `/proc/meminfo`, waits and throttles parallel jobs, Gradle workers/Xmx, and Docker memory under low RAM without aborting. It also holds a lock so heavy jobs do not overlap. `--live` looks for `aapt2` under `$ANDROID_HOME` (default `~/Android/sdk`) and defaults `SUPABASE_URL`/`SUPABASE_PUBLISHABLE_KEY` to the author's Supabase project.
