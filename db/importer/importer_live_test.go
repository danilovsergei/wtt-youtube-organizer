package importer

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func writeRawJSONFile(t *testing.T, payload any) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "live.json")
	data, err := json.Marshal(payload)
	if err != nil {
		t.Fatalf("failed to marshal JSON: %v", err)
	}
	if err := os.WriteFile(path, data, 0644); err != nil {
		t.Fatalf("failed to write JSON file: %v", err)
	}
	return path
}

func TestLiveVideoJSONUnmarshalAndNonDestructiveUpsert(t *testing.T) {
	conn, cleanup := setupTestDB(t)
	defer cleanup()

	ctx := context.Background()

	sq1 := 61
	sq2 := 420
	head1 := 370
	head2 := 520

	// Tick 1: Stream is live with Match 1 only
	json1 := writeRawJSONFile(t, VideoJSON{
		VideoID:       "P6YRH5tB9Dg",
		VideoTitle:    "LIVE! | Day 5 | Infinity Arena I WTT Finals Hong Kong 2026 | Semifinals",
		UploadDate:    "1797130549",
		VideoDuration: 1850,
		IsLive:        true,
		LiveStatus:    "is_live",
		LiveHeadSq:    &head1,
		Matches: []MatchJSON{
			{Timestamp: 305, StartSq: &sq1, Player1: "WEN RUIBO", Player2: "TRULS MOREGARD"},
		},
	})

	if err := ImportMatchesFromJSONWithConn(ctx, conn, json1); err != nil {
		t.Fatalf("tick 1 import failed: %v", err)
	}

	var firstMatchID int
	var dur1 *int
	var gotSq1 *int
	err := conn.QueryRow(ctx, `SELECT m.id, m.duration_seconds, m.start_sq FROM matches m JOIN videos v ON m.video_id = v.id WHERE v.youtube_id = 'P6YRH5tB9Dg'`).Scan(&firstMatchID, &dur1, &gotSq1)
	if err != nil {
		t.Fatalf("query tick 1 match failed: %v", err)
	}
	if dur1 != nil {
		t.Fatalf("expected live tail match duration to be NULL, got %d", *dur1)
	}
	if gotSq1 == nil || *gotSq1 != sq1 {
		t.Fatalf("expected start_sq=%d, got %v", sq1, gotSq1)
	}

	// Verify live video is NOT counted as finished VOD by GetProcessedVideoIDsWithConn / GetRecentUploadDateVideoIDsWithConn
	processed, err := GetProcessedVideoIDsWithConn(ctx, conn, []string{"P6YRH5tB9Dg"})
	if err != nil {
		t.Fatalf("GetProcessedVideoIDsWithConn failed: %v", err)
	}
	if processed["P6YRH5tB9Dg"] {
		t.Fatalf("expected live video NOT to be marked processed before VOD finalization")
	}

	// Tick 2: Match 2 confirmed -> Match 1 ID MUST be preserved and its duration filled!
	json2 := writeRawJSONFile(t, VideoJSON{
		VideoID:       "P6YRH5tB9Dg",
		VideoTitle:    "LIVE! | Day 5 | Infinity Arena I WTT Finals Hong Kong 2026 | Semifinals",
		UploadDate:    "1797130549",
		VideoDuration: 2600,
		IsLive:        true,
		LiveStatus:    "is_live",
		LiveHeadSq:    &head2,
		Matches: []MatchJSON{
			{Timestamp: 305, StartSq: &sq1, Player1: "WEN RUIBO", Player2: "TRULS MOREGARD"},
			{Timestamp: 2100, StartSq: &sq2, Player1: "WANG CHUQIN", Player2: "LIN YUN-JU"},
		},
	})

	if err := ImportMatchesFromJSONWithConn(ctx, conn, json2); err != nil {
		t.Fatalf("tick 2 import failed: %v", err)
	}

	var keptID int
	var updatedDur1 *int
	err = conn.QueryRow(ctx, `SELECT m.id, m.duration_seconds FROM matches m JOIN videos v ON m.video_id = v.id WHERE v.youtube_id = 'P6YRH5tB9Dg' ORDER BY m.video_offset_seconds ASC LIMIT 1`).Scan(&keptID, &updatedDur1)
	if err != nil {
		t.Fatalf("query tick 2 match 1 failed: %v", err)
	}
	if keptID != firstMatchID {
		t.Fatalf("expected match ID to be preserved (%d), got %d", firstMatchID, keptID)
	}
	if updatedDur1 == nil || *updatedDur1 != (2100-305) {
		t.Fatalf("expected updated match 1 duration=%d, got %v", 2100-305, updatedDur1)
	}

	// Mark ended live video as processing when stream disappears from active live list
	affected, err := MarkEndedLiveVideosProcessing(ctx, conn, []string{"OTHER_ACTIVE_ID"})
	if err != nil {
		t.Fatalf("MarkEndedLiveVideosProcessing failed: %v", err)
	}
	if affected != 1 {
		t.Fatalf("expected 1 row updated to processing, got %d", affected)
	}

	var isLive bool
	var liveStatus string
	if err := conn.QueryRow(ctx, `SELECT is_live, live_status FROM videos WHERE youtube_id = 'P6YRH5tB9Dg'`).Scan(&isLive, &liveStatus); err != nil {
		t.Fatalf("query video status failed: %v", err)
	}
	if isLive || liveStatus != "processing" {
		t.Fatalf("expected is_live=false, live_status='processing', got (%v, %q)", isLive, liveStatus)
	}

	// Tick 3: Final VOD import transitions video to vod and is counted as processed
	jsonVod := writeRawJSONFile(t, VideoJSON{
		VideoID:       "P6YRH5tB9Dg",
		VideoTitle:    "LIVE! | Day 5 | Infinity Arena I WTT Finals Hong Kong 2026 | Semifinals",
		UploadDate:    "1797130549",
		VideoDuration: 5000,
		Matches: []MatchJSON{
			{Timestamp: 300, Player1: "WEN RUIBO", Player2: "TRULS MOREGARD"},
			{Timestamp: 2095, Player1: "WANG CHUQIN", Player2: "LIN YUN-JU"},
		},
	})
	if err := ImportMatchesFromJSONWithConn(ctx, conn, jsonVod); err != nil {
		t.Fatalf("vod import failed: %v", err)
	}

	processed, err = GetProcessedVideoIDsWithConn(ctx, conn, []string{"P6YRH5tB9Dg"})
	if err != nil {
		t.Fatalf("GetProcessedVideoIDsWithConn after vod failed: %v", err)
	}
	if !processed["P6YRH5tB9Dg"] {
		t.Fatalf("expected VOD-finalized video to be marked processed")
	}
}
