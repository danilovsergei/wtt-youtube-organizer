# Matchfinder CLI

`wtt-youtube-organizer matchfinder` runs the `ocr_extractor/` match-finder inside Docker, detects NVIDIA CUDA GPUs, manages the stream queue, and imports detected match timestamps into Supabase PostgreSQL.

## Prerequisites

- Docker installed and running
- `DATABASE_URL` environment variable set to your PostgreSQL / Supabase connection string
- NVIDIA GPU with NVIDIA Container Toolkit (`nvidia-smi` required)
- Optional: `ytdlp-rookie` (in `PATH`, next to the binary, or at `bin/ytdlp-rookie`). Automatically extracts YouTube Chrome cookies when present; pass `--get_cookies` to fail hard if missing or extraction fails.

Commands below assume `wtt-youtube-organizer` is on `PATH` (for example via a symlink to `bin/wtt-youtube-organizer`); otherwise prefix with `./bin/`.

## Common Commands

### Inspect New Streams (Dry Run)

Queries the database for the latest VOD upload date and asks the container for newer streams from the WTT YouTube channel without processing matches:

```bash
# List new streams to stdout
wtt-youtube-organizer matchfinder --show_new_streams

# Filter out videos already in the database
wtt-youtube-organizer matchfinder --show_new_streams --exclude_processed

# Save the stream list to a JSON file
wtt-youtube-organizer matchfinder --show_new_streams --output_json /path/to/results.json
```

### Queue and Process VOD Streams

`--add_new_streams` fetches new uploads and prepends them (newest first) to `~/.config/wtt-youtube-organizer/latest_streams.json` (or `streams_after_<VIDEO_ID>.json` when a `VIDEO_ID` argument is given). `--process` reads from that config directory, processes oldest first with `--concurrency` (`-j`, default `2`), and runs `align_recent` when finished:

```bash
# Add new streams since the latest upload date in the database
wtt-youtube-organizer matchfinder --add_new_streams

# Add new streams after a specific YouTube video ID
wtt-youtube-organizer matchfinder --add_new_streams VIDEO_ID

# Process queued streams with MinerU (default)
wtt-youtube-organizer matchfinder --model mineru --process latest_streams --concurrency 2
```

### Scan Active Live Streams

Discover and incrementally scan currently live WTT broadcasts. Pass `--live_interval_minutes` to skip streams scanned recently, or `--live_video_id` to target one stream:

```bash
wtt-youtube-organizer matchfinder --process_live_streams --live_interval_minutes 30
wtt-youtube-organizer matchfinder --process_live_streams --live_video_id VIDEO_ID
```

### Align Recent Rounds

Run alignment against official WTT CDN results for tournaments with matches created in the last 2 days (no-ops silently if `DATABASE_URL` is unset):

```bash
wtt-youtube-organizer matchfinder --align_recent
```

### Custom Container Arguments

Pass container flags directly after `--`:

```bash
wtt-youtube-organizer matchfinder --output_json /path/to/results.json -- --youtube_video "https://youtube.com/watch?v=xyz123"
wtt-youtube-organizer matchfinder --output_json /path/to/results.json -- --youtube_video "https://youtube.com/watch?v=xyz123" --only_extract_video_metadata
```

## GPU Detection and Docker Images

`matchfinder` requires an NVIDIA GPU (`nvidia-smi`) and checks that Docker can mount GPUs before running `geonix/wtt-stream-match-finder-cuda:mineru` (override tag with `--model <tag>`).

If multiple NVIDIA GPUs are present, pass `--cuda_device_id <index>` explicitly. Build the CUDA image on an NVIDIA host with `ocr_extractor/docker/cuda/build.py`. MinerU base weights and the fine-tuned LoRA adapter are baked directly into the image.

## Filtering with `settings.json`

Create `~/.config/wtt-youtube-organizer/settings.json` to limit queued or processed videos by substring match on the video title:

```json
{
  "add_new_streams_filter": "WTT Champions",
  "process_filter": "WTT Champions Chongqing 2026"
}
```

`add_new_streams_filter` is applied during `--add_new_streams`. Only streams whose title contains that string are added to the queue; everything else is dropped.

`process_filter` is applied during `--process <queue>` (for example `--process latest_streams`). Videos matching the string are processed and imported; non-matching videos stay in the queue for later runs.

Independent of `settings.json`, `matchfinder` always skips titles containing `PARA`, `spanish`, `esp comms`, or `ceremony`/`show` (without `finals`).
