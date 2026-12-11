# Remote-First Execution Directive

You are operating in a remote-first development environment. You MUST NOT execute any shell commands, scripts, builds, system checks, or file modifications on the local machine.

Whenever you need to run a command, inspect the system, or perform any development or administrative task, you MUST use the SSH MCP tool to execute it remotely.

**Mandatory Connection Details:**
- Target Host: geonix-rt.tplinkdns.com
- Target Port: 5023
- Target User: geonix

**Project Context & Execution Rules:**
- Working Directory: `/home/geonix/Build/wtt-youtube-organizer`
- Python Environment: All Python file executions, script runs, and package installations MUST utilize the virtual environment located at `/home/geonix/Build/wtt-youtube-organizer/.venv`. Do not use the global system Python.

Assume all project files, dependencies, and development environments reside on this remote host. Structure all tool calls to strictly use the connection parameters listed above. If a command fails, troubleshoot it within the context of the remote Debian environment, not the local system.

**MinerU 2.5-Pro OCR Training Process:**
1. `train_mineru.sh` (or `train_mineru.py`) fine-tunes the production model (using `opendatalab/MinerU2.5-Pro-2605-1.2B` base model) against the data in `florence_extractor/test_data_sample.csv`.
2. The production model relies on **pipe-delimited character transcriptions** (`W|E|N| |R|U|I|B|O`) and **explicit exact matching**. It does not and MUST NOT use fuzzy guessing.
3. Any training edge cases (like ambiguous font kerning or player name spelling) must be resolved by adding new, perfectly annotated image examples to `florence_extractor/test_data_sample.csv` and re-running the training script.
4. Legacy Qwen2.5-VL-3B support is maintained via `train_qwen.sh` and the dedicated `qwen` git branch.

**Docker & Environment Notes:**
- **DO NOT** run or build the OpenVINO container on this machine. This is an NVIDIA-specific machine.
- To build the Docker image, ALWAYS use the script: `/home/geonix/Build/wtt-youtube-organizer/florence_extractor/docker/cuda/build.py` (defaults to `--model mineru`, with optional `--model qwen`).

### 🎵 YouTube Audio/Video Stream Pairing & MPV Invariants
- **NEVER assume HLS video contains internal audio**: YouTube adaptive HD video streams (format 312 1080p60, format 299 1080p60, format 617 VP9, format 137) are `acodec: none` (video-only).
- **NEVER skip attaching the audio track**: In `lib/video/video_player_desktop.dart`, `_player.setAudioTrack(AudioTrack.uri(_audioUrl!))` MUST ALWAYS execute for any stream where `_audioUrl` is present. Any conditional bypass (such as `if (!isHls)`) is strictly prohibited and causes completely silent playback.
- **Audio Stream Selection Protocol**:
  1. When **HLS video (format 312)** is selected: ALWAYS prioritize **HLS audio (format 234)**. Format 234 uses the identical `manifest.googlevideo.com/.../itag/234/` session as format 312, eliminating single-IP pinning, cipher throttling, and HTTP 403 Forbidden ("Can not open external file").
  2. When **DASH video (format 299)** is selected: Pair with direct DASH audio (format 140 / 251).
  3. `parseManifest` in `linux_ytdlp.dart` must strictly enforce this protocol.

### 🛡️ Client-Side HTTP 403 Forbidden Auto-Retry Protocol
- **YouTube IP-Pinning & Dual-Stack IPv6 Handling**: When non-HLS (DASH) streams (such as formats 303, 299, 137, 140) are accessed directly by mobile devices, YouTube's CDN compares the client's IPv6 address against the IPv4 address stamped during manifest resolution (`&ip=...`). If a mismatch occurs, YouTube returns `HTTP 403 Forbidden`.
- **Automatic Multi-Layer 403 Recovery Invariant**:
  1. In `lib/video/video_player_desktop.dart`, `_player.stream.error` MUST detect HTTP 403 / Forbidden events.
  2. **At Home (Proxy Active & Available)**: The player MUST automatically fallback to the local proxy stream relay endpoint (`http://$_serverHost:$_serverHttpPort/api/resolve/$youtubeId` -> `/stream/$id?itag=$itag`). Because the proxy fetches video bytes using its matching IPv4 connection, IP-pinning errors are completely avoided.
  3. **Away from Home**: The player MUST invalidate cached stream URLs, force a fresh direct re-extraction with new tokens, and attempt a format/codec fallback (e.g. 720p / H.264).
  4. Never display a premature error screen on the first 403 event without executing this recovery sequence.

### 🚀 Decoupled Two-App Architecture & Play Store Compliance
- **Zero-yt-dlp Client Policy**: The Android Player Client APK (`io.github.danilovsergei.wtt`) MUST NOT bundle `yt-dlp`, Python, or Chaquopy. This ensures 100% compliance with Google Play Store policies (preventing bans under Device and Network Abuse and Alternative Distribution rules).
- **RemoteStreamingService Protocol**: The client player delegates stream resolution and byte delivery exclusively to a local or remote WTT Streaming Server using `RemoteStreamingService`. If no server is reachable, the app presents a setup guide linking to the GitHub repository rather than offering direct APK downloads.
- **Standalone Server Implementations**:
  1. **Desktop / NAS / PC**: Native AOT-compiled pure Dart daemon (`wtt-streaming-server`, <5MB RAM).
  2. **Android Phone**: Standalone Server APK (`wtt-server.apk`, `io.github.danilovsergei.wtt.server`) running inside a Foreground Service with `WakeLock` and `WifiLock` for 24/7 background streaming.

### 🛡️ Streaming Server Format Invariants & 403 Self-Healing
- **Mandatory Blocked Itags (`blockedItags: {'299'}`)**: YouTube format 299 (1080p60 DASH) suffers from aggressive single-IP pinning and cipher throttling that causes immediate `HTTP 403 Forbidden` on mobile/dual-stack connections. The server's `StreamPolicy` MUST permanently block format 299, preferring format 312 (1080p60 HLS) or formats 137/617 (VP9).
- **HLS Protocol & Codec Priority**: The server prioritizes HLS streams (`312`, `617`, `301`, `300`) over DASH. Codec priority strictly enforces AVC/H.264 > VP9 > AV1 for universal hardware decoder compatibility (`c2.exynos.vp9.decoder`).
- **Audio Stream Session Pairing**: When video is HLS, the server MUST pair it with HLS audio (format 234/233) sharing the identical `manifest.googlevideo.com` session.
- **Mandatory Upstream Headers**: In `/stream/`, upstream requests to GoogleVideo MUST include `Referer: https://www.youtube.com/` and a valid desktop `User-Agent`.
- **Server-Side 403/410 Self-Healing Retry Protocol**: If GoogleVideo returns `HTTP 403 Forbidden` or `HTTP 410 Gone` on a stream chunk request:
  1. The server MUST automatically evict the stale URL from `_streamCache` and `_manifestCache`.
  2. Re-extract a fresh manifest via `yt-dlp`.
  3. Re-issue the upstream range request once.
  4. Never pass a 403/410 error down to the client player without executing this self-healing retry.

### 🔄 In-App Updates & Two-Track Release Invariant
- **Configurable Update Source**: The player app provides a configurable update feed URL in Settings (defaulting to GitHub Releases `releases/latest`). Users can change this feed to custom build feeds or GitHub Actions workflow artifact endpoints to test internal builds from every commit.
- **Regression Guard**: Any update check MUST NOT hardcode external `.apk` downloads into Play Store builds. Downloads must be launched through the system browser via `LaunchMode.externalApplication`.

### 🔄 Tournament & Match Refresh Invariants
- **`FilterController.fetchData()` must reload matches**: When `fetchData()` is invoked (via F5, Ctrl+R, or UI Quick Menu), it MUST clear `_loadedTournamentIds` and re-fetch `DatabaseService.instance.fetchTournamentMatches(...)` for the currently selected tournament and previously loaded tournaments.
- **Never optimize `fetchData()` to only fetch tournaments**: Omitting `fetchTournamentMatches` freezes `_allMatches` and prevents newly ingested matches from appearing on the screen after refresh.
- **Hermetic E2E Guard**: Step 12 in `hermetic_e2e_test.dart` strictly guards this flow (injects a dynamic match into the database, triggers UI refresh via F5, and asserts the new match renders and plays). Never delete or loosen this check.

## Mandatory Testing & Zero-Regression Pipeline

Every code change in this repository is governed by an automated `AfterAgent` verification pipeline:

1. **Mandatory Test Coverage:** Whenever you modify production code, you **must** either create a new test file or extend an existing unit/E2E test file with new test cases before finishing your turn. Finishing a turn without adding test coverage will be automatically rejected by the `AfterAgent` hook.
2. **Append-Only Existing Tests:** When extending an existing committed test file, **only append new `test(...)` / `def test_*` blocks**. Never delete, weaken, mock out, or alter existing test lines—a `BeforeTool` and `AfterAgent` diff guard will block any removal or modification of existing test lines unless the user specifies `@allow-test-edit`.
3. **Red-Green Verification:** Your new test cases must **fail** against `HEAD` production code and **pass** with your new production code. Do not write trivial/hollow assertions.
