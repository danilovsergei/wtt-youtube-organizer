import json
import os
import shutil
import tempfile
import unittest

from match_start_finder import MatchStartFinder
from ocr_utils import ScoreResult
from wtt_video_processor import WttVideoProcessor


SAMPLE_HLS_PLAYLIST = """#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:5
#EXT-X-MEDIA-SEQUENCE:1687
#EXTINF:5.0,
https://rr18---sn-ib.googlevideo.com/videoplayback/id/P6YRH5tB9Dg.2/itag/231/source/yt_live_broadcast/playlist/index.m3u8/sq/1687/dur/5.000/file/seg.ts
#EXTINF:5.0,
https://rr18---sn-ib.googlevideo.com/videoplayback/id/P6YRH5tB9Dg.2/itag/231/source/yt_live_broadcast/playlist/index.m3u8/sq/1688/dur/5.000/file/seg.ts
#EXTINF:5.0,
https://rr18---sn-ib.googlevideo.com/videoplayback/id/P6YRH5tB9Dg.2/itag/231/source/yt_live_broadcast/playlist/index.m3u8/sq/1689/dur/5.000/file/seg.ts
"""


class FakeIncrementalProcessor(WttVideoProcessor):
    """Fake WttVideoProcessor recording every sampled timestamp/sq for incremental tests."""

    def __init__(self, timeline_fn, head_ts: float, earliest_ts: float = 0.0):
        self.timeline_fn = timeline_fn
        self.head_ts = head_ts
        self.earliest_ts = earliest_ts
        self.extracted_timestamps = []
        self._scores_by_image = {}

    def download_video(self, url, output_dir, cookies_file=None):
        return url

    def fetch_video_info(self, url, cookies_file=None):
        return ("LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Semifinals", "1797130549")

    def get_videos_after(self, after_video_id, max_videos=200, cookies_file=None):
        return []

    def extract_image(self, video_path, timestamp_seconds, output_path):
        self.extracted_timestamps.append(float(timestamp_seconds))
        os.makedirs(os.path.dirname(output_path), exist_ok=True)
        with open(output_path, "wb") as f:
            f.write(b"FAKEJPG")
        self._scores_by_image[output_path] = self.timeline_fn(float(timestamp_seconds))
        return True

    def get_scoreboard(self, image_path, actual_timestamp=0.0):
        score = self._scores_by_image.get(image_path)
        if score is None:
            return ScoreResult(success=False, error="No scoreboard"), ""
        return score, image_path

    def get_video_duration(self, video_path):
        return self.head_ts

    def initialize_scoreboard_model(self):
        return True

    def validate_video_exists(self, video_id):
        return True


class TestLiveStreamScanner(unittest.TestCase):
    def setUp(self):
        self.test_dir = tempfile.mkdtemp(prefix="live_scanner_test_")
        self.state_dir = os.path.join(self.test_dir, "state")
        self.out_dir = os.path.join(self.test_dir, "out")
        os.makedirs(self.state_dir, exist_ok=True)
        os.makedirs(self.out_dir, exist_ok=True)

    def tearDown(self):
        if os.path.exists(self.test_dir):
            shutil.rmtree(self.test_dir)

    def test_parse_hls_playlist_extracts_template_and_head_sq(self):
        from live_stream_scanner import parse_hls_media_playlist

        info = parse_hls_media_playlist(SAMPLE_HLS_PLAYLIST)
        self.assertEqual(info.earliest_playlist_sq, 1687)
        self.assertEqual(info.head_sq, 1689)
        self.assertAlmostEqual(info.seg_duration, 5.0)
        self.assertIn("/sq/{sq}/", info.seg_url_template)
        self.assertEqual(
            info.segment_url(500),
            "https://rr18---sn-ib.googlevideo.com/videoplayback/id/P6YRH5tB9Dg.2/itag/231/source/yt_live_broadcast/playlist/index.m3u8/sq/500/dur/5.000/file/seg.ts",
        )

    def test_earliest_available_sq_binary_search_handles_dvr_rolloff(self):
        from live_stream_scanner import find_earliest_available_sq

        probed = []

        def fake_probe(sq: int) -> bool:
            probed.append(sq)
            return sq >= 500

        earliest = find_earliest_available_sq(fake_probe, low=0, high=1687)
        self.assertEqual(earliest, 500)
        self.assertLessEqual(len(probed), 16)

    def test_discover_live_streams_filters_ceremony_para_spanish(self):
        from live_stream_scanner import filter_live_stream_entries

        entries = [
            {"id": "live_ok", "live_status": "is_live", "title": "LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Finals"},
            {"id": "live_upcoming", "live_status": "is_upcoming", "title": "LIVE! | Upcoming Finals"},
            {"id": "vod_old", "live_status": "was_live", "title": "LIVE! | Day 4 | Session 2"},
            {"id": "live_ceremony", "live_status": "is_live", "title": "LIVE! | Opening Ceremony | WTT 2026"},
            {"id": "live_para", "live_status": "is_live", "title": "LIVE! | WTT Para Slovenia 2026"},
            {"id": "live_spanish", "live_status": "is_live", "title": "LIVE! | Day 5 | ESP Comms"},
        ]

        filtered = filter_live_stream_entries(entries)
        self.assertEqual([e["id"] for e in filtered], ["live_ok"])

    def test_one_off_highlight_filtered_even_if_zero_zero(self):
        # Simulate a single 0:0 / 0:0 replay frame surrounded by No Score frames
        def timeline(ts: float) -> ScoreResult:
            if 350 <= ts <= 370:
                return ScoreResult(
                    success=True,
                    player1="HIGHLIGHT A",
                    player2="HIGHLIGHT B",
                    set1=0,
                    set2=0,
                    game1=0,
                    game2=0,
                )
            return ScoreResult(success=False, error="No scoreboard")

        processor = FakeIncrementalProcessor(timeline, head_ts=800.0)
        finder = MatchStartFinder("fake_live", self.out_dir, processor)
        try:
            matches = finder.find_match_starts()
        finally:
            finder.cleanup()

        self.assertEqual(matches, [])

    def test_incremental_scan_resumes_from_last_scanned_sq_and_persists_state(self):
        from live_stream_scanner import run_incremental_live_scan

        # Match 1 runs 300..1100 (seen at 360, 540, 720, 900, 1080)
        # Commercial break 1150..1700
        # Match 2 starts at 1760 (first coarse sample at 1800 in Run 1, then 1980 & 2160 in Run 2)
        def timeline(ts: float) -> ScoreResult:
            if 300 <= ts <= 1120:
                if ts < 320:
                    return ScoreResult(success=True, player1="WEN RUIBO", player2="MOREGARDH", set1=0, set2=0, game1=0, game2=0)
                return ScoreResult(success=True, player1="WEN RUIBO", player2="MOREGARDH", set1=1, set2=0, game1=2, game2=1)
            if ts >= 1760:
                if ts < 1780:
                    return ScoreResult(success=True, player1="WANG CHUQIN", player2="LIN YUN-JU", set1=0, set2=0, game1=0, game2=0)
                return ScoreResult(success=True, player1="WANG CHUQIN", player2="LIN YUN-JU", set1=0, set2=0, game1=4, game2=2)
            return ScoreResult(success=False, error="No scoreboard")

        # Run 1: head is at 1850s (sq=370). Match 1 has >=3 samples; Match 2 only has 1 sample (at 1800s).
        proc1 = FakeIncrementalProcessor(timeline, head_ts=1850.0)
        res1 = run_incremental_live_scan(
            video_id="P6YRH5tB9Dg",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Semifinals",
            upload_date="1797130549",
            processor=proc1,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=370,
            earliest_sq=0,
            seg_duration=5.0,
        )

        self.assertTrue(res1["is_live"])
        self.assertEqual(res1["live_status"], "is_live")
        self.assertEqual(len(res1["matches"]), 1)
        self.assertEqual(res1["matches"][0]["player1"], "WEN RUIBO")
        m1_sq = res1["matches"][0]["start_sq"]
        self.assertTrue(58 <= m1_sq <= 65)

        state_path = os.path.join(self.state_dir, "P6YRH5tB9Dg.json")
        self.assertTrue(os.path.exists(state_path))
        with open(state_path) as f:
            saved_state = json.load(f)
        self.assertEqual(saved_state["last_scanned_sq"], 360)  # 1800s / 5s

        # Run 2: head advances to 2400s (sq=480). Only sq > 360 (ts > 1800s) should be coarsely scanned!
        proc2 = FakeIncrementalProcessor(timeline, head_ts=2400.0)
        res2 = run_incremental_live_scan(
            video_id="P6YRH5tB9Dg",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Semifinals",
            upload_date="1797130549",
            processor=proc2,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=480,
            earliest_sq=0,
            seg_duration=5.0,
        )

        # Must NOT re-sample old Match 1 region (< 1200s)
        self.assertTrue(all(ts >= 1200.0 for ts in proc2.extracted_timestamps), proc2.extracted_timestamps)
        self.assertEqual(len(res2["matches"]), 2)
        self.assertEqual(res2["matches"][0]["player1"], "WEN RUIBO")
        self.assertEqual(res2["matches"][0]["start_sq"], m1_sq)
        self.assertEqual(res2["matches"][1]["player1"], "WANG CHUQIN")
        self.assertTrue(350 <= res2["matches"][1]["start_sq"] <= 356)

    def test_incremental_scan_promotes_prior_zero_zero_sample_without_crashing(self):
        from live_stream_scanner import run_incremental_live_scan

        # Tick 1 ends RIGHT ON a 0:0 / 0:0 sample at 1800s (sq=360).
        # Because image_path is '' when reloaded on Tick 2, promoting it must NOT raise FileNotFoundError.
        def timeline(ts: float) -> ScoreResult:
            if 1795 <= ts <= 1810:
                return ScoreResult(success=True, player1="MA LONG", player2="FAN ZHENDONG", set1=0, set2=0, game1=0, game2=0)
            if ts > 1810:
                return ScoreResult(success=True, player1="MA LONG", player2="FAN ZHENDONG", set1=0, set2=0, game1=3, game2=2)
            return ScoreResult(success=False, error="No scoreboard")

        proc1 = FakeIncrementalProcessor(timeline, head_ts=1820.0)
        res1 = run_incremental_live_scan(
            video_id="LIVE_ZERO_TAIL",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Finals",
            upload_date="1797130549",
            processor=proc1,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=364,
            earliest_sq=0,
            seg_duration=5.0,
        )
        self.assertEqual(res1["matches"], [])

        proc2 = FakeIncrementalProcessor(timeline, head_ts=2200.0)
        res2 = run_incremental_live_scan(
            video_id="LIVE_ZERO_TAIL",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Finals",
            upload_date="1797130549",
            processor=proc2,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=440,
            earliest_sq=0,
            seg_duration=5.0,
        )
        self.assertEqual(len(res2["matches"]), 1)
        self.assertEqual(res2["matches"][0]["player1"], "MA LONG")
        self.assertEqual(res2["matches"][0]["start_sq"], 360)

    def test_mid_match_stream_start_uses_earliest_sample_instead_of_later_set_break(self):
        from live_stream_scanner import run_incremental_live_scan

        # Mirrors real live stream P6YRH5tB9Dg where YouTube DVR starts at sq=251 (ts=1255)
        # already mid-game-1 (0:0, 10:10), followed by 1:0, a >=300s set-break No Score gap around 1970,
        # and then 1:1 sets. The detected start must be sq=251 (ts=1255), NOT 1970 (1:1 sets)!
        def timeline(ts: float) -> ScoreResult:
            if ts < 1400:
                return ScoreResult(success=True, player1="KUAI MAN", player2="SUN YINGSHA", set1=0, set2=0, game1=10, game2=10)
            if 1400 <= ts < 1850:
                return ScoreResult(success=True, player1="KUAI MAN", player2="SUN YINGSHA", set1=1, set2=0, game1=5, game2=4)
            if 1850 <= ts < 2200:
                return ScoreResult(success=False, error="No scoreboard")
            if 2200 <= ts <= 3000:
                return ScoreResult(success=True, player1="KUAI MAN", player2="SUN YINGSHA", set1=1, set2=1, game1=3, game2=3)
            return ScoreResult(success=False, error="No scoreboard")

        proc = FakeIncrementalProcessor(timeline, head_ts=3100.0, earliest_ts=1255.0)
        res = run_incremental_live_scan(
            video_id="MID_START_LIVE",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Semifinals",
            upload_date="1797130549",
            processor=proc,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=620,
            earliest_sq=251,
            seg_duration=5.0,
        )
        self.assertEqual(len(res["matches"]), 1)
        self.assertEqual(res["matches"][0]["player1"], "KUAI MAN")
        self.assertEqual(res["matches"][0]["start_sq"], 251)
        self.assertEqual(res["matches"][0]["timestamp"], 1255)

    def test_pre_match_promo_at_t0_without_continuity_does_not_suppress_real_match(self):
        from live_stream_scanner import run_incremental_live_scan

        # Single promo frame at t=0 for PLAYER A vs PLAYER B, followed by >15min of No scoreboard,
        # then the actual match PLAYER A vs PLAYER B starting at ts=930s (none of the 180s coarse
        # samples hit 0:0 0:0). The detected start must be ~930s, NOT t=0!
        def timeline(ts: float) -> ScoreResult:
            if ts < 10:
                return ScoreResult(success=True, player1="PLAYER A", player2="PLAYER B", set1=0, set2=0, game1=5, game2=3)
            if 930 <= ts < 945:
                return ScoreResult(success=True, player1="PLAYER A", player2="PLAYER B", set1=0, set2=0, game1=0, game2=0)
            if 945 <= ts <= 1650:
                return ScoreResult(success=True, player1="PLAYER A", player2="PLAYER B", set1=1, set2=0, game1=4, game2=2)
            return ScoreResult(success=False, error="No scoreboard")

        proc = FakeIncrementalProcessor(timeline, head_ts=1700.0)
        res = run_incremental_live_scan(
            video_id="PROMO_AT_ZERO",
            video_title="LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Finals",
            upload_date="1797130549",
            processor=proc,
            state_dir=self.state_dir,
            output_dir=self.out_dir,
            head_sq=340,
            earliest_sq=0,
            seg_duration=5.0,
        )
        self.assertEqual(len(res["matches"]), 1)
        self.assertGreaterEqual(res["matches"][0]["timestamp"], 890)
        self.assertLessEqual(res["matches"][0]["timestamp"], 940)


if __name__ == "__main__":
    unittest.main()
