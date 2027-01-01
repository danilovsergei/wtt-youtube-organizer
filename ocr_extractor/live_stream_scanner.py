"""Incremental YouTube Live Stream HLS scanner using segment-level random access."""

from dataclasses import dataclass
import json
import os
import re
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
from typing import Callable, Dict, List, Optional, Tuple

from match_start_finder import (
    COARSE_INTERVAL_SECONDS,
    MatchStart,
    MatchStartFinder,
    extract_video_id,
    format_timestamp,
)
from ocr_utils import ScoreResult
from prod_video_processor import ProdWttVideoProcessor

_DEFAULT_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
)
_PARA_WORD_RE = re.compile(r"\bpara\b", re.IGNORECASE)
_SQ_IN_URL_RE = re.compile(r"/sq/(\d+)/")
_EXTINF_RE = re.compile(r"#EXTINF:([\d.]+)")
_PREFERRED_LIVE_ITAGS = ("231", "230", "311", "229", "312")


@dataclass
class HlsPlaylistInfo:
    seg_url_template: str
    earliest_playlist_sq: int
    head_sq: int
    seg_duration: float = 5.0

    def segment_url(self, sq: int) -> str:
        return self.seg_url_template.replace("/sq/{sq}/", f"/sq/{int(sq)}/")


def parse_hls_media_playlist(m3u8_text: str) -> HlsPlaylistInfo:
    """Parse an #EXTM3U live media playlist to extract segment template and sq range."""
    extinf_values: List[float] = []
    sqs: List[int] = []
    template: Optional[str] = None

    for raw_line in m3u8_text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        m_inf = _EXTINF_RE.match(line)
        if m_inf:
            try:
                extinf_values.append(float(m_inf.group(1)))
            except ValueError:
                pass
            continue
        if line.startswith("http"):
            m_sq = _SQ_IN_URL_RE.search(line)
            if m_sq:
                sqs.append(int(m_sq.group(1)))
                if template is None:
                    template = _SQ_IN_URL_RE.sub("/sq/{sq}/", line)

    if not sqs or template is None:
        raise ValueError("HLS media playlist contains no segment URLs with /sq/<n>/")

    seg_duration = (sum(extinf_values) / len(extinf_values)) if extinf_values else 5.0
    if seg_duration <= 0:
        seg_duration = 5.0

    return HlsPlaylistInfo(
        seg_url_template=template,
        earliest_playlist_sq=sqs[0],
        head_sq=sqs[-1],
        seg_duration=seg_duration,
    )


def find_earliest_available_sq(
    probe_fn: Callable[[int], bool],
    low: int,
    high: int,
) -> int:
    """Binary search the earliest reachable sq in [low, high]."""
    if low >= high:
        return high
    if probe_fn(low):
        return low

    lo = low
    hi = high
    ans = high
    while lo <= hi:
        mid = (lo + hi) // 2
        if probe_fn(mid):
            ans = mid
            hi = mid - 1
        else:
            lo = mid + 1
    return ans


def should_skip_stream_title(title: str) -> Optional[str]:
    """Return skip reason if a WTT stream title should be excluded, else None."""
    lower = (title or "").lower()
    has_ceremony_or_show = "ceremony" in lower or "show" in lower
    has_finals = "finals" in lower
    if has_ceremony_or_show and not has_finals:
        return "title contains ceremony/show without finals"
    if _PARA_WORD_RE.search(title or ""):
        return "title contains PARA"
    if "spanish" in lower or "esp comms" in lower:
        return "title contains spanish"
    return None


def filter_live_stream_entries(entries: List[dict]) -> List[dict]:
    """Keep only active is_live WTT stream entries passing title filters."""
    filtered: List[dict] = []
    for entry in entries:
        if not entry:
            continue
        if entry.get("live_status") != "is_live":
            continue
        title = entry.get("title") or ""
        if should_skip_stream_title(title):
            continue
        filtered.append(entry)
    return filtered


def _run_ytdlp_extract(
    url: str,
    ydl_opts: dict,
    cookies_file: Optional[str] = None,
) -> Optional[dict]:
    """Run yt-dlp extract_info cookieless first, falling back to cookies on failure."""
    import yt_dlp

    try:
        with yt_dlp.YoutubeDL(dict(ydl_opts)) as ydl:
            return ydl.extract_info(url, download=False)
    except Exception as first_err:
        if cookies_file and os.path.exists(cookies_file):
            print(f"[LIVE_YTDLP] Cookieless failed ({first_err}); retrying with cookies")
            opts_with_cookies = dict(ydl_opts)
            opts_with_cookies["cookiefile"] = cookies_file
            with yt_dlp.YoutubeDL(opts_with_cookies) as ydl:
                return ydl.extract_info(url, download=False)
        raise


def discover_live_streams(
    cookies_file: Optional[str] = None,
    playlist_end: int = 15,
) -> List[dict]:
    """Discover currently active WTT live streams on @WTTGlobal/streams."""
    playlist_url = "https://www.youtube.com/@WTTGlobal/streams"
    ydl_opts = {
        "quiet": True,
        "no_warnings": True,
        "extract_flat": "in_playlist",
        "playlistend": playlist_end,
        "remote_components": ["ejs:github"],
    }
    info = _run_ytdlp_extract(playlist_url, ydl_opts, cookies_file=cookies_file)
    entries = list(info.get("entries") or []) if info else []
    active = filter_live_stream_entries(entries)

    results: List[dict] = []
    for entry in active:
        vid = entry.get("id")
        if not vid:
            continue
        ts = entry.get("release_timestamp") or entry.get("timestamp")
        results.append(
            {
                "video_id": vid,
                "video_title": entry.get("title") or "",
                "upload_date": str(int(ts)) if ts is not None else "",
                "live_status": "is_live",
            }
        )
    return results


def _probe_segment_range(url: str, timeout: float = 8.0) -> bool:
    """Probe whether an HLS segment exists using a small Range GET (never HEAD)."""
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": _DEFAULT_UA,
            "Referer": "https://www.youtube.com/",
            "Range": "bytes=0-1023",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if resp.status not in (200, 206):
                return False
            chunk = resp.read(16)
            return len(chunk) > 0
    except Exception:
        return False


def _download_bytes(url: str, timeout: float = 15.0) -> bytes:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": _DEFAULT_UA,
            "Referer": "https://www.youtube.com/",
        },
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


class LiveHlsVideoProcessor(ProdWttVideoProcessor):
    """Processor that extracts individual frames from a live YouTube HLS stream by sq."""

    def __init__(self, backend: str = None, device: str = "cpu", cropped_dir: str = None):
        super().__init__(backend=backend, device=device, cropped_dir=cropped_dir)
        self.playlist_info: Optional[HlsPlaylistInfo] = None
        self.earliest_sq: int = 0
        self.head_sq: int = 0
        self.seg_duration: float = 5.0
        self.video_id: str = ""
        self.upload_date: str = ""
        self.is_live: bool = False
        self.live_status: str = ""
        self._segment_cache: Dict[int, str] = {}
        self._temp_dir = tempfile.mkdtemp(prefix="live_hls_segs_")

    def cleanup_segments(self):
        for p in list(self._segment_cache.values()):
            try:
                if os.path.exists(p):
                    os.remove(p)
            except OSError:
                pass
        self._segment_cache.clear()
        if os.path.exists(self._temp_dir):
            try:
                os.rmdir(self._temp_dir)
            except OSError:
                pass

    def resolve_live_stream(
        self,
        youtube_url: str,
        cookies_file: Optional[str] = None,
        prior_earliest_sq: Optional[int] = None,
    ) -> bool:
        """Resolve live HLS playlist info and DVR boundaries. Returns False if stream is no longer live."""
        self.video_id = extract_video_id(youtube_url)
        ydl_opts = {
            "quiet": True,
            "no_warnings": True,
            "skip_download": True,
            "remote_components": ["ejs:github"],
        }
        info = _run_ytdlp_extract(youtube_url, ydl_opts, cookies_file=cookies_file)
        if not info:
            raise RuntimeError(f"Empty yt-dlp metadata for live stream {self.video_id}")

        self.video_title = info.get("title") or ""
        ts = info.get("release_timestamp") or info.get("timestamp")
        self.upload_date = str(int(ts)) if ts is not None else str(int(time.time()))
        self.live_status = str(info.get("live_status") or "")
        self.is_live = bool(info.get("is_live")) or self.live_status == "is_live"
        if not self.is_live:
            return False

        formats = info.get("formats") or []
        by_id = {str(f.get("format_id")): f for f in formats if f.get("url")}
        chosen = None
        for pref in _PREFERRED_LIVE_ITAGS:
            cand = by_id.get(pref)
            if cand and ("m3u8" in str(cand.get("protocol") or "") or ".m3u8" in str(cand.get("url") or "")):
                chosen = cand
                break
        if chosen is None:
            for f in formats:
                if "m3u8" in str(f.get("protocol") or "") and str(f.get("vcodec") or "none") != "none":
                    chosen = f
                    break
        if chosen is None:
            raise RuntimeError(f"No HLS video format found for live stream {self.video_id}")

        m3u8_text = _download_bytes(chosen["url"], timeout=15.0).decode("utf-8", errors="replace")
        playlist = parse_hls_media_playlist(m3u8_text)
        self.playlist_info = playlist
        self.head_sq = playlist.head_sq
        self.seg_duration = playlist.seg_duration

        probe_low = prior_earliest_sq if (prior_earliest_sq is not None and prior_earliest_sq > 0) else 0
        probe_low = min(probe_low, playlist.earliest_playlist_sq)
        self.earliest_sq = find_earliest_available_sq(
            lambda sq: _probe_segment_range(playlist.segment_url(sq)),
            low=probe_low,
            high=playlist.earliest_playlist_sq,
        )
        return True

    def get_video_duration(self, video_path: str) -> float:
        return float(self.head_sq) * self.seg_duration

    def extract_image(self, video_path: str, timestamp_seconds: float, output_path: str) -> bool:
        if self.playlist_info is None:
            return False
        sq = int(round(timestamp_seconds / self.seg_duration))
        sq = max(self.earliest_sq, min(self.head_sq, sq))

        seg_path = self._segment_cache.get(sq)
        if not seg_path or not os.path.exists(seg_path):
            seg_url = self.playlist_info.segment_url(sq)
            try:
                data = _download_bytes(seg_url, timeout=15.0)
            except Exception:
                return False
            if not data:
                return False
            seg_path = os.path.join(self._temp_dir, f"{self.video_id}_sq_{sq}.ts")
            with open(seg_path, "wb") as f:
                f.write(data)
            self._segment_cache[sq] = seg_path

        cmd = ["ffmpeg", "-y", "-i", seg_path, "-frames:v", "1", "-q:v", "2", output_path]
        try:
            subprocess.run(cmd, capture_output=True, check=True)
            return os.path.exists(output_path)
        except subprocess.CalledProcessError:
            return False


def _serialize_score_sample(ts: float, result: ScoreResult, seg_duration: float) -> dict:
    return {
        "sq": int(round(ts / seg_duration)) if seg_duration > 0 else 0,
        "ts": float(ts),
        "success": bool(result.success),
        "player1": result.player1 or "",
        "set1": int(result.set1 or 0),
        "game1": int(result.game1 or 0),
        "player2": result.player2 or "",
        "set2": int(result.set2 or 0),
        "game2": int(result.game2 or 0),
        "error": result.error or "",
    }


def _deserialize_score_sample(item: dict) -> Tuple[float, ScoreResult, str, str]:
    res = ScoreResult(
        success=bool(item.get("success")),
        player1=item.get("player1", ""),
        set1=int(item.get("set1", 0)),
        game1=int(item.get("game1", 0)),
        player2=item.get("player2", ""),
        set2=int(item.get("set2", 0)),
        game2=int(item.get("game2", 0)),
        error=item.get("error", ""),
    )
    return (float(item.get("ts", 0.0)), res, "", "")


def _serialize_match(match: MatchStart, seg_duration: float) -> dict:
    start_sq = int(round(match.timestamp_seconds / seg_duration)) if seg_duration > 0 else 0
    return {
        "timestamp": int(round(match.timestamp_seconds)),
        "start_sq": start_sq,
        "player1": match.player1,
        "player2": match.player2,
    }


def run_incremental_live_scan(
    video_id: str,
    video_title: str,
    upload_date: str,
    processor,
    state_dir: str,
    output_dir: str,
    head_sq: int,
    earliest_sq: int = 0,
    seg_duration: float = 5.0,
) -> dict:
    """Run one incremental live scan pass, persist checkpoint state, and return VideoJSON dict."""
    os.makedirs(state_dir, exist_ok=True)
    os.makedirs(output_dir, exist_ok=True)
    state_path = os.path.join(state_dir, f"{video_id}.json")

    prior_state = {}
    if os.path.exists(state_path):
        with open(state_path, "r") as f:
            prior_state = json.load(f)

    prior_samples = [_deserialize_score_sample(s) for s in prior_state.get("coarse_samples", [])]
    prior_matches = [
        MatchStart(
            timestamp_seconds=float(m["timestamp"]),
            timestamp_formatted=format_timestamp(float(m["timestamp"])),
            player1=m["player1"],
            player2=m["player2"],
            image_path="",
        )
        for m in prior_state.get("found_matches", [])
    ]

    coarse_step_sq = max(1, int(round(COARSE_INTERVAL_SECONDS / seg_duration)))
    if prior_samples:
        last_scanned_sq = int(prior_state.get("last_scanned_sq", 0))
        next_sq = max(earliest_sq, last_scanned_sq + coarse_step_sq)
    else:
        last_scanned_sq = max(0, earliest_sq - 1)
        next_sq = earliest_sq

    start_ts = float(next_sq) * seg_duration
    end_ts = float(head_sq) * seg_duration

    if hasattr(processor, "video_title"):
        processor.video_title = video_title

    finder = MatchStartFinder(video_path=video_id, output_dir=output_dir, processor=processor)
    finder.video_duration = end_ts
    try:
        if start_ts <= end_ts:
            found_matches, merged_samples, _ = finder.find_match_starts_incremental(
                prior_coarse_samples=prior_samples,
                prior_found_matches=prior_matches,
                start_ts=start_ts,
                end_ts=end_ts,
            )
        else:
            found_matches = prior_matches
            merged_samples = prior_samples
    finally:
        finder.cleanup()
        if hasattr(processor, "cleanup_segments"):
            processor.cleanup_segments()

    serialized_matches = [_serialize_match(m, seg_duration) for m in found_matches]
    if start_ts <= end_ts:
        sampled_count = int((end_ts - start_ts) // COARSE_INTERVAL_SECONDS) + 1
        new_last_ts = start_ts + (sampled_count - 1) * COARSE_INTERVAL_SECONDS
        last_scanned_sq = int(round(new_last_ts / seg_duration))

    serialized_samples = [_serialize_score_sample(ts, res, seg_duration) for (ts, res, _, _) in merged_samples]
    new_state = {
        "video_id": video_id,
        "video_title": video_title,
        "upload_date": upload_date,
        "earliest_sq": earliest_sq,
        "head_sq": head_sq,
        "last_scanned_sq": last_scanned_sq,
        "seg_duration": seg_duration,
        "last_checked_at": int(time.time()),
        "coarse_samples": serialized_samples,
        "found_matches": serialized_matches,
    }
    tmp_state = f"{state_path}.tmp"
    with open(tmp_state, "w") as f:
        json.dump(new_state, f, indent=2)
    os.replace(tmp_state, state_path)

    return {
        "video_id": video_id,
        "video_title": video_title,
        "upload_date": upload_date,
        "video_duration": int(round(end_ts)),
        "is_live": True,
        "live_status": "is_live",
        "live_head_sq": head_sq,
        "matches": serialized_matches,
    }
