package matchfinder_cli

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

func TestProcessLiveStreamsWithDeps_DiscoversScansImportsAndMarksEnded(t *testing.T) {
	stateDir := t.TempDir()

	// Seed a freshly-checked live video state to verify interval throttling
	recentStatePath := filepath.Join(stateDir, "LIVE_RECENT.json")
	recentPayload, _ := json.Marshal(map[string]any{
		"video_id":        "LIVE_RECENT",
		"last_checked_at": time.Now().Unix(),
	})
	if err := os.WriteFile(recentStatePath, recentPayload, 0644); err != nil {
		t.Fatalf("failed to seed state file: %v", err)
	}

	var dockerCalls [][]string
	var importedVideos []string
	var markedActiveIDs []string

	deps := liveProcessorDeps{
		runDocker: func(outputFile string, containerArgs []string) error {
			dockerCalls = append(dockerCalls, append([]string(nil), containerArgs...))
			if slices.Contains(containerArgs, "--discover_live_streams") {
				discovered := []map[string]any{
					{"video_id": "LIVE_ACTIVE", "video_title": "LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Finals", "upload_date": "1797130549"},
					{"video_id": "LIVE_RECENT", "video_title": "LIVE! | Day 5 | WTT Finals Hong Kong 2026 | Semifinals", "upload_date": "1797130549"},
					{"video_id": "LIVE_CEREMONY", "video_title": "LIVE! | Opening Ceremony | WTT 2026", "upload_date": "1797130549"},
				}
				data, _ := json.Marshal(discovered)
				return os.WriteFile(outputFile, data, 0644)
			}
			// Simulate --live_video scan output JSON
			res := map[string]any{
				"video_id":   "LIVE_ACTIVE",
				"is_live":    true,
				"live_status": "is_live",
				"matches":    []any{},
			}
			data, _ := json.Marshal(res)
			return os.WriteFile(outputFile, data, 0644)
		},
		importJSON: func(jsonFilePath string) error {
			data, err := os.ReadFile(jsonFilePath)
			if err != nil {
				return err
			}
			var parsed struct {
				VideoID string `json:"video_id"`
			}
			if err := json.Unmarshal(data, &parsed); err != nil {
				return err
			}
			importedVideos = append(importedVideos, parsed.VideoID)
			return nil
		},
		markEndedLive: func(activeIDs []string) (int64, error) {
			markedActiveIDs = append([]string(nil), activeIDs...)
			return 0, nil
		},
	}

	err := processLiveStreamsWithDeps(liveStreamOptions{
		stateDir:        stateDir,
		intervalMinutes: 30,
	}, deps)
	if err != nil {
		t.Fatalf("processLiveStreamsWithDeps failed: %v", err)
	}

	// Should run discovery once + live scan once (for LIVE_ACTIVE only; LIVE_RECENT skipped by 30m throttle, LIVE_CEREMONY filtered)
	if len(dockerCalls) != 2 {
		t.Fatalf("expected 2 docker calls (discover + 1 live video), got %d: %v", len(dockerCalls), dockerCalls)
	}
	scanArgs := dockerCalls[1]
	if !slices.Contains(scanArgs, "--live_video=https://www.youtube.com/watch?v=LIVE_ACTIVE") {
		t.Fatalf("expected --live_video arg in %v", scanArgs)
	}
	if !slices.Contains(scanArgs, "--live_state_dir") {
		t.Fatalf("expected --live_state_dir arg in %v", scanArgs)
	}
	if len(importedVideos) != 1 || importedVideos[0] != "LIVE_ACTIVE" {
		t.Fatalf("expected [LIVE_ACTIVE] imported, got %v", importedVideos)
	}
	// Both non-filtered active live streams remain active in DB
	if !slices.Contains(markedActiveIDs, "LIVE_ACTIVE") || !slices.Contains(markedActiveIDs, "LIVE_RECENT") {
		t.Fatalf("expected active IDs [LIVE_ACTIVE, LIVE_RECENT] passed to markEndedLive, got %v", markedActiveIDs)
	}
}

func TestBuildDockerRunArgs_MountsLiveStateDir(t *testing.T) {
	args := buildDockerRunArgs("geonix/wtt-stream-match-finder-cuda:mineru", "/tmp/out", 44, 0, []string{"--live_video=abc"}, "")
	foundMount := false
	for i := 0; i+1 < len(args); i++ {
		if args[i] == "-v" && filepath.Base(args[i+1]) == "live_state:/live_state" || (args[i] == "-v" && len(args[i+1]) > len(":/live_state") && args[i+1][len(args[i+1])-len(":/live_state"):] == ":/live_state") {
			foundMount = true
			break
		}
	}
	if !foundMount {
		t.Fatalf("expected docker args to mount :/live_state, got %v", args)
	}
}

func TestProcessLiveStreamsWithDeps_ExplicitVideoEndDoesNotMarkOtherLiveStreamsEnded(t *testing.T) {
	stateDir := t.TempDir()
	markCalled := false

	deps := liveProcessorDeps{
		runDocker: func(outputFile string, containerArgs []string) error {
			res := map[string]any{
				"video_id":    "TARGET_ENDED",
				"is_live":     false,
				"live_status": "was_live",
				"matches":     []any{},
			}
			data, _ := json.Marshal(res)
			return os.WriteFile(outputFile, data, 0644)
		},
		importJSON: func(jsonFilePath string) error {
			return nil
		},
		markEndedLive: func(activeIDs []string) (int64, error) {
			markCalled = true
			return 0, nil
		},
	}

	err := processLiveStreamsWithDeps(liveStreamOptions{
		videoID:  "TARGET_ENDED",
		stateDir: stateDir,
	}, deps)
	if err != nil {
		t.Fatalf("processLiveStreamsWithDeps failed: %v", err)
	}
	if markCalled {
		t.Fatalf("explicit --live_video_id must NEVER call markEndedLive across other active live streams")
	}
}
