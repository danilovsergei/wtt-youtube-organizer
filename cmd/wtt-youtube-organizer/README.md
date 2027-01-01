# Backend Go CLI (`cmd/wtt-youtube-organizer/`)

`wtt-youtube-organizer` orchestrates Docker OCR extraction (`matchfinder`), fetches and aligns official WTT CDN results (`wtt` via `wtt_api/`), imports JSON results into PostgreSQL (`db/importer/`), and removes tournament records (`delete`). Commands below assume you run them from the repository root.

For overall architecture, see [../../BUILDING.md](../../BUILDING.md).

## Initial setup (one-time)

### 1. Prerequisites

- Go `1.26+`.
- `DATABASE_URL` set to a PostgreSQL / Supabase connection string for commands that read or write tournaments.
- Docker and an NVIDIA GPU with NVIDIA Container Toolkit for `matchfinder` (see [matchfinder_cli/README.md](matchfinder_cli/README.md)).
- Optional: Rust `cargo` to build `tools/ytdlp-rookie/`.

### 2. Build the CLI

```bash
./build.sh
```

Compiles `bin/wtt-youtube-organizer`, and also compiles `bin/ytdlp-rookie` if `cargo` is installed. `tools/ytdlp-rookie/` exports YouTube Chrome cookies in Netscape format; `matchfinder` runs it automatically when found in `PATH`, next to the binary, or at `bin/ytdlp-rookie`. Passing `--get_cookies` makes a missing binary or non-zero exit fatal, while exit code `0` without `"Netscape"` output falls back to an existing `youtube_cookies.txt`.

### 3. Prepare the database (`db/`)

Apply the SQL files in `db/migrations/` once per database when setting up or upgrading (both are idempotent):

- `db/migrations/001_device_pairing_rpcs.sql`: Creates `device_pairing_sessions` and the 4 Device Linking RPC functions.
- `db/migrations/002_live_stream_support.sql`: Adds live-stream columns to `videos`/`matches` and creates the `v_tournament_schedule` and `v_tournaments` views.

`002_live_stream_support.sql` assumes the 5 base tables (`tournaments`, `players`, `videos`, `matches`, `match_participants`) already exist; no `000_base_schema.sql` is checked in yet, though their schema is mirrored in `db/importer/importer_test.go`.

In CI, `.github/workflows/supabase_keepalive.yml` runs `tools/keepalive/ping_endpoints.py` daily at `12:00 UTC` using `CENTRAL_DATABASE_URL` to keep registered Supabase projects from pausing.

### 4. Build the OCR Docker image

Required before running `matchfinder`. See [../../ocr_extractor/docker/cuda/README.md](../../ocr_extractor/docker/cuda/README.md) (or run `cd ocr_extractor/docker/cuda && python3 build.py`).

## Regular usage

Run with `DATABASE_URL` set:

```bash
# List new WTT YouTube streams not yet in the database (dry run)
./bin/wtt-youtube-organizer matchfinder --show_new_streams --exclude_processed

# Queue new streams into ~/.config/wtt-youtube-organizer/latest_streams.json and process them
./bin/wtt-youtube-organizer matchfinder --add_new_streams
./bin/wtt-youtube-organizer matchfinder --model mineru --process latest_streams --concurrency 2

# Incrementally scan active YouTube live streams (skip if scanned within 30 min)
./bin/wtt-youtube-organizer matchfinder --process_live_streams --live_interval_minutes 30

# Align recent tournament rounds against official WTT CDN results
./bin/wtt-youtube-organizer wtt align-recent

# Delete all videos and matches for a tournament
./bin/wtt-youtube-organizer delete --tournament "Tournament Name"
```

The `wtt` subcommand also supports `list-events`, `list-matches`, `generate-report`, and `audit-all`. See [matchfinder_cli/README.md](matchfinder_cli/README.md) for all `matchfinder` flags, queue behavior, and `settings.json` filtering, and [../../db/QUERIES.md](../../db/QUERIES.md) for ad-hoc read-only inspection queries.

## Tests

```bash
./cmd/verify_go.sh
# or via the unified runner:
./verify_all.sh --suite go
```

`./cmd/verify_go.sh` runs `go vet` across all packages plus tests for `matchfinder_cli`, `wtt_api`, and `TestHermeticWTTBackendIntegration` in `db/importer` (it does not run unit tests for `delete_cmd` or `wtt_cmd`).
