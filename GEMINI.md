# Execution Environment Directive

If your agent session is running **on a separate client machine** (where `/home/geonix/Build/wtt-youtube-organizer` is remote), execute commands, builds, and file edits on the Debian host via SSH (`geonix@geonix-rt.tplinkdns.com`, port `5023`). When your workspace/shell is already directly on the Debian host (`hostname` is `gentoo` and `/home/geonix/Build/wtt-youtube-organizer` is local), run commands directly in that workspace.

**Project Context & Execution Rules:**
- Working Directory: `/home/geonix/Build/wtt-youtube-organizer`
- Python Environment: Use `/home/geonix/Build/wtt-youtube-organizer/.venv` for CLI tools and `/home/geonix/Build/wtt-youtube-organizer/qwen_venv` for `florence_extractor` ML tests (`./florence_extractor/verify_ml.sh`). Do not use the global system Python.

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

### 🔄 In-App Updates, Pairing & Settings Invariants
- **Automatic Update Discovery (`flutter_app_updater`)**: The player app uses the shared `flutter_app_updater` package to check hardcoded GitHub Releases (`releases/latest`) and any passively discovered LAN proxy in parallel (no editable update feed URL field or track tabs). Passive LAN discovery MUST NOT enable `Home Streaming Proxy`, mutate connection state, or target non-update-hosting Android companion servers.
- **Per-APK Update Feed Accuracy**: `frontend/build_android.sh` writes per-APK sidecar stamps (`bin/.<apk>.version.json`) in addition to `bin/.build_version.json`. `wtt_server` (`/api/updates/latest`) MUST select the freshest compatible APK and report `build_number` / `git_commit` strictly from that selected APK's sidecar (never mixing a newer APK's `build_number` with a stale APK's `download_url`). Whenever `wtt_server/` changes, deploy with `./wtt_server/deploy_local.sh`.
- **Regression Guard**: Any update check MUST NOT hardcode external `.apk` downloads into Play Store builds. Downloads must be launched through the system browser via `LaunchMode.externalApplication`.
- **Device Pairing RPC Overload Disambiguation**: `DevicePairingService.createPairingSession()` MUST always include `'p_creator_payload': creatorPayload` (even when `null`) so PostgREST unambiguously resolves the 3-arg `create_device_pairing` function instead of returning `HTTP 300 PGRST203`.
- **Settings Cache Consistency**: All `SettingsService` save helpers MUST persist via `_writeSettingsJson(data)` so `_cachedSettings` never diverges from disk.

### 🔄 Tournament & Match Refresh Invariants
- **`FilterController.fetchData()` must reload matches**: When `fetchData()` is invoked (via F5, Ctrl+R, or UI Quick Menu), it MUST clear `_loadedTournamentIds` and re-fetch `DatabaseService.instance.fetchTournamentMatches(...)` for the currently selected tournament and previously loaded tournaments.
- **Never optimize `fetchData()` to only fetch tournaments**: Omitting `fetchTournamentMatches` freezes `_allMatches` and prevents newly ingested matches from appearing on the screen after refresh.
- **Hermetic E2E Guard**: Step 12 in `hermetic_e2e_test.dart` strictly guards this flow (injects a dynamic match into the database, triggers UI refresh via F5, and asserts the new match renders and plays). Never delete or loosen this check.

## Mandatory Testing & Zero-Regression Pipeline

Every code change in this repository is governed by Antigravity lifecycle hooks (`~/.gemini/config/hooks.json` + `.agents/delivery.json`) and tracked git hooks (`.githooks/`, with `.agents/delivery.json` as the single source of truth). One-time setup after cloning: `git config core.hooksPath .githooks`.

1. **Mandatory Test Coverage & Auto-Run (`Stop` hook):** Whenever production or test files change, affected subproject test suites run automatically, per-subproject test coverage is enforced, and stale binaries/APKs or stray cache files trigger a reminder (unless `@skip-test-gate` is explicitly included by the user).
2. **Permission Gate on Existing Tests & High-Risk Paths (`PreToolUse` `force_ask`):** Extending committed test files by appending new `test(...)` / `def test_*` blocks is allowed without prompting. Modifying or deleting existing committed test assertions, running destructive commands, or editing protected paths (`db/`, `*.sql`, `migrations/`, keystores, build/deploy scripts) triggers an interactive user confirmation prompt (`force_ask`).
3. **Instant Static Feedback (`PostToolUse` hook):** Every `.dart`, `.py` (in-memory `ast.parse`), `.sh`, `.json`, and `.go` edit is checked immediately for syntax/type errors.
4. **Red-Green Verification:** New bugfix/feature test cases must fail against `HEAD` production code and pass with the new production code. Run `./verify_all.sh` (or `./verify_all.sh --suite <name>`, or `./verify_all.sh --live` when touching RPCs or update feeds) for full local verification.
5. **Mandatory Post-Change Artifact Rebuilds (Component-Scoped):** Whenever production code changes in a component (after tests pass, unless the user explicitly says to skip builds), rebuild that component's deployable artifacts before concluding:
   - **UI / Frontend (`frontend/lib/`):** Rebuild sequentially (never in parallel, because `build_flatpak.sh` runs `flutter clean` in Docker):
     1. `./frontend/build_flatpak.sh` (rebuilds `bin/wtt.flatpak` and reinstalls the local user Flatpak)
     2. `./frontend/build_android.sh` (rebuilds `bin/wtt-organizer-release.apk` + sidecar)
     3. `./frontend/build_android.sh --pixel9` (rebuilds `bin/wtt-organizer-pixel9.apk` + sidecar)
   - **Desktop Streaming Server (`wtt_server/`):** Run `./wtt_server/deploy_local.sh` (`/home/geonix/bin/wtt-streaming-server` + restart `wtt_stream_proxy.service`).
   - **Android Server Companion (`wtt_server_app/`):** Run `./wtt_server_app/build_server.sh` (`bin/wtt-server.apk`).
   - Pure test/docs/CI-only edits do not require binary rebuilds.

### Structured Delivery Workflow
- **Bug fixes:** Strictly follow `reproduce -> write failing test (Red) -> fix -> verify (Green)`. Never mask HTTP/RPC errors behind generic UI messages.
- **Multi-file features:** Use `/plan` or `/grill-me` upfront to settle design and acceptance tests before editing, and `/boost` when deeper verification is desired.
