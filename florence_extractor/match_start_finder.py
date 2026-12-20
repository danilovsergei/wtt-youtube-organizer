#!/usr/bin/env python3
"""
Match Start Finder - Efficiently finds match start timestamps (0:0 sets, 0:0 game)
in table tennis video streams using a multi-phase search strategy.

Strategy:
1. Coarse Scan: Sample every 3 minutes to identify active match regions
2. Binary Search: Find exact match start transitions (no-score → 0:0)
3. In-Match Detection: Find new game starts within matches
4. Retry Logic: Handle frames without score overlay

Usage:
    # Local video
    python match_start_finder.py --local_video "/path/to/video.mp4"

    # YouTube video (downloads first, then processes)
    python match_start_finder.py --youtube_video "https://youtube.com/watch?v=..."

    # With backend selection
    python match_start_finder.py --local_video "/path/to/video.mp4" --backend openvino
"""

from ocr_utils import parse_score, ScoreResult, normalize_text, is_similar
import argparse
import json
import os
import re
import subprocess
import sys
from wtt_video_processor import WttVideoProcessor
from prod_video_processor import ProdWttVideoProcessor
from test_video_processor import TestWttVideoProcessor
ALL_BACKENDS = ["pytorch-cpu"]
BACKEND_PYTORCH = "pytorch-cpu"
BACKEND_OPENVINO = "openvino"
def get_default_backend(args=None): return "pytorch-cpu"
def get_device(args=None): return "cuda"

import tempfile
import shutil
import time
import traceback
import uuid
from dataclasses import dataclass
from datetime import datetime
from typing import Optional, List, Tuple
from unittest.mock import MagicMock

# Add script directory to path for imports
SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if SCRIPT_DIR not in sys.path:
    sys.path.insert(0, SCRIPT_DIR)


# Configuration for cropping (same as score_extractor.py)
BOTTOM_PERCENT = 0.14  # Fraction of height to crop from the bottom
LEFT_PERCENT = 0.40    # Fraction of width to crop from the left


def levenshtein_distance(s1: str, s2: str) -> int:
    """Calculate Levenshtein (edit) distance between two strings."""
    if len(s1) < len(s2):
        return levenshtein_distance(s2, s1)

    if len(s2) == 0:
        return len(s1)

    previous_row = range(len(s2) + 1)
    for i, c1 in enumerate(s1):
        current_row = [i + 1]
        for j, c2 in enumerate(s2):
            # j+1 instead of j since previous_row and current_row are 1 longer
            insertions = previous_row[j + 1] + 1
            deletions = current_row[j] + 1
            substitutions = previous_row[j] + (c1 != c2)
            current_row.append(min(insertions, deletions, substitutions))
        previous_row = current_row

    return previous_row[-1]


def check_ocr_name_variance(
    prev_name: str, curr_name: str,
    timestamp: str, cropped_path: str = ""
) -> None:
    """
    Check if two player names differ by only 1 character.
    Prints a greppable warning: [OCR_NAME_VARIANCE]
    """
    distance = levenshtein_distance(
        prev_name.upper(), curr_name.upper())
    if distance == 1:
        img_suffix = ""
        if cropped_path:
            # Show <video_id>/filename for easy copy
            parent = os.path.basename(
                os.path.dirname(cropped_path))
            fname = os.path.basename(cropped_path)
            img_suffix = f", {parent}/{fname}"
        print(
            f"[OCR_NAME_VARIANCE] at {timestamp}: "
            f"'{prev_name}' vs '{curr_name}' "
            f"(edit distance=1){img_suffix}")


# Search strategy parameters
COARSE_INTERVAL_SECONDS = 180  # 3 minutes between coarse samples
BINARY_SEARCH_PRECISION = 10   # Stop binary search when interval < 10 seconds
MAX_RETRIES_PER_TIMESTAMP = 3  # Max retries for empty frames
RETRY_OFFSET_SECONDS = 5       # Offset for retry attempts
MIN_BREAK_DURATION = 300       # Minimum 5 minutes break between matches
# Max points to consider as "early match" - covers most of first game
MAX_EARLY_GAME_POINTS = 15
# Seconds per point for approximation (used to calculate offset)
SECONDS_PER_POINT = 16


@dataclass
class MatchStart:
    """Represents a found match start."""
    timestamp_seconds: float
    timestamp_formatted: str
    player1: str
    player2: str
    image_path: str


def format_timestamp(seconds: float) -> str:
    """Convert seconds to HH:MM:SS format."""
    hours = int(seconds // 3600)
    minutes = int((seconds % 3600) // 60)
    secs = int(seconds % 60)
    return f"{hours:02d}:{minutes:02d}:{secs:02d}"


class MatchStartFinder:
    """Main class implementing the multi-phase search strategy."""

    def __init__(self, video_path: str, output_dir: str, processor: WttVideoProcessor):
        self.video_path = video_path
        self.output_dir = output_dir
        self.processor = processor
        self.temp_dir = tempfile.mkdtemp(prefix="match_finder_")
        self.found_matches: List[MatchStart] = []
        self.video_duration: float = 0.0

    def cleanup(self):
        """Remove temporary directory."""
        if os.path.exists(self.temp_dir):
            shutil.rmtree(self.temp_dir)

    def _get_temp_image_path(self, timestamp: float) -> str:
        """Generate a temporary image path for a timestamp."""
        return os.path.join(self.temp_dir, f"frame_{timestamp:.1f}.jpg")

    def _extract_and_analyze(self, timestamp: float,
                             retry: int = 0
                             ) -> Tuple[ScoreResult, str, str]:
        """Extract frame and analyze score with retry logic.

        Returns:
            Tuple of (ScoreResult, frame_image_path,
                      cropped_image_path)
        """
        actual_timestamp = timestamp + (retry * RETRY_OFFSET_SECONDS)
        image_path = self._get_temp_image_path(actual_timestamp)

        if not self.processor.extract_image(self.video_path, actual_timestamp, image_path):
            return (ScoreResult(success=False, error="Frame extraction failed"), "", "")

        result, cropped_path = self.processor.get_scoreboard(image_path, actual_timestamp)
        return result, image_path, cropped_path

    def _analyze_with_retry(
            self, timestamp: float
    ) -> Tuple[ScoreResult, str, str, float]:
        """Analyze timestamp with retry logic.

        Returns:
            Tuple of (ScoreResult, frame_path,
                      cropped_path, actual_ts)
        """
        for retry in range(MAX_RETRIES_PER_TIMESTAMP):
            actual_ts = timestamp + (
                retry * RETRY_OFFSET_SECONDS)
            result, image_path, cropped_path = (
                self._extract_and_analyze(
                    timestamp, retry))

            if result.success:
                return (result, image_path,
                        cropped_path, actual_ts)

            # Try negative offset on second retry
            if retry == 1:
                actual_ts = (
                    timestamp - RETRY_OFFSET_SECONDS)
                result, image_path, cropped_path = (
                    self._extract_and_analyze(
                        timestamp
                        - RETRY_OFFSET_SECONDS, 0))
                if result.success:
                    return (result, image_path,
                            cropped_path, actual_ts)
        return (ScoreResult(
            success=False,
            error="All retries failed"),
            "", "", timestamp)

    def _save_match_image(self, temp_path: str, timestamp: float,
                          player1: str, player2: str) -> str:
        """Save match start image to output directory."""
        # Clean player names for filename
        p1_clean = re.sub(r'[^\w\-]', '_', player1)[:20]
        p2_clean = re.sub(r'[^\w\-]', '_', player2)[:20]
        ts_str = format_timestamp(timestamp).replace(':', '-')

        filename = f"match_{ts_str}_{p1_clean}_vs_{p2_clean}.jpg"
        output_path = os.path.join(self.output_dir, filename)

        if temp_path and os.path.exists(temp_path):
            shutil.copy2(temp_path, output_path)
            return output_path

        # Deserialized prior samples have no temp_path; re-extract on demand if reachable.
        if self.processor.extract_image(self.video_path, timestamp, output_path):
            return output_path
        return ""

    def _binary_search_match_start(self, start_ts: float, end_ts: float,
                                   end_result: ScoreResult = None,
                                   end_image: str = "") -> Optional[MatchStart]:
        original_start_ts = start_ts
        """
        Binary search to find exact match start between two timestamps.
        If 0:0 is not found, falls back to the earliest score seen in the new match
        and approximates the start time.

        start_ts: Last known no-score or previous match timestamp
        end_ts: First known score visible timestamp
        end_result: ScoreResult from the coarse scan at end_ts (used as fallback)
        end_image: Image path from the coarse scan at end_ts
        """
        print(
            f"  Binary search between {format_timestamp(start_ts)} "
            f"and {format_timestamp(end_ts)}")

        best_match: Optional[MatchStart] = None
        earliest_score: Optional[Tuple[float, ScoreResult, str]] = None
        earliest_early_score: Optional[Tuple[float, ScoreResult, str]] = None
        
        # Seed with end-point coarse-scan score as absolute fallback
        if end_result and end_result.success:
            earliest_score = (end_ts, end_result, end_image)
            if end_result.is_early_match():
                earliest_early_score = earliest_score

        while (end_ts - start_ts) > BINARY_SEARCH_PRECISION:
            mid_ts = (start_ts + end_ts) / 2
            result, image_path, _, actual_ts = (
                self._analyze_with_retry(mid_ts))

            if result.success:
                # If we see a score, but it's from a completely different match
                # than what we are looking for (end_result), it means we are too early!
                if end_result and self._players_changed(result, end_result):
                    start_ts = mid_ts
                    continue

                if earliest_score is None or actual_ts < earliest_score[0]:
                    earliest_score = (actual_ts, result, image_path)
                
                if result.is_early_match():
                    if earliest_early_score is None or actual_ts < earliest_early_score[0]:
                        earliest_early_score = (actual_ts, result, image_path)

                if result.is_match_start():
                    # Found a 0:0 score, search earlier for the earliest one
                    best_match = MatchStart(
                        timestamp_seconds=actual_ts,
                        timestamp_formatted=format_timestamp(actual_ts),
                        player1=result.player1,
                        player2=result.player2,
                        image_path=image_path
                    )
                    end_ts = mid_ts
                elif result.total_points() > 0 or result.set1 > 0 or result.set2 > 0:
                    # Score already progressed in the correct match, start is earlier
                    end_ts = mid_ts
                else:
                    end_ts = mid_ts
            else:
                # No score visible, match start is later
                start_ts = mid_ts

        fallback_score = earliest_early_score if earliest_early_score is not None else earliest_score

        # If no exact 0:0 found, use earliest score seen with offset
        if best_match is None and fallback_score is not None:
            early_ts, early_result, early_image = fallback_score
            # Calculate offset based on points played and sets played
            set_points = (early_result.set1 + early_result.set2) * 18
            points = early_result.total_points() if early_result.total_points() >= 0 else 0
            
            total_estimated_points = set_points + points
            offset = total_estimated_points * SECONDS_PER_POINT
            
            # The start of the match CANNOT mathematically be earlier than the original start boundary
            # (which is the timestamp of the last known 'No Score' or the end of the previous match)
            approx_ts = max(original_start_ts, early_ts - offset)
            
            print(f"    Using earliest score {early_result.player1} {early_result.set1}:{early_result.set2} {early_result.player2}, Game {early_result.game1}:{early_result.game2} at {format_timestamp(early_ts)}, "
                  f"approximating start at {format_timestamp(approx_ts)} "
                  f"(-{offset}s for est. {total_estimated_points} points)")
            best_match = MatchStart(
                timestamp_seconds=approx_ts,
                timestamp_formatted=format_timestamp(approx_ts),
                player1=early_result.player1,
                player2=early_result.player2,
                image_path=early_image
            )

        return best_match

    def _search_backward_for_game_starts(self, timestamp: float,
                                         current_score: ScoreResult) -> List[MatchStart]:
        """Search backward from a non-zero score to find game starts."""
        game_starts = []

        # Estimate time to go back based on current game score
        # ~16 seconds per point
        points_played = current_score.total_points()
        estimated_game_time = points_played * 16 + 30  # Add buffer

        search_start = max(0, timestamp - estimated_game_time)

        result, image_path, _, actual_ts = (
            self._analyze_with_retry(search_start))

        if result.success and result.is_game_start():
            # Check if it's also a match start (0:0 sets)
            if result.is_match_start():
                game_starts.append(MatchStart(
                    timestamp_seconds=actual_ts,
                    timestamp_formatted=format_timestamp(actual_ts),
                    player1=result.player1,
                    player2=result.player2,
                    image_path=image_path
                ))

        return game_starts

    def _analyze_coarse_samples(
        self,
        coarse_samples: List[Tuple[float, ScoreResult, str, str]],
        skip_already_found_in_binary_search: bool = False,
    ) -> None:
        """Run Phase 1.5 highlight filtering and Phase 2 match-start binary search."""
        print(f"\n=== Phase 1.5: Filtering Highlight Reels & False Positives ===")
        matchup_counts = []
        for _, result, _, _ in coarse_samples:
            if not result.success:
                continue
            found = False
            for m in matchup_counts:
                if (is_similar(result.player1, m['p1']) and is_similar(result.player2, m['p2'])) or \
                   (is_similar(result.player1, m['p2']) and is_similar(result.player2, m['p1'])):
                    m['count'] += 1
                    found = True
                    break
            if not found:
                matchup_counts.append({'p1': result.player1, 'p2': result.player2, 'count': 1})

        valid_matchups = []
        for m in matchup_counts:
            # We require a match to be seen at least 3 times (~9 minutes of broadcast time)
            # to be considered a real match rather than a highlight or extended analysis graphic.
            if m['count'] >= 3:
                valid_matchups.append(m)
                print(f"  Valid Matchup: {m['p1']} vs {m['p2']} (seen {m['count']} times)")
            else:
                print(f"  Filtered Highlight/Ad: {m['p1']} vs {m['p2']} (seen {m['count']} times)")

        def is_valid_matchup(result):
            if not result.success:
                return False
            for m in valid_matchups:
                if (is_similar(result.player1, m['p1']) and is_similar(result.player2, m['p2'])) or \
                   (is_similar(result.player1, m['p2']) and is_similar(result.player2, m['p1'])):
                    return True
            return False

        for i in range(len(coarse_samples)):
            result = coarse_samples[i][1]
            if result.success and not is_valid_matchup(result):
                # Treat highlight reels and false positives as 'No Score' commercial breaks
                result.success = False

        def promote_sample(sample_ts: float, sample_res: ScoreResult, sample_img: str, msg_prefix: str) -> None:
            candidate = MatchStart(
                timestamp_seconds=sample_ts,
                timestamp_formatted=format_timestamp(sample_ts),
                player1=sample_res.player1,
                player2=sample_res.player2,
                image_path=sample_img,
            )
            if not self._is_duplicate(candidate):
                print(f"{msg_prefix} ({format_timestamp(sample_ts)})")
                candidate.image_path = self._save_match_image(
                    sample_img, sample_ts, sample_res.player1, sample_res.player2
                )
                self.found_matches.append(candidate)

        # Promote exact 0:0 coarse samples only AFTER Phase 1.5 filters one-off highlights
        for actual_ts, result, image_path, _ in coarse_samples:
            if result.success and result.is_match_start():
                promote_sample(actual_ts, result, image_path, "    → Found match start at")

        # If the stream/DVR starts mid-match with a valid matchup already visible at coarse_samples[0]
        # (and corroborated by at least one of the next 1-2 coarse samples so pre-match promos are ignored),
        # record the earliest available point so Phase 2 doesn't latch onto a later set break.
        if coarse_samples:
            first_ts, first_result, first_image, _ = coarse_samples[0]
            if first_result.success:
                has_continuity = any(
                    s[1].success and (
                        (is_similar(first_result.player1, s[1].player1) and is_similar(first_result.player2, s[1].player2)) or
                        (is_similar(first_result.player1, s[1].player2) and is_similar(first_result.player2, s[1].player1))
                    )
                    for s in coarse_samples[1:3]
                )
                if has_continuity:
                    promote_sample(first_ts, first_result, first_image, "    → Match already in progress at stream start")

        # Phase 2: Find transitions and binary search
        phase2_start = time.time()
        print(f"\n=== Phase 2: Binary Search for Match Starts ===")
        print(f"Started at: {datetime.now().strftime('%H:%M:%S')}")

        def should_skip_candidate(result: ScoreResult, approx_ts: float) -> bool:
            if not skip_already_found_in_binary_search:
                return False
            probe = MatchStart(
                timestamp_seconds=approx_ts,
                timestamp_formatted=format_timestamp(approx_ts),
                player1=result.player1,
                player2=result.player2,
                image_path="",
            )
            return self._is_duplicate(probe)

        for i in range(1, len(coarse_samples)):
            prev_ts, prev_result, _, _ = coarse_samples[i - 1]
            curr_ts, curr_result, curr_image, _ = coarse_samples[i]

            # Detect transition: no score → score visible
            if not prev_result.success and curr_result.success:
                no_score_start = prev_ts
                for j in range(i - 2, -1, -1):
                    if not coarse_samples[j][1].success:
                        no_score_start = coarse_samples[j][0]
                    else:
                        break

                last_success_ts = 0
                for j in range(i - 1, -1, -1):
                    if coarse_samples[j][1].success:
                        last_success_ts = coarse_samples[j][0]
                        break

                gap_duration = curr_ts - last_success_ts
                if gap_duration < MIN_BREAK_DURATION:
                    print(f"\n  Skipping short gap at {format_timestamp(prev_ts)} "
                          f"({gap_duration:.0f}s < {MIN_BREAK_DURATION}s)")
                    continue

                if should_skip_candidate(curr_result, curr_ts):
                    continue

                print(f"\nTransition detected between "
                      f"{format_timestamp(no_score_start)} and "
                      f"{format_timestamp(curr_ts)} "
                      f"(break: {gap_duration:.0f}s)")

                match_start = self._binary_search_match_start(
                    no_score_start, curr_ts,
                    end_result=curr_result, end_image=curr_image)
                if match_start and not self._is_duplicate(match_start):
                    saved_path = self._save_match_image(
                        match_start.image_path, match_start.timestamp_seconds,
                        match_start.player1, match_start.player2)
                    match_start.image_path = saved_path
                    self.found_matches.append(match_start)
                    print(
                        f"  → Confirmed match start at "
                        f"{match_start.timestamp_formatted}")

            # Detect player change (different match, same visibility)
            elif (prev_result.success and curr_result.success and
                  self._players_changed(prev_result, curr_result)):
                if should_skip_candidate(curr_result, curr_ts):
                    continue

                print(f"\nPlayer change detected between "
                      f"{format_timestamp(prev_ts)} and "
                      f"{format_timestamp(curr_ts)}")

                match_start = self._binary_search_match_start(
                    prev_ts, curr_ts,
                    end_result=curr_result, end_image=curr_image)
                if match_start and not self._is_duplicate(match_start):
                    saved_path = self._save_match_image(
                        match_start.image_path, match_start.timestamp_seconds,
                        match_start.player1, match_start.player2)
                    match_start.image_path = saved_path
                    self.found_matches.append(match_start)
                    print(
                        f"  → Confirmed match start at "
                        f"{match_start.timestamp_formatted}")

            # Detect score reset (set count decreased = new match)
            elif (prev_result.success and curr_result.success and
                  self._score_reset_detected(prev_result, curr_result)):
                if should_skip_candidate(curr_result, curr_ts):
                    continue

                print(f"\nScore reset detected between {format_timestamp(prev_ts)} "
                      f"and {format_timestamp(curr_ts)}")

                match_start = self._binary_search_match_start(
                    prev_ts, curr_ts,
                    end_result=curr_result, end_image=curr_image)
                if match_start and not self._is_duplicate(match_start):
                    saved_path = self._save_match_image(
                        match_start.image_path, match_start.timestamp_seconds,
                        match_start.player1, match_start.player2)
                    match_start.image_path = saved_path
                    self.found_matches.append(match_start)
                    print(
                        f"  → Confirmed match start at {match_start.timestamp_formatted}")

        self.found_matches.sort(key=lambda m: m.timestamp_seconds)
        phase2_duration = time.time() - phase2_start
        print(f"Phase 2 completed in {phase2_duration:.1f} seconds")

    def find_match_starts(self) -> List[MatchStart]:
        """
        Main method to find all match starts in the video.
        Implements the multi-phase search strategy.
        """
        total_start_time = time.time()

        if not self.processor.initialize_scoreboard_model():
            raise RuntimeError("Failed to initialize score extractor (model weights missing or corrupt)")

        duration = self.processor.get_video_duration(self.video_path)
        self.video_duration = duration
        if duration <= 0:
            print("Could not determine video duration")
            return []

        print(
            f"\nVideo duration: {format_timestamp(duration)} "
            f"({duration:.0f} seconds)")
        print(f"Using coarse interval: {COARSE_INTERVAL_SECONDS} seconds")

        # Phase 1: Coarse scan
        phase1_start = time.time()
        print(f"\n=== Phase 1: Coarse Scan ===")
        print(f"Started at: {datetime.now().strftime('%H:%M:%S')}")
        coarse_samples: List[Tuple[float, ScoreResult, str, str]] = []

        timestamp = 0
        while timestamp < duration:
            ts_fmt = format_timestamp(timestamp)
            print(f"  Sampling at {ts_fmt}...", end=" ")
            result, image_path, cropped_path, actual_ts = self._analyze_with_retry(timestamp)

            if result.success:
                img_info = ""
                if cropped_path:
                    full_path = os.path.abspath(cropped_path)
                    img_info = f", {full_path}"
                print(
                    f"Score: {result.player1} "
                    f"{result.set1}:{result.set2} "
                    f"{result.player2}, "
                    f"Game: {result.game1}:{result.game2}{img_info}")

                if coarse_samples:
                    prev_result = coarse_samples[-1][1]
                    if prev_result.success:
                        check_ocr_name_variance(
                            prev_result.player1, result.player1,
                            format_timestamp(actual_ts), cropped_path)
                        check_ocr_name_variance(
                            prev_result.player2, result.player2,
                            format_timestamp(actual_ts), cropped_path)
            else:
                print(f"No score: {result.error}")

            coarse_samples.append((actual_ts, result, image_path, cropped_path))
            timestamp += COARSE_INTERVAL_SECONDS

        phase1_duration = time.time() - phase1_start
        print(f"Phase 1 completed in {phase1_duration:.1f} seconds")

        self._analyze_coarse_samples(coarse_samples, skip_already_found_in_binary_search=False)

        # Collect all unique player pairs seen during coarse scan
        seen_pairs: List[Tuple[str, str, str]] = []
        for ts, result, _, _ in coarse_samples:
            if not result.success:
                continue
            p1, p2 = result.player1, result.player2
            already_seen = False
            for sp1, sp2, _ in seen_pairs:
                if ((is_similar(p1, sp1) and is_similar(p2, sp2)) or
                        (is_similar(p1, sp2) and is_similar(p2, sp1))):
                    already_seen = True
                    break
            if not already_seen:
                seen_pairs.append((p1, p2, format_timestamp(ts)))

        for sp1, sp2, first_seen_ts in seen_pairs:
            found = False
            for m in self.found_matches:
                if ((is_similar(sp1, m.player1) and is_similar(sp2, m.player2)) or
                        (is_similar(sp1, m.player2) and is_similar(sp2, m.player1))):
                    found = True
                    break
            if not found:
                print(f"[MATCH_SKIPPED_WARNING] Players '{sp1}' vs "
                      f"'{sp2}' seen at {first_seen_ts} but no match "
                      f"start found in output")

        total_duration = time.time() - total_start_time
        print("\n=== Summary ===")
        print(f"Phase 1 (Coarse Scan): {phase1_duration:.1f} seconds")
        print(f"Total time: {total_duration:.1f} seconds")
        print(f"Match starts found: {len(self.found_matches)}")

        return self.found_matches

    def find_match_starts_incremental(
        self,
        prior_coarse_samples: List[Tuple[float, ScoreResult, str, str]],
        prior_found_matches: List[MatchStart],
        start_ts: float,
        end_ts: float,
    ) -> Tuple[List[MatchStart], List[Tuple[float, ScoreResult, str, str]], float]:
        """Incrementally sample [start_ts, end_ts], merge with prior state, and detect newly confirmed matches."""
        import copy

        self.found_matches = list(prior_found_matches)
        raw_coarse_samples: List[Tuple[float, ScoreResult, str, str]] = list(prior_coarse_samples)
        last_sampled_ts = raw_coarse_samples[-1][0] if raw_coarse_samples else -COARSE_INTERVAL_SECONDS

        if start_ts <= end_ts:
            if not self.processor.initialize_scoreboard_model():
                raise RuntimeError("Failed to initialize score extractor (model weights missing or corrupt)")

            phase1_start = time.time()
            print(f"\n=== Incremental Coarse Scan ({format_timestamp(start_ts)} .. {format_timestamp(end_ts)}) ===")
            timestamp = start_ts
            while timestamp <= end_ts:
                ts_fmt = format_timestamp(timestamp)
                print(f"  Sampling at {ts_fmt}...", end=" ")
                result, image_path, cropped_path, actual_ts = self._analyze_with_retry(timestamp)
                if result.success:
                    print(
                        f"Score: {result.player1} "
                        f"{result.set1}:{result.set2} "
                        f"{result.player2}, "
                        f"Game: {result.game1}:{result.game2}")
                else:
                    print(f"No score: {result.error}")

                raw_coarse_samples.append((actual_ts, result, image_path, cropped_path))
                last_sampled_ts = timestamp
                timestamp += COARSE_INTERVAL_SECONDS
            print(f"Incremental Phase 1 completed in {time.time() - phase1_start:.1f}s")

        # Run Phase 1.5 + Phase 2 on shallow copies so ongoing matches (<3 samples) keep raw scores in persisted state
        algo_samples = [
            (ts, copy.copy(res), img, crop) for (ts, res, img, crop) in raw_coarse_samples
        ]
        self._analyze_coarse_samples(algo_samples, skip_already_found_in_binary_search=True)
        return self.found_matches, raw_coarse_samples, last_sampled_ts

    def _is_duplicate(self, match: MatchStart) -> bool:
        """Check if match start already found (within MIN_BREAK_DURATION or same player pair)."""

        for existing in self.found_matches:
            # Duplicate if same player pair (regardless of timestamp)
            # Use is_similar to allow 1 character drop leniency in matching pairs
            players_match_straight = (is_similar(match.player1, existing.player1) and
                                      is_similar(match.player2, existing.player2))
            players_match_swapped = (is_similar(match.player1, existing.player2) and
                                     is_similar(match.player2, existing.player1))

            if players_match_straight or players_match_swapped:
                return True

            # If at least ONE player matches or is similar, and the detected starts are within
            # the same broadcast session (<45m), consider it duplicate
            one_player_same = (is_similar(match.player1, existing.player1) or
                               is_similar(match.player2, existing.player2) or
                               is_similar(match.player1, existing.player2) or
                               is_similar(match.player2, existing.player1))
            if one_player_same and abs(existing.timestamp_seconds - match.timestamp_seconds) < 2700:
                return True

            # Duplicate if too close in time
            if abs(existing.timestamp_seconds - match.timestamp_seconds) < MIN_BREAK_DURATION:
                return True
        return False

    def _players_changed(self, prev: ScoreResult, curr: ScoreResult) -> bool:
        """Check if players changed between two samples."""
        players_match_straight = (is_similar(prev.player1, curr.player1) and
                                  is_similar(prev.player2, curr.player2))
        players_match_swapped = (is_similar(prev.player1, curr.player2) and
                                 is_similar(prev.player2, curr.player1))

        if players_match_straight or players_match_swapped:
            return False

        # User rule: If at least ONE player matches or is similar, check if this is an ongoing match with OCR variance
        one_player_same = (is_similar(prev.player1, curr.player1) or
                           is_similar(prev.player2, curr.player2) or
                           is_similar(prev.player1, curr.player2) or
                           is_similar(prev.player2, curr.player1))
        if one_player_same:
            # If the score was not reset (ongoing sets/games), consider it the same match
            if not self._score_reset_detected(prev, curr):
                return False

        return True

    def _score_reset_detected(self, prev: ScoreResult, curr: ScoreResult) -> bool:
        """Check if score was reset (new match started)."""
        # Total sets decreased = new match
        prev_total = prev.set1 + prev.set2
        curr_total = curr.set1 + curr.set2

        return curr_total < prev_total


def extract_video_id(youtube_url: str) -> str:
    """
    Extract video ID from YouTube URL.

    Supports formats:
    - https://www.youtube.com/watch?v=i8OS-w44mrQ
    - https://youtu.be/i8OS-w44mrQ
    - https://www.youtube.com/live/i8OS-w44mrQ

    Returns:
        Video ID string (e.g., 'i8OS-w44mrQ')
    """
    if 'watch?v=' in youtube_url:
        video_id = youtube_url.split('watch?v=')[-1].split('&')[0]
    elif 'youtu.be/' in youtube_url:
        video_id = youtube_url.split('youtu.be/')[-1].split('?')[0]
    elif '/live/' in youtube_url:
        video_id = youtube_url.split('/live/')[-1].split('?')[0]
    else:
        video_id = youtube_url.rstrip('/').split('/')[-1].split('?')[0]
    return video_id


def main():
    import json
    parser = argparse.ArgumentParser(
        description='Find match start timestamps in table tennis videos')

    # Standalone action: list recent streams
    parser.add_argument('--print_matches', type=int, metavar='NUM',
                        help='List NUM recent WTT streams (completed live '
                             'streams only) and exit')

    # Batch processing: process all videos newer than specified video_id
    parser.add_argument('--process_all_matches_after', type=str,
                        metavar='VIDEO_ID',
                        help='Process all completed WTT streams newer than '
                             'VIDEO_ID (fetches last 100 streams)')

    # Video source (mutually exclusive)
    video_group = parser.add_mutually_exclusive_group(required=False)
    video_group.add_argument(
        '--local_video', type=str,
        help='Path to a local video file (requires --video_id and --video_title)')
    video_group.add_argument(
        '--youtube_video', type=str,
        help='YouTube video URL (will be downloaded first)')

    # Video metadata (required for local videos)
    parser.add_argument('--video_id', type=str, default=None,
                        help='Video ID (required when using --local_video)')
    parser.add_argument('--video_title', type=str, default=None,
                        help='Video title (required when using --local_video)')

    parser.add_argument('--output', type=str, default='match_starts',
                        help='Output directory (default: match_starts)')
    parser.add_argument('--cuda_device_id', type=int, default=None,
                        help='The ID of the CUDA device to use for PyTorch (if multiple are available)')
    parser.add_argument('--cuda_device_name', type=str, default=None,
                        help='The exact string name of the GPU to map via PyTorch (prevents index mismatch between nvidia-smi and torch)')
    parser.add_argument('--backend', type=str, default=None,
                        choices=ALL_BACKENDS,
                        help='Inference backend: pytorch-cpu or openvino')
    parser.add_argument('--test_golden_dataset', type=str, default=None,
                        help='Path to a golden JSON dataset for pure hermetic testing (skips all downloading and ML)')
    parser.add_argument('--keep_cropped', action='store_true',
                        help='Save cropped score images to cropped_frames/')
    parser.add_argument('--output_json_file', type=str, default=None,
                        help='Path to output JSON file with match data')
    parser.add_argument(
        '--crop_output_dir', type=str, default=None,
        help='Directory to save cropped score images '
             '(e.g., /log/<video_id>/)')
    parser.add_argument('--only_extract_video_metadata', action='store_true',
                        help='Only extract video metadata (id, title, upload_date) '
                             'without running match detection')
    parser.add_argument('--cookies_file', type=str, default=None,
                        help='Path to a Netscape HTTP Cookie File for yt-dlp')
    parser.add_argument('--discover_live_streams', action='store_true',
                        help='Discover currently active live streams on @WTTGlobal/streams and exit')
    parser.add_argument('--live_video', type=str, default=None,
                        help='YouTube live stream URL or video ID to scan incrementally')
    parser.add_argument('--live_state_dir', type=str, default=None,
                        help='Directory storing incremental live stream state JSON files')
    args = parser.parse_args()

    # Handle --discover_live_streams without initializing GPU weights
    if args.discover_live_streams:
        from live_stream_scanner import discover_live_streams
        streams = discover_live_streams(cookies_file=args.cookies_file)
        print(f"Discovered {len(streams)} active live stream(s)")
        if args.output_json_file:
            with open(args.output_json_file, 'w') as f:
                json.dump(streams, f, indent=2)
            print(f"Live streams JSON written to: {args.output_json_file}")
        else:
            print(json.dumps(streams, indent=2))
        sys.exit(0)

    # Determine backend
    backend = args.backend or get_default_backend()
    device = 'cpu'
    if not args.only_extract_video_metadata:
        device = 'cpu' if args.test_golden_dataset else (get_device(args) if backend == BACKEND_PYTORCH else 'cpu')

    # Print the resolved device immediately
    dev_name_print = ""
    if str(device).startswith("cuda"):
        try:
            idx = int(str(device).split(":")[1]) if ":" in str(device) else 0
            dev_name_print = f" ({torch.cuda.get_device_name(idx)})"
        except Exception:
            pass
    print(f"Resolved execution device: {device}{dev_name_print}")

    # Initialize processor
    crop_dir = args.crop_output_dir if args.crop_output_dir else (os.path.join(args.output, "cropped_frames") if args.keep_cropped else None)
    if crop_dir:
        os.makedirs(crop_dir, exist_ok=True)

    # Handle --live_video (incremental HLS live stream scanning)
    if args.live_video:
        from live_stream_scanner import LiveHlsVideoProcessor, run_incremental_live_scan
        live_vid = extract_video_id(args.live_video)
        live_url = args.live_video if "http" in args.live_video else f"https://www.youtube.com/watch?v={live_vid}"
        state_dir = args.live_state_dir or os.path.join(args.output, "live_state")
        if crop_dir and args.crop_output_dir:
            crop_dir = os.path.join(args.crop_output_dir, live_vid)
            os.makedirs(crop_dir, exist_ok=True)

        state_file = os.path.join(state_dir, f"{live_vid}.json")
        prior_earliest = None
        if os.path.exists(state_file):
            try:
                with open(state_file, "r") as sf:
                    prior_earliest = json.load(sf).get("earliest_sq")
            except Exception:
                pass

        live_proc = LiveHlsVideoProcessor(backend=backend, device=device, cropped_dir=crop_dir)
        try:
            still_live = live_proc.resolve_live_stream(
                live_url, cookies_file=args.cookies_file, prior_earliest_sq=prior_earliest
            )
            if not still_live:
                print(f"Stream {live_vid} is no longer live (status={live_proc.live_status}).")
                res = {
                    "video_id": live_vid,
                    "video_title": live_proc.video_title,
                    "upload_date": live_proc.upload_date,
                    "is_live": False,
                    "live_status": live_proc.live_status or "was_live",
                    "matches": [],
                }
            else:
                res = run_incremental_live_scan(
                    video_id=live_proc.video_id,
                    video_title=live_proc.video_title,
                    upload_date=live_proc.upload_date,
                    processor=live_proc,
                    state_dir=state_dir,
                    output_dir=args.output,
                    head_sq=live_proc.head_sq,
                    earliest_sq=live_proc.earliest_sq,
                    seg_duration=live_proc.seg_duration,
                )
            if args.output_json_file:
                with open(args.output_json_file, "w") as f:
                    json.dump(res, f, indent=2)
                print(f"Live JSON output written to: {args.output_json_file}")
            sys.exit(0)
        finally:
            live_proc.cleanup_segments()
    if args.test_golden_dataset:
        print(f"Running in HERMETIC MODE using golden dataset: {args.test_golden_dataset}")
        processor = TestWttVideoProcessor(args.test_golden_dataset)
    else:
        processor = ProdWttVideoProcessor(backend=backend, device=device, cropped_dir=crop_dir)

    # Handle --print_matches (standalone action)
    if args.print_matches:
        processor.list_recent_streams(args.print_matches)
        sys.exit(0)

    # Handle --process_all_matches_after (batch processing)
    if args.process_all_matches_after:
        print(
            f"Fetching videos newer than {args.process_all_matches_after}...")
        videos = processor.get_videos_after(args.process_all_matches_after, cookies_file=args.cookies_file)

        if videos == "BOT_BLOCKED":
            print(f"YouTube requires bot confirmation or sign-in for video ID '{args.process_all_matches_after}'.")
            print("Retaining video in queue and aborting to retry later.")
            sys.exit(3)
        elif videos == "RETRYABLE":
            print(f"Video ID '{args.process_all_matches_after}' is temporarily unavailable (live event ended / processing).")
            print("Retaining video in queue and aborting to retry later.")
            sys.exit(1)
        elif videos is None:
            print(f"Video ID '{args.process_all_matches_after}' does not exist or was deleted.")
            sys.exit(2)
        elif len(videos) == 0:
            print("No videos found newer than the specified video ID.")
            print("(There are no newer completed streams)")
            if args.output_json_file:
                with open(args.output_json_file, 'w') as f:
                    json.dump([], f)
                print(f"Empty JSON written to: {args.output_json_file}")
            sys.exit(0)

        print(f"\nFound {len(videos)} videos to process")

        # If --only_extract_video_metadata, write JSON with metadata and exit
        if args.only_extract_video_metadata:
            if args.output_json_file:
                # Build metadata-only JSON (empty matches array for each video)
                metadata_results = [
                    {
                        "video_id": v.get('id'),
                        "video_title": v.get('title'),
                        "upload_date": v.get('upload_date'),
                        "matches": []
                    }
                    for v in videos
                ]
                with open(args.output_json_file, 'w') as f:
                    json.dump(metadata_results, f, indent=2)
                print(f"\nJSON output written to: {args.output_json_file}")
            print(f"\n(Dry run - {len(videos)} videos would be processed)")
            sys.exit(0)

        # Create output directory
        os.makedirs(args.output, exist_ok=True)

        # Collect all results for single JSON output
        all_results = []

        # Process each video
        print(f"\n{'=' * 60}")
        print(f"Starting batch processing of {len(videos)} videos...")
        print('=' * 60)

        # Reverse to process oldest first
        for i, video in enumerate(reversed(videos), 1):
            vid = video.get('id')
            title = video.get('title', 'Unknown')
            upload_date = video.get('upload_date')

            print(f"\n[{i}/{len(videos)}] Processing: {title}")
            print(f"  Video ID: {vid}")

            youtube_url = f"https://www.youtube.com/watch?v={vid}"

            # Download video
            video_path = download_youtube_video(youtube_url, args.output)
            if not video_path:
                print("  ERROR: Failed to download video, skipping...")
                continue

            # Determine backend
            backend = args.backend or get_default_backend()

            # Determine crop output dir for this video
            crop_dir = args.crop_output_dir if args.crop_output_dir else (os.path.join(args.output, "cropped_frames") if args.keep_cropped else None)
            if crop_dir and args.crop_output_dir:
                crop_dir = os.path.join(args.crop_output_dir, vid)
            if crop_dir:
                os.makedirs(crop_dir, exist_ok=True)

            # Find matches
            device = 'cpu' if args.test_golden_dataset else (get_device(args) if backend == BACKEND_PYTORCH else 'cpu')

            # Print the resolved device immediately
            dev_name_print = ""
            if str(device).startswith("cuda"):
                try:
                    idx = int(str(device).split(":")[1]) if ":" in str(device) else 0
                    dev_name_print = f" ({torch.cuda.get_device_name(idx)})"
                except Exception:
                    pass
            print(f"Resolved execution device: {device}{dev_name_print}")
            if hasattr(processor, 'cropped_dir'):
                processor.cropped_dir = crop_dir
            processor.video_title = video_title
            finder = MatchStartFinder(
                video_path=video_path,
                output_dir=args.output,
                processor=processor
            )

            try:
                matches = finder.find_match_starts()

                video_result = {
                    "video_id": vid,
                    "video_title": title,
                    "upload_date": upload_date,
                    "matches": [
                        {
                            "timestamp": int(
                                m.timestamp_seconds),
                            "player1": m.player1,
                            "player2": m.player2
                        }
                        for m in matches
                    ],
                }
                if not matches:
                    video_result["error"] = (
                        "No match starts found")
                all_results.append(video_result)

                if matches:
                    print(
                        f"  Found {len(matches)} "
                        f"match starts")
                else:
                    print("  No match starts found")
            finally:
                finder.cleanup()

        # Write single JSON output with all videos
        json_path = args.output_json_file or os.path.join(
            args.output, "all_matches.json")
        with open(json_path, 'w') as f:
            json.dump(all_results, f, indent=2)
        print(f"\nJSON output written to: {json_path}")

        print(f"\n{'=' * 60}")
        print(f"Batch processing complete: {len(videos)} videos processed")
        print(f"Total videos with results: {len(all_results)}")
        print('=' * 60)
        sys.exit(0)

    # Validate that a video source is provided if not using batch modes
    if not args.local_video and not args.youtube_video:
        parser.error("Either --local_video, --youtube_video, "
                     "--print_matches, or --process_all_matches_after "
                     "is required")

    # Validate that --video_id and --video_title are provided for local videos
    if args.local_video:
        if not args.video_id:
            parser.error("--video_id is required when using --local_video")
        if not args.video_title:
            parser.error("--video_title is required when using --local_video")

    # Create output directory
    os.makedirs(args.output, exist_ok=True)

    # Variables for video metadata
    video_id = None
    video_title = None
    upload_date = None  # Unix UTC timestamp string

    # Determine video path
    video_path = None
    if args.local_video:
        if not os.path.exists(args.local_video):
            print(f"Error: Video file not found: {args.local_video}")
            sys.exit(1)
        video_path = args.local_video
        video_id = args.video_id
        video_title = args.video_title
        print(f"Using local video: {video_path}")
        print(f"Video ID: {video_id}")
        print(f"Video Title: {video_title}")
    else:
        # Extract video_id and fetch video info for YouTube videos
        video_id = extract_video_id(args.youtube_video)
        print(f"Video ID: {video_id}")

        print("Fetching video info...")
        try:
            video_title, upload_date = processor.fetch_video_info(args.youtube_video, args.cookies_file)
            
            if not video_title or not upload_date:
                raw_err = getattr(processor, 'last_fetch_error', '') or ''
                err_code, err_cat = processor.classify_youtube_error(raw_err)

                if err_cat == 'bot_blocked':
                    error_msg = f"Sign in to confirm you are not a bot (YouTube bot challenge: {raw_err})"
                    print(f"Warning: {error_msg}")
                    print("Video is NOT deleted. Keeping video in queue to retry.")
                    exit_code = 3
                elif err_cat == 'permanent':
                    error_msg = f"Video '{video_id}' is permanently unavailable ({err_code}): {raw_err}"
                    print(f"Error: {error_msg}")
                    exit_code = 2
                else: # retryable
                    error_msg = f"Video '{video_id}' is temporarily unavailable ({err_code}): {raw_err}"
                    print(f"Warning: {error_msg}")
                    print("Video is in temporary processing state. Keeping video in queue to retry.")
                    exit_code = 1

                if args.output_json_file:
                    json_data = {
                        "video_id": video_id,
                        "video_title": None,
                        "upload_date": None,
                        "matches": [],
                        "status": "error",
                        "error": error_msg,
                        "error_code": err_code,
                        "error_category": err_cat,
                        "is_bot_blocked": (err_cat == 'bot_blocked'),
                    }
                    with open(args.output_json_file, 'w') as f:
                        json.dump(json_data, f, indent=2)
                    print(f"Error JSON written to: {args.output_json_file}")
                sys.exit(exit_code)
                
            print(f"Video Title: {video_title}")
            print(f"Upload Date: {upload_date}")
        except FileNotFoundError as e:
            print(str(e))
            if args.output_json_file:
                json_data = {
                    "video_id": video_id,
                    "video_title": None,
                    "upload_date": None,
                    "matches": [],
                    "error": str(e),
                }
                with open(args.output_json_file, 'w') as f:
                    json.dump(json_data, f, indent=2)
                print(f"Error JSON written to: {args.output_json_file}")
            sys.exit(1)

        # If only extracting metadata, output and exit early
        if args.only_extract_video_metadata:
            print("\n=== Video Metadata ===")
            print(f"Video ID:    {video_id}")
            print(f"Title:       {video_title}")
            print(f"Upload Date: {upload_date}")
            if args.output_json_file:
                json_data = {
                    "video_id": video_id,
                    "video_title": video_title,
                    "upload_date": upload_date,
                    "matches": []
                }
                with open(args.output_json_file, 'w') as f:
                    json.dump(json_data, f, indent=2)
                print(f"\nJSON output written to: {args.output_json_file}")
            sys.exit(0)

        # Download YouTube video
        try:
            video_path = processor.download_video(args.youtube_video, args.output, args.cookies_file)
        except FileNotFoundError as e:
            print(str(e))
            if args.output_json_file:
                json_data = {
                    "video_id": video_id,
                    "video_title": video_title,
                    "upload_date": upload_date,
                    "matches": [],
                    "error": str(e),
                }
                with open(args.output_json_file, 'w') as f:
                    json.dump(json_data, f, indent=2)
                print(f"Error JSON written to: {args.output_json_file}")
            sys.exit(1)
            
        if video_path == "SKIP_SHORT_VIDEO":
            print("Video is too short to be a stream. Marking as successfully processed with 0 matches to remove it from the queue.")
            if args.output_json_file:
                json_data = {
                    "video_id": video_id,
                    "video_title": video_title,
                    "upload_date": upload_date,
                    "matches": [],
                }
                with open(args.output_json_file, 'w') as f:
                    json.dump(json_data, f, indent=2)
                print(f"JSON output written to: {args.output_json_file}")
            sys.exit(0)

        if not video_path:
            error_msg = "Failed to download YouTube video"
            print(f"{error_msg}.")
            # Write error to output JSON so the Go importer can record it
            if args.output_json_file:
                json_data = {
                    "video_id": video_id,
                    "video_title": video_title,
                    "upload_date": upload_date,
                    "matches": [],
                    "error": error_msg,
                }
                with open(args.output_json_file, 'w') as f:
                    json.dump(json_data, f, indent=2)
                print(f"Error JSON written to: {args.output_json_file}")
            sys.exit(1)

    print(f"\n{'=' * 60}")
    print("Match Start Finder")
    print('=' * 60)
    print(f"Video: {video_path}")
    print(f"Output directory: {args.output}")
    print(f"Backend: {backend}")
    print('=' * 60)

    # Determine crop output dir for single video
    crop_dir = args.crop_output_dir if args.crop_output_dir else (os.path.join(args.output, "cropped_frames") if args.keep_cropped else None)
    if crop_dir and video_id and args.crop_output_dir: # only append video_id if they passed crop_output_dir directly, otherwise stick to output/cropped_frames/
        crop_dir = os.path.join(args.crop_output_dir, video_id)
        
    if crop_dir:
        os.makedirs(crop_dir, exist_ok=True)

    if hasattr(processor, 'cropped_dir'):
        processor.cropped_dir = crop_dir
    processor.video_title = video_title
    finder = MatchStartFinder(
        video_path=video_path, output_dir=args.output, processor=processor
    )

    try:
        matches = finder.find_match_starts()

        if matches:
            print("\n" + "=" * 60)
            print("FOUND MATCH STARTS:")
            print("=" * 60)
            for i, match in enumerate(matches, 1):
                print(f"\nMatch {i}:")
                print(f"  Timestamp: {match.timestamp_formatted}")
                print(f"  Player 1:  {match.player1}")
                print(f"  Player 2:  {match.player2}")
                print(f"  Image:     {match.image_path}")
        else:
            print("\nNo match starts found.")

        # Always write JSON output if requested
        if args.output_json_file:
            json_data = {
                "video_id": video_id,
                "video_title": video_title,
                "upload_date": upload_date,
                "video_duration": int(finder.video_duration),
                "matches": [
                    {
                        "timestamp": int(
                            m.timestamp_seconds),
                        "player1": m.player1,
                        "player2": m.player2
                    }
                    for m in matches
                ],
            }
            if not matches:
                json_data["error"] = (
                    "No match starts found")
            with open(
                    args.output_json_file, 'w') as f:
                json.dump(json_data, f, indent=2)
            print(
                f"\nJSON output written to: "
                f"{args.output_json_file}")
    except Exception as e:
        # Ensure output JSON is always written, even on unexpected errors
        error_msg = f"Processing failed: {e}"
        print(f"\nERROR: {error_msg}")
        traceback.print_exc()
        if args.output_json_file:
            err_code = "MODEL_INIT_FAILED" if "initialize score extractor" in str(e) else "PROCESSING_ERROR"
            json_data = {
                "video_id": video_id,
                "video_title": video_title,
                "upload_date": upload_date,
                "matches": [],
                "status": "error",
                "error_code": err_code,
                "error_category": "retryable",
                "error": error_msg,
            }
            with open(args.output_json_file, 'w') as f:
                json.dump(json_data, f, indent=2)
            print(f"Error JSON written to: {args.output_json_file}")
        sys.exit(1)
    finally:
        finder.cleanup()


if __name__ == "__main__":
    main()
