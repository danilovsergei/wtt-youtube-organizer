// Package importer provides database operations for importing match data from JSON files.
package importer

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"wtt-youtube-organizer/wtt_api"

	"github.com/jackc/pgx/v5"
)

var sessionRe = regexp.MustCompile(`(?i)\s*session\s*\d+`)

// VideoJSON represents the structure of the match.json file
type VideoJSON struct {
	VideoID       string      `json:"video_id"`
	VideoTitle    string      `json:"video_title"`
	UploadDate    string      `json:"upload_date"` // Unix UTC timestamp string (e.g., "1747745671")
	VideoDuration int         `json:"video_duration,omitempty"` // Total video length in seconds
	IsLive        bool        `json:"is_live,omitempty"`
	LiveStatus    string      `json:"live_status,omitempty"`
	LiveHeadSq    *int        `json:"live_head_sq,omitempty"`
	Matches       []MatchJSON `json:"matches"`
	Error         string      `json:"error,omitempty"` // Processing error (e.g., "No match starts found")
}

// MatchJSON represents a single match entry in the JSON file
type MatchJSON struct {
	Timestamp int    `json:"timestamp"`
	StartSq   *int   `json:"start_sq,omitempty"`
	Player1   string `json:"player1"`
	Player2   string `json:"player2"`
}

// parseUploadDate parses upload_date (Unix UTC timestamp string) to time.Time.
// Example: "1747745671" → 2025-05-20 10:34:31 UTC
func parseUploadDate(dateStr string) (time.Time, error) {
	if dateStr == "" {
		return time.Now(), fmt.Errorf("empty upload_date")
	}
	ts, err := strconv.ParseInt(dateStr, 10, 64)
	if err != nil {
		return time.Now(), fmt.Errorf("invalid upload_date %q: %w", dateStr, err)
	}
	return time.Unix(ts, 0).UTC(), nil
}

// ParseTournamentFromTitle extracts tournament name, year, and day from video title.
// It splits the title by "|", trims each part, then:
//   - Ignores parts equal to "LIVE!" or containing "Infinity"
//   - Ignores parts matching T<digit> (table number)
//   - Extracts the "Day" part (any part containing "Day")
//   - Extracts the "finals" part (any part containing "finals" case-insensitive)
//     and strips out phrases like "Session 1", "Session 2"
//   - Finds the part with a 4-digit year; words before the year become the title
//   - Combines the day part, finals part, and the part after the title part (if present)
//
// Examples:
//   - "LIVE! | Quarterfinals | Day 4 | WTT Star Contender Chennai 2026" → ("WTT Star Contender Chennai", 2026, "Day 4 Quarterfinals")
//   - "LIVE! | WTT Champions Chongqing 2026 Presented by AITO | Day 5 | Quarterfinals I Session 1" → ("WTT Champions Chongqing", 2026, "Day 5 Quarterfinals I")
func ParseTournamentFromTitle(title string) (string, int, string, error) {
	return ResolveTournamentFromTitle(title, 0, nil)
}

// ResolveTournamentFromTitle resolves the canonical tournament name, year, and day.
// If official WTT dropdown events are provided, it matches the video title and upload year directly
// against the official WTT events catalog, guaranteeing consistent canonical names and years.
func ResolveTournamentFromTitle(title string, uploadYear int, wttEvents []wtt_api.WTTEventDropdownEntry) (string, int, string, error) {
	if uploadYear <= 0 {
		uploadYear = time.Now().Year()
	}

	if len(wttEvents) > 0 {
		if _, cleanName, eventYear, ok := wtt_api.MatchVideoToWTTEvent(wttEvents, title, uploadYear); ok {
			day := wtt_api.ExtractDayFromTitle(title)
			return cleanName, eventYear, day, nil
		}
	}

	return parseTournamentFromTitleDirect(title, uploadYear)
}

func parseTournamentFromTitleDirect(title string, defaultYear int) (string, int, string, error) {
	rawParts := strings.Split(title, "|")
	parts := make([]string, 0, len(rawParts))
	for _, p := range rawParts {
		parts = append(parts, strings.TrimSpace(p))
	}

	if len(parts) < 3 {
		return "", 0, "", fmt.Errorf("title has %d pipe-separated parts, expected at least 3", len(parts))
	}

	// Filter out unwanted parts
	var filteredParts []string
	for _, p := range parts {
		if p == "LIVE!" {
			continue
		}
		if len(p) >= 2 && p[0] == 'T' {
			if _, err := strconv.Atoi(p[1:]); err == nil {
				continue
			}
		}
		filteredParts = append(filteredParts, p)
	}

	titlePartIdx := -1
	var tournamentName string
	var year int

	// First pass: Find the title part (first one with a 4-digit year)
	for i, part := range filteredParts {
		words := strings.Fields(part)
		for j, w := range words {
			y, err := strconv.Atoi(w)
			if err == nil && y >= 2020 && y <= 2100 {
				tournamentName = strings.Join(words[:j], " ")
				year = y
				titlePartIdx = i
				break
			}
		}
		if titlePartIdx >= 0 {
			break
		}
	}

	if titlePartIdx < 0 {
		// Second pass: If title has no explicit 4-digit year, look for WTT/Smash/Contender tournament name
		// and fallback to current year
		for i, part := range filteredParts {
			upper := strings.ToUpper(part)
			if strings.Contains(upper, "WTT") || strings.Contains(upper, "SMASH") || strings.Contains(upper, "CONTENDER") || strings.Contains(upper, "FEEDER") || strings.Contains(upper, "CHAMPIONS") {
				tournamentName = strings.TrimSpace(part)
				year = time.Now().Year()
				titlePartIdx = i
				break
			}
		}
	}

	if titlePartIdx < 0 {
		return "", 0, "", fmt.Errorf("could not find tournament with year in title: %s", title)
	}

	// Clean up tournament name from leading garbage (e.g. "Infinity Arena I WTT...")
	// If the name contains "WTT ", strip everything before it.
	// Otherwise, leave it as is.
	if idx := strings.Index(tournamentName, "WTT "); idx >= 0 {
		tournamentName = tournamentName[idx:]
	}

	var dayPart string
	var finalsPart string
	dayPartIdx := -1
	finalsPartIdx := -1

	// Second pass: Find day and finals markers (excluding the title itself)
	for i, part := range filteredParts {
		if i == titlePartIdx {
			continue // Don't use the title part as day or finals part
		}
		if strings.Contains(part, "Day") {
			dayPart = part
			dayPartIdx = i
		}
		lowerPart := strings.ToLower(part)
		if strings.Contains(lowerPart, "finals") {
			finalsPart = sessionRe.ReplaceAllString(part, "")
			finalsPart = strings.TrimSpace(finalsPart)
			finalsPartIdx = i
		}
	}

	var day string
	afterTitle := ""
	if titlePartIdx+1 < len(filteredParts) {
		afterTitle = filteredParts[titlePartIdx+1]
	}

	// Build the day string components uniquely
	var dayComponents []string
	if dayPart != "" {
		if dayPartIdx == finalsPartIdx {
			dayComponents = append(dayComponents, finalsPart) // the stripped one
		} else {
			dayComponents = append(dayComponents, dayPart)
		}
	}
	if finalsPart != "" && finalsPartIdx != dayPartIdx {
		dayComponents = append(dayComponents, finalsPart)
	}

	// Fallback: If no components matched "Day" or "Finals", just use the afterTitle part if it exists
	if len(dayComponents) == 0 && afterTitle != "" {
		dayComponents = append(dayComponents, afterTitle)
	}

	day = strings.Join(dayComponents, " ")

	return tournamentName, year, day, nil
}

var nonAlphaPlayerRe = regexp.MustCompile(`[^a-zA-Z\s\-']`)

// SanitizePlayerName strips non-alphabet characters while preserving hyphens, apostrophes, and spaces.
func SanitizePlayerName(name string) string {
	name = nonAlphaPlayerRe.ReplaceAllString(name, " ")
	return strings.Join(strings.Fields(name), " ")
}

func sanitizePlayerName(name string) string {
	return SanitizePlayerName(name)
}

// parsePlayerName parses a player name and returns a slice of player names.
func parsePlayerName(name string) []string {
	if strings.Contains(name, "/") {
		parts := strings.Split(name, "/")
		result := make([]string, 0, len(parts))
		for _, p := range parts {
			if sanitized := sanitizePlayerName(p); sanitized != "" {
				result = append(result, sanitized)
			}
		}
		return result
	}
	sanitized := sanitizePlayerName(name)
	if sanitized == "" {
		return []string{}
	}
	return []string{sanitized}
}

// GetProcessedVideoIDs checks which of the given youtube_ids are finalized VODs in the videos table.
// Returns a map of youtube_id -> true for finalized VOD videos.
func GetProcessedVideoIDs(youtubeIDs []string) (map[string]bool, error) {
	if len(youtubeIDs) == 0 {
		return map[string]bool{}, nil
	}

	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return nil, fmt.Errorf("DATABASE_URL environment variable is required")
	}

	conn, err := pgx.Connect(context.Background(), databaseURL)
	if err != nil {
		return nil, fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(context.Background())

	return GetProcessedVideoIDsWithConn(context.Background(), conn, youtubeIDs)
}

// GetProcessedVideoIDsWithConn checks which youtube_ids have finalized live_status = 'vod'.
func GetProcessedVideoIDsWithConn(ctx context.Context, conn *pgx.Conn, youtubeIDs []string) (map[string]bool, error) {
	if len(youtubeIDs) == 0 {
		return map[string]bool{}, nil
	}

	rows, err := conn.Query(ctx,
		"SELECT youtube_id FROM videos WHERE youtube_id = ANY($1) AND live_status = 'vod'", youtubeIDs)
	if err != nil {
		return nil, fmt.Errorf("failed to query processed videos: %w", err)
	}
	defer rows.Close()

	processed := make(map[string]bool)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("failed to scan video id: %w", err)
		}
		processed[id] = true
	}

	return processed, nil
}

// ParseVideoMetadataJSON reads and parses a video metadata JSON file.
// Returns the list of VideoJSON entries.
func ParseVideoMetadataJSON(jsonFilePath string) ([]VideoJSON, error) {
	data, err := os.ReadFile(jsonFilePath)
	if err != nil {
		return nil, fmt.Errorf("failed to read JSON file: %w", err)
	}

	var videos []VideoJSON
	if err := json.Unmarshal(data, &videos); err != nil {
		var singleVideo VideoJSON
		if err := json.Unmarshal(data, &singleVideo); err != nil {
			return nil, fmt.Errorf("failed to parse JSON: %w", err)
		}
		videos = []VideoJSON{singleVideo}
	}

	return videos, nil
}

// GetLatestUploadDateVideoID returns the youtube_id of the video with the latest upload_date.
// This is used as the starting point for --show_new_streams / --add_new_streams when no video_id is provided.
func GetLatestUploadDateVideoID() (string, error) {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return "", fmt.Errorf("DATABASE_URL environment variable is required")
	}

	conn, err := pgx.Connect(context.Background(), databaseURL)
	if err != nil {
		return "", fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(context.Background())

	return GetLatestUploadDateVideoIDWithConn(context.Background(), conn)
}

// GetLatestUploadDateVideoIDWithConn is the testable version using a provided connection.
func GetLatestUploadDateVideoIDWithConn(ctx context.Context, conn *pgx.Conn) (string, error) {
	var videoID string
	err := conn.QueryRow(ctx, `
		SELECT youtube_id FROM videos
		WHERE live_status = 'vod'
		ORDER BY upload_date DESC
		LIMIT 1`).Scan(&videoID)
	if err == pgx.ErrNoRows {
		return "", fmt.Errorf("no videos found in database")
	}
	if err != nil {
		return "", fmt.Errorf("failed to query latest video: %w", err)
	}
	return videoID, nil
}

// GetVideoIDsWithLatestUploadDate returns all youtube_ids that have the latest (max) upload_date.
// These are the videos that docker will return as duplicates and need to be filtered out.
func GetVideoIDsWithLatestUploadDate() (map[string]bool, error) {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return nil, fmt.Errorf("DATABASE_URL environment variable is required")
	}

	conn, err := pgx.Connect(context.Background(), databaseURL)
	if err != nil {
		return nil, fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(context.Background())

	return GetVideoIDsWithLatestUploadDateWithConn(context.Background(), conn)
}

// GetVideoIDsWithLatestUploadDateWithConn is the testable version using a provided connection.
func GetVideoIDsWithLatestUploadDateWithConn(ctx context.Context, conn *pgx.Conn) (map[string]bool, error) {
	rows, err := conn.Query(ctx, `
		SELECT youtube_id FROM videos
		WHERE live_status = 'vod'
		  AND upload_date::date = (SELECT MAX(upload_date::date) FROM videos WHERE live_status = 'vod')`)
	if err != nil {
		return nil, fmt.Errorf("failed to query videos with latest upload date: %w", err)
	}
	defer rows.Close()

	result := make(map[string]bool)
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("failed to scan video id: %w", err)
		}
		result[id] = true
	}
	return result, nil
}

// ImportMatchesFromJSON reads a JSON file and imports all matches to the database.
// The JSON can be either a single VideoJSON object or an array of VideoJSON objects.
// Requires DATABASE_URL environment variable to be set.
func ImportMatchesFromJSON(jsonFilePath string) error {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return fmt.Errorf("DATABASE_URL environment variable is required")
	}

	conn, err := pgx.Connect(context.Background(), databaseURL)
	if err != nil {
		return fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(context.Background())

	return ImportMatchesFromJSONWithConn(context.Background(), conn, jsonFilePath)
}

// ImportMatchesFromJSONWithConn reads a JSON file and imports all matches to the database
// using the provided connection.
func ImportMatchesFromJSONWithConn(ctx context.Context, conn *pgx.Conn, jsonFilePath string, clientOpts ...func(*wtt_api.WTTClient)) error {
	data, err := os.ReadFile(jsonFilePath)
	if err != nil {
		return fmt.Errorf("failed to read JSON file: %w", err)
	}

	var videos []VideoJSON
	if err := json.Unmarshal(data, &videos); err != nil {
		var singleVideo VideoJSON
		if err := json.Unmarshal(data, &singleVideo); err != nil {
			return fmt.Errorf("failed to parse JSON: %w", err)
		}
		videos = []VideoJSON{singleVideo}
	}

	if len(videos) == 0 {
		return fmt.Errorf("no videos found in JSON file")
	}

	fmt.Printf("Found %d video(s) in JSON file\n", len(videos))

	client := wtt_api.NewWTTClient(clientOpts...)
	wttEvents, _ := client.FetchDropdownEvents(ctx)

	for videoIdx, videoJSON := range videos {
		fmt.Printf("\n[%d/%d] Processing video: %s\n", videoIdx+1, len(videos), videoJSON.VideoTitle)
		fmt.Printf("Video ID: %s\n", videoJSON.VideoID)
		fmt.Printf("Found %d matches\n", len(videoJSON.Matches))

		uploadDate, err := parseUploadDate(videoJSON.UploadDate)
		if err != nil {
			fmt.Printf("Warning: %v, using current time\n", err)
			uploadDate = time.Now()
		}

		tournamentName, tournamentYear, day, err := ResolveTournamentFromTitle(videoJSON.VideoTitle, uploadDate.Year(), wttEvents)
		if err != nil {
			return fmt.Errorf("failed to parse tournament from title: %w", err)
		}
		fmt.Printf("Tournament: %s (%d)\n", tournamentName, tournamentYear)
		fmt.Printf("Day: %s\n", day)

		tx, err := conn.Begin(ctx)
		if err != nil {
			return err
		}
		defer tx.Rollback(ctx)

		// Get or Create Tournament
		var tournamentID int
		err = tx.QueryRow(ctx, "SELECT id FROM tournaments WHERE name=$1 AND year=$2",
			tournamentName, tournamentYear).Scan(&tournamentID)
		if err == pgx.ErrNoRows {
			err = tx.QueryRow(ctx, "INSERT INTO tournaments (name, year) VALUES ($1, $2) RETURNING id",
				tournamentName, tournamentYear).Scan(&tournamentID)
			if err != nil {
				return fmt.Errorf("failed to create tournament '%s' %d: %w", tournamentName, tournamentYear, err)
			}
			fmt.Printf("Created new tournament: %s (%d)\n", tournamentName, tournamentYear)
		} else if err != nil {
			return fmt.Errorf("failed to query tournament: %w", err)
		}

		fmt.Printf("Upload Date: %s\n", uploadDate.Format("2006-01-02"))

		liveStatus := "vod"
		var liveHeadSq *int
		if videoJSON.IsLive {
			liveStatus = "is_live"
			liveHeadSq = videoJSON.LiveHeadSq
		}

		var videoID int

		err = tx.QueryRow(ctx, "SELECT id FROM videos WHERE youtube_id=$1", videoJSON.VideoID).Scan(&videoID)
		if err == pgx.ErrNoRows {
			err = tx.QueryRow(ctx, `
				INSERT INTO videos (youtube_id, title, upload_date, day, is_live, live_status, live_head_sq)
				VALUES ($1, $2, $3, $4, $5, $6, $7)
				RETURNING id`,
				videoJSON.VideoID, videoJSON.VideoTitle, uploadDate, day, videoJSON.IsLive, liveStatus, liveHeadSq).Scan(&videoID)
			if err != nil {
				return fmt.Errorf("failed to create video: %w", err)
			}
			fmt.Printf("Created video record with ID: %d (live=%v)\n", videoID, videoJSON.IsLive)
		} else if err != nil {
			return fmt.Errorf("failed to query video: %w", err)
		} else {
			_, err = tx.Exec(ctx, `UPDATE videos SET title=$1, upload_date=$2, day=$3, is_live=$4, live_status=$5, live_head_sq=$6 WHERE id=$7`,
				videoJSON.VideoTitle, uploadDate, day, videoJSON.IsLive, liveStatus, liveHeadSq, videoID)
			if err != nil {
				return fmt.Errorf("failed to update video: %w", err)
			}
			fmt.Printf("Video already exists (ID: %d, live=%v), updating matches...\n", videoID, videoJSON.IsLive)

			if !videoJSON.IsLive {
				_, err = tx.Exec(ctx, `
					DELETE FROM match_participants 
					WHERE match_id IN (SELECT id FROM matches WHERE video_id=$1)`, videoID)
				if err != nil {
					return fmt.Errorf("failed to delete old match participants: %w", err)
				}

				result, err := tx.Exec(ctx, "DELETE FROM matches WHERE video_id=$1", videoID)
				if err != nil {
					return fmt.Errorf("failed to delete old matches: %w", err)
				}
				fmt.Printf("Deleted %d existing matches\n", result.RowsAffected())
			}
		}

		// Handle processing error: save error to DB and skip match import
		if videoJSON.Error != "" {
			fmt.Printf("Processing error for video: %s\n", videoJSON.Error)
			_, err = tx.Exec(ctx,
				`UPDATE videos SET processing_error = $1 WHERE id = $2`,
				videoJSON.Error, videoID)
			if err != nil {
				return fmt.Errorf("failed to save processing_error: %w", err)
			}

			if err := tx.Commit(ctx); err != nil {
				return fmt.Errorf("failed to commit: %w", err)
			}
			fmt.Printf("Saved processing error for video (no matches imported)\n")
			continue
		}

		// Clear any previous processing error on successful re-import
		_, err = tx.Exec(ctx,
			`UPDATE videos SET processing_error = NULL WHERE id = $1`, videoID)
		if err != nil {
			return fmt.Errorf("failed to clear processing_error: %w", err)
		}

		// Sort matches by timestamp chronologically
		sort.Slice(videoJSON.Matches, func(i, j int) bool {
			return videoJSON.Matches[i].Timestamp < videoJSON.Matches[j].Timestamp
		})

		var existingMatches []existingVideoMatch
		if videoJSON.IsLive {
			existingMatches, err = loadExistingVideoMatches(ctx, tx, videoID)
			if err != nil {
				return err
			}
		}

		for i, matchJSON := range videoJSON.Matches {
			teamA := parsePlayerName(matchJSON.Player1)
			teamB := parsePlayerName(matchJSON.Player2)
			isDoubles := len(teamA) > 1 || len(teamB) > 1

			// Calculate match duration:
			// Next match start - current match start; for the last match, leave NULL while live.
			var durationSeconds *int
			if i+1 < len(videoJSON.Matches) {
				d := videoJSON.Matches[i+1].Timestamp - matchJSON.Timestamp
				if d > 0 {
					durationSeconds = &d
				}
			} else if !videoJSON.IsLive && videoJSON.VideoDuration > matchJSON.Timestamp {
				d := videoJSON.VideoDuration - matchJSON.Timestamp
				if d > 0 {
					durationSeconds = &d
				}
			}

			if videoJSON.IsLive {
				if matchedIdx := findMatchingExistingMatch(existingMatches, matchJSON.Timestamp, teamA, teamB); matchedIdx >= 0 {
					existingMatches[matchedIdx].claimed = true
					_, err = tx.Exec(ctx, `
						UPDATE matches
						SET video_offset_seconds = $1, duration_seconds = $2, start_sq = $3
						WHERE id = $4`,
						matchJSON.Timestamp, durationSeconds, matchJSON.StartSq, existingMatches[matchedIdx].id)
					if err != nil {
						return fmt.Errorf("failed to update existing live match %d: %w", existingMatches[matchedIdx].id, err)
					}
					continue
				}
			}

			if err := insertMatchWithParticipants(ctx, tx, tournamentID, videoID, matchJSON, durationSeconds, teamA, teamB, isDoubles); err != nil {
				return fmt.Errorf("failed to create match %d: %w", i+1, err)
			}

			matchType := "Singles"
			if isDoubles {
				matchType = "Doubles"
			}
			fmt.Printf("  Match %d: %s vs %s (%s) at %ds\n",
				i+1, matchJSON.Player1, matchJSON.Player2, matchType, matchJSON.Timestamp)
		}

		if err := updateSessionsForDay(ctx, tx, tournamentID, day); err != nil {
			return fmt.Errorf("failed to update sessions: %w", err)
		}

		if err := tx.Commit(ctx); err != nil {
			return fmt.Errorf("failed to commit: %w", err)
		}
		fmt.Printf("Successfully added %d matches from video\n", len(videoJSON.Matches))

		// Automatically align tournament matches with official WTT results and assign stages
		if err := AlignTournamentWithWTT(ctx, conn, tournamentName, tournamentYear, clientOpts...); err != nil {
			fmt.Printf("Notice: WTT alignment for %s (%d): %v\n", tournamentName, tournamentYear, err)
		}
	}

	fmt.Printf("\n=== Summary ===\n")
	fmt.Printf("Processed %d video(s) from JSON file\n", len(videos))
	return nil
}

func updateSessionsForDay(ctx context.Context, tx pgx.Tx, tournamentID int, day string) error {
	// 1. Fetch all matches for this tournament and day, sorted chronologically
	rows, err := tx.Query(ctx, `
		SELECT m.id 
		FROM matches m
		JOIN videos v ON m.video_id = v.id
		WHERE m.tournament_id = $1 AND v.day = $2
		ORDER BY FLOOR(EXTRACT(EPOCH FROM (v.upload_date - (SELECT MIN(upload_date) FROM videos WHERE tournament_id = $1 AND day = $2))) / 1800) ASC, m.video_offset_seconds ASC
	`, tournamentID, day)
	if err != nil {
		return fmt.Errorf("failed to query matches for session update: %w", err)
	}

	var matchIDs []int
	for rows.Next() {
		var id int
		if err := rows.Scan(&id); err != nil {
			return err
		}
		matchIDs = append(matchIDs, id)
	}
	rows.Close()

	if len(matchIDs) == 0 {
		return nil
	}

	// 2. Fetch participants for these matches
	participantRows, err := tx.Query(ctx, `
		SELECT match_id, player_id
		FROM match_participants
		WHERE match_id = ANY($1)
	`, matchIDs)
	if err != nil {
		return fmt.Errorf("failed to query participants for session update: %w", err)
	}

	matchPlayers := make(map[int][]int)
	for participantRows.Next() {
		var matchID, playerID int
		if err := participantRows.Scan(&matchID, &playerID); err != nil {
			return err
		}
		matchPlayers[matchID] = append(matchPlayers[matchID], playerID)
	}
	participantRows.Close()

	// 3. Assign sessions
	playerMatchCount := make(map[int]int)
	for _, matchID := range matchIDs {
		session := 1
		players := matchPlayers[matchID]
		for _, playerID := range players {
			if count := playerMatchCount[playerID]; count+1 > session {
				session = count + 1
			}
		}

		for _, playerID := range players {
			playerMatchCount[playerID] = session
		}

		// Update the match in the DB
		_, err := tx.Exec(ctx, "UPDATE matches SET session = $1 WHERE id = $2", session, matchID)
		if err != nil {
			return fmt.Errorf("failed to update session for match %d: %w", matchID, err)
		}
	}

	return nil
}


// GetRecentUploadDateVideoIDs returns a list of youtube_ids ordered by upload_date DESC up to the given limit.
func GetRecentUploadDateVideoIDs(limit int) ([]string, error) {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return nil, fmt.Errorf("DATABASE_URL environment variable is required")
	}

	conn, err := pgx.Connect(context.Background(), databaseURL)
	if err != nil {
		return nil, fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(context.Background())

	return GetRecentUploadDateVideoIDsWithConn(context.Background(), conn, limit)
}

func GetRecentUploadDateVideoIDsWithConn(ctx context.Context, conn *pgx.Conn, limit int) ([]string, error) {
	var ids []string
	rows, err := conn.Query(ctx, `
		SELECT youtube_id FROM videos
		WHERE live_status = 'vod'
		ORDER BY upload_date DESC
		LIMIT $1`, limit)
	if err != nil {
		return nil, fmt.Errorf("failed to query recent videos: %w", err)
	}
	defer rows.Close()

	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, fmt.Errorf("failed to scan video id: %w", err)
		}
		ids = append(ids, id)
	}
	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("rows iteration error: %w", err)
	}
	
	if len(ids) == 0 {
		return nil, fmt.Errorf("no videos found in database")
	}
	
	return ids, nil
}

type existingVideoMatch struct {
	id      int
	offset  int
	teamA   []string
	teamB   []string
	claimed bool
}

func normalizeTeamKey(team []string) string {
	norm := make([]string, 0, len(team))
	for _, p := range team {
		s := strings.ToLower(strings.TrimSpace(p))
		if s != "" {
			norm = append(norm, s)
		}
	}
	sort.Strings(norm)
	return strings.Join(norm, "/")
}

func loadExistingVideoMatches(ctx context.Context, tx pgx.Tx, videoID int) ([]existingVideoMatch, error) {
	rows, err := tx.Query(ctx, `
		SELECT m.id, m.video_offset_seconds,
			COALESCE((SELECT string_agg(p.name, '/' ORDER BY p.name) FROM match_participants mp JOIN players p ON mp.player_id = p.id WHERE mp.match_id = m.id AND mp.side = 'A'), ''),
			COALESCE((SELECT string_agg(p.name, '/' ORDER BY p.name) FROM match_participants mp JOIN players p ON mp.player_id = p.id WHERE mp.match_id = m.id AND mp.side = 'B'), '')
		FROM matches m
		WHERE m.video_id = $1
		ORDER BY m.video_offset_seconds ASC`, videoID)
	if err != nil {
		return nil, fmt.Errorf("failed to query existing video matches: %w", err)
	}
	defer rows.Close()

	var result []existingVideoMatch
	for rows.Next() {
		var id, offset int
		var aStr, bStr string
		if err := rows.Scan(&id, &offset, &aStr, &bStr); err != nil {
			return nil, fmt.Errorf("failed to scan existing match: %w", err)
		}
		result = append(result, existingVideoMatch{
			id:     id,
			offset: offset,
			teamA:  strings.Split(aStr, "/"),
			teamB:  strings.Split(bStr, "/"),
		})
	}
	return result, rows.Err()
}

func findMatchingExistingMatch(existing []existingVideoMatch, offset int, teamA, teamB []string) int {
	keyA := normalizeTeamKey(teamA)
	keyB := normalizeTeamKey(teamB)
	for i, ex := range existing {
		if ex.claimed {
			continue
		}
		exA := normalizeTeamKey(ex.teamA)
		exB := normalizeTeamKey(ex.teamB)
		samePlayers := (exA == keyA && exB == keyB) || (exA == keyB && exB == keyA)
		if samePlayers {
			return i
		}
	}
	for i, ex := range existing {
		if ex.claimed {
			continue
		}
		diff := ex.offset - offset
		if diff < 0 {
			diff = -diff
		}
		if diff <= 60 {
			return i
		}
	}
	return -1
}

func linkTeamPlayers(ctx context.Context, tx pgx.Tx, matchID int, team []string, side string) error {
	for _, name := range team {
		var playerID int
		err := tx.QueryRow(ctx, "SELECT id FROM players WHERE name=$1", name).Scan(&playerID)
		if err == pgx.ErrNoRows {
			err = tx.QueryRow(ctx, "INSERT INTO players (name) VALUES ($1) RETURNING id", name).Scan(&playerID)
		}
		if err != nil {
			return fmt.Errorf("failed to handle player %s: %w", name, err)
		}
		if _, err := tx.Exec(ctx,
			`INSERT INTO match_participants (match_id, player_id, side) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING`,
			matchID, playerID, side); err != nil {
			return fmt.Errorf("failed to link player %s: %w", name, err)
		}
	}
	return nil
}

func insertMatchWithParticipants(
	ctx context.Context,
	tx pgx.Tx,
	tournamentID, videoID int,
	matchJSON MatchJSON,
	durationSeconds *int,
	teamA, teamB []string,
	isDoubles bool,
) error {
	var matchID int
	err := tx.QueryRow(ctx, `
		INSERT INTO matches (tournament_id, video_offset_seconds, duration_seconds, start_sq, is_doubles, video_id, wtt_round, stage_order, is_broadcast_match)
		VALUES ($1, $2, $3, $4, $5, $6, 'Round Match', 1, false)
		RETURNING id`,
		tournamentID, matchJSON.Timestamp, durationSeconds, matchJSON.StartSq, isDoubles, videoID).Scan(&matchID)
	if err != nil {
		return err
	}
	if err := linkTeamPlayers(ctx, tx, matchID, teamA, "A"); err != nil {
		return err
	}
	return linkTeamPlayers(ctx, tx, matchID, teamB, "B")
}

// MarkEndedLiveVideosProcessing marks previously-live videos not in activeLiveIDs as 'processing'.
func MarkEndedLiveVideosProcessing(ctx context.Context, conn *pgx.Conn, activeLiveIDs []string) (int64, error) {
	if activeLiveIDs == nil {
		activeLiveIDs = []string{}
	}
	tag, err := conn.Exec(ctx, `
		UPDATE videos
		SET is_live = false, live_status = 'processing'
		WHERE (is_live = true OR live_status = 'is_live')
		  AND NOT (youtube_id = ANY($1))`, activeLiveIDs)
	if err != nil {
		return 0, fmt.Errorf("failed to mark ended live videos processing: %w", err)
	}
	return tag.RowsAffected(), nil
}

// MarkEndedLiveVideosProcessingFromEnv marks ended live videos as processing using DATABASE_URL.
func MarkEndedLiveVideosProcessingFromEnv(activeLiveIDs []string) (int64, error) {
	databaseURL := os.Getenv("DATABASE_URL")
	if databaseURL == "" {
		return 0, fmt.Errorf("DATABASE_URL environment variable is required")
	}
	ctx := context.Background()
	conn, err := pgx.Connect(ctx, databaseURL)
	if err != nil {
		return 0, fmt.Errorf("failed to connect to database: %w", err)
	}
	defer conn.Close(ctx)
	return MarkEndedLiveVideosProcessing(ctx, conn, activeLiveIDs)
}
