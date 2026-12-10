package importer

import (
	"context"
	"fmt"
	"regexp"
	"strings"
	"time"

	"wtt-youtube-organizer/wtt_api"

	"github.com/jackc/pgx/v5"
)

var (
	wttSponsorRegex = regexp.MustCompile(`(?i)\s+(presented|powered|sponsored)\s+by\s+.*$`)
	wttYearRegex    = regexp.MustCompile(`\b20\d{2}\b`)
)

// QueryTournamentDBMatches queries all matches for a tournament from PostgreSQL
func QueryTournamentDBMatches(ctx context.Context, conn *pgx.Conn, tournamentName string, year int) ([]wtt_api.DBMatchRecord, error) {
	query := `
		SELECT 
			m.id,
			m.tournament_id,
			t.name AS tournament_name,
			t.year AS tournament_year,
			m.video_id,
			v.youtube_id,
			v.title AS video_title,
			COALESCE(v.day, '') AS day,
			COALESCE(m.session, 1) AS session,
			m.video_offset_seconds,
			COALESCE(m.duration_seconds, 0) AS duration_seconds,
			m.is_doubles,
			COALESCE((SELECT string_agg(p.name, ' & ' ORDER BY p.name) FROM match_participants mp JOIN players p ON mp.player_id = p.id WHERE mp.match_id = m.id AND mp.side = 'A'), '') AS team_a,
			COALESCE((SELECT string_agg(p.name, ' & ' ORDER BY p.name) FROM match_participants mp JOIN players p ON mp.player_id = p.id WHERE mp.match_id = m.id AND mp.side = 'B'), '') AS team_b,
			v.stream_start_utc,
			m.created_at
		FROM matches m
		JOIN tournaments t ON m.tournament_id = t.id
		JOIN videos v ON m.video_id = v.id
		WHERE t.name ILIKE $1 AND ($2 = 0 OR t.year = $2)
		ORDER BY m.id;
	`
	rows, err := conn.Query(ctx, query, "%"+tournamentName+"%", year)
	if err != nil {
		return nil, fmt.Errorf("failed to query DB matches: %w", err)
	}
	defer rows.Close()

	var matches []wtt_api.DBMatchRecord
	for rows.Next() {
		var m wtt_api.DBMatchRecord
		err := rows.Scan(
			&m.ID,
			&m.TournamentID,
			&m.TournamentName,
			&m.TournamentYear,
			&m.VideoID,
			&m.YoutubeID,
			&m.VideoTitle,
			&m.Day,
			&m.Session,
			&m.VideoOffsetSeconds,
			&m.DurationSeconds,
			&m.IsDoubles,
			&m.TeamA,
			&m.TeamB,
			&m.StreamStartUTC,
			&m.CreatedAt,
		)
		if err != nil {
			return nil, fmt.Errorf("failed to scan DB match: %w", err)
		}
		matches = append(matches, m)
	}
	return matches, nil
}

// PersistMatchedRecordsBatch updates matches in PostgreSQL with official WTT data and resolved stages via pgx.Batch
func PersistMatchedRecordsBatch(ctx context.Context, conn *pgx.Conn, matches []wtt_api.MatchedRecord) (int, error) {
	batch := &pgx.Batch{}
	count := 0

	for _, m := range matches {
		if m.DBMatch == nil || m.IsDuplicate {
			continue
		}

		var wttMatchID *int64
		if m.WTTMatchID > 0 {
			wttMatchID = &m.WTTMatchID
		}

		var startTime *time.Time
		if m.WTTMatchStartUTC != "" {
			if t, err := time.Parse("02/01/2006 15:04:05", m.WTTMatchStartUTC); err == nil {
				startTime = &t
			} else if t, err := time.Parse(time.RFC3339, m.WTTMatchStartUTC); err == nil {
				startTime = &t
			}
		}

		stage := m.WTTRound
		if stage == "" {
			stage = "Round Match"
		}
		stageOrder := m.StageOrder
		if stageOrder <= 0 {
			stageOrder = 1
		}

		batch.Queue(`
			UPDATE matches SET
				wtt_match_id = $1,
				wtt_round = $2,
				stage_order = $3,
				is_broadcast_match = $4,
				wtt_gender = $5,
				wtt_score = $6,
				wtt_game_scores = $7,
				wtt_match_start_utc = $8,
				is_doubles = CASE WHEN $10 = true THEN true ELSE is_doubles END
			WHERE id = $9;
		`,
			wttMatchID,
			stage,
			stageOrder,
			m.IsBroadcastMatch,
			m.WTTGender,
			m.WTTScore,
			m.WTTGameScores,
			startTime,
			m.DBMatch.ID,
			m.IsDoubles,
		)
		count++

		// Update match_participants with official WTT player names and canonical casing
		if m.WTTMatch != nil && len(m.WTTMatch.MatchCard.Competitors) >= 2 {
			compA := m.WTTMatch.MatchCard.Competitors[0]
			compB := m.WTTMatch.MatchCard.Competitors[1]

			if m.IsDoubles && len(compA.Players) >= 2 && len(compB.Players) >= 2 {
				batch.Queue(`DELETE FROM match_participants WHERE match_id = $1;`, m.DBMatch.ID)
				count++

				for _, p := range compA.Players {
					playerName := sanitizePlayerName(p.PlayerName)
					if playerName != "" {
						var playerID int
						err := conn.QueryRow(ctx, "SELECT id FROM players WHERE name = $1", playerName).Scan(&playerID)
						if err == pgx.ErrNoRows {
							_ = conn.QueryRow(ctx, "INSERT INTO players (name) VALUES ($1) RETURNING id", playerName).Scan(&playerID)
						}
						if playerID > 0 {
							batch.Queue(`INSERT INTO match_participants (match_id, player_id, side) VALUES ($1, $2, 'A') ON CONFLICT DO NOTHING;`, m.DBMatch.ID, playerID)
							count++
						}
					}
				}
				for _, p := range compB.Players {
					playerName := sanitizePlayerName(p.PlayerName)
					if playerName != "" {
						var playerID int
						err := conn.QueryRow(ctx, "SELECT id FROM players WHERE name = $1", playerName).Scan(&playerID)
						if err == pgx.ErrNoRows {
							_ = conn.QueryRow(ctx, "INSERT INTO players (name) VALUES ($1) RETURNING id", playerName).Scan(&playerID)
						}
						if playerID > 0 {
							batch.Queue(`INSERT INTO match_participants (match_id, player_id, side) VALUES ($1, $2, 'B') ON CONFLICT DO NOTHING;`, m.DBMatch.ID, playerID)
							count++
						}
					}
				}
			} else if !m.IsDoubles {
				nameA := sanitizePlayerName(compA.CompetitorName)
				nameB := sanitizePlayerName(compB.CompetitorName)
				if nameA != "" && nameB != "" {
					batch.Queue(`DELETE FROM match_participants WHERE match_id = $1;`, m.DBMatch.ID)
					count++

					var pA, pB int
					errA := conn.QueryRow(ctx, "SELECT id FROM players WHERE name = $1", nameA).Scan(&pA)
					if errA == pgx.ErrNoRows {
						_ = conn.QueryRow(ctx, "INSERT INTO players (name) VALUES ($1) RETURNING id", nameA).Scan(&pA)
					}
					errB := conn.QueryRow(ctx, "SELECT id FROM players WHERE name = $1", nameB).Scan(&pB)
					if errB == pgx.ErrNoRows {
						_ = conn.QueryRow(ctx, "INSERT INTO players (name) VALUES ($1) RETURNING id", nameB).Scan(&pB)
					}

					if pA > 0 {
						batch.Queue(`INSERT INTO match_participants (match_id, player_id, side) VALUES ($1, $2, 'A') ON CONFLICT DO NOTHING;`, m.DBMatch.ID, pA)
						count++
					}
					if pB > 0 {
						batch.Queue(`INSERT INTO match_participants (match_id, player_id, side) VALUES ($1, $2, 'B') ON CONFLICT DO NOTHING;`, m.DBMatch.ID, pB)
						count++
					}
				}
			}
		}
	}

	if count == 0 {
		return 0, nil
	}

	br := conn.SendBatch(ctx, batch)
	defer br.Close()

	for i := 0; i < count; i++ {
		_, err := br.Exec()
		if err != nil {
			return i, fmt.Errorf("batch exec failed at %d: %w", i, err)
		}
	}

	return count, nil
}

// AlignTournamentWithWTT aligns the given tournament's matches with official WTT results and persists stages.
func AlignTournamentWithWTT(ctx context.Context, conn *pgx.Conn, tournamentName string, year int, opts ...func(*wtt_api.WTTClient)) error {
	client := wtt_api.NewWTTClient(opts...)
	eventID, eventName, err := client.FindEventIDByQuery(ctx, tournamentName, year)
	if err != nil {
		return fmt.Errorf("WTT event not found: %w", err)
	}

	wttMatches, err := client.FetchOfficialResults(ctx, eventID)
	if err != nil {
		return fmt.Errorf("WTT results unavailable: %w", err)
	}

	dbMatches, err := QueryTournamentDBMatches(ctx, conn, tournamentName, year)
	if err != nil {
		return fmt.Errorf("failed to query DB matches: %w", err)
	}

	report := wtt_api.AlignMatches(tournamentName, year, eventID, dbMatches, wttMatches, 0.70)
	count, err := PersistMatchedRecordsBatch(ctx, conn, report.Matches)
	if err != nil {
		return fmt.Errorf("failed to persist matches: %w", err)
	}

	fmt.Printf("Successfully aligned %d matches with WTT Event %s (%d)\n", count, eventName, eventID)
	return nil
}

// AlignRecentUnmatchedTournaments queries PostgreSQL for any tournaments that have matches
// created in the last 2 days, normalizes fallback tournament names, merges duplicate tournament records,
// and re-runs official WTT alignment to update stages and canonical player names.
func AlignRecentUnmatchedTournaments(ctx context.Context, conn *pgx.Conn, opts ...func(*wtt_api.WTTClient)) (int, error) {
	client := wtt_api.NewWTTClient(opts...)
	dropdown, err := client.FetchDropdownEvents(ctx)
	if err != nil {
		return 0, fmt.Errorf("failed to fetch WTT dropdown events: %w", err)
	}

	// 1. Find all tournaments with matches created in the last 2 days
	query := `
		SELECT DISTINCT t.id, t.name, t.year
		FROM tournaments t
		JOIN matches m ON m.tournament_id = t.id
		WHERE m.created_at >= NOW() - INTERVAL '2 days'
		ORDER BY t.year DESC;
	`
	rows, err := conn.Query(ctx, query)
	if err != nil {
		return 0, fmt.Errorf("failed to query recent tournaments: %w", err)
	}
	defer rows.Close()

	type tourRecord struct {
		id   int
		name string
		year int
	}
	var recentTours []tourRecord
	for rows.Next() {
		var tr tourRecord
		if err := rows.Scan(&tr.id, &tr.name, &tr.year); err == nil {
			recentTours = append(recentTours, tr)
		}
	}
	rows.Close()

	if len(recentTours) == 0 {
		return 0, nil
	}

	alignedCount := 0
	for _, tr := range recentTours {
		// A. Resolve canonical tournament name from WTT API
		eventID, _, err := client.FindEventIDByQuery(ctx, tr.name, tr.year)
		if err != nil {
			// If lookup failed on fallback name, strip sponsor noise from the DB query name and retry
			cleanQuery := strings.TrimSpace(wttYearRegex.ReplaceAllString(wttSponsorRegex.ReplaceAllString(tr.name, ""), ""))
			if cleanQuery != "" && cleanQuery != tr.name {
				eventID, _, err = client.FindEventIDByQuery(ctx, cleanQuery, tr.year)
			}
		}
		if err != nil {
			fmt.Printf("[PERIODIC-ALIGN] Event not found in WTT for %q (%d): %v\n", tr.name, tr.year, err)
			continue
		}

		canonicalName := tr.name
		for _, e := range dropdown {
			if e.EventID == eventID {
				clean := strings.TrimSpace(wttYearRegex.ReplaceAllString(wttSponsorRegex.ReplaceAllString(e.EventName, ""), ""))
				if clean != "" {
					canonicalName = clean
				}
				break
			}
		}

		// If current name is non-canonical (e.g. fallback name with sponsors)
		if canonicalName != tr.name {
			fmt.Printf("[PERIODIC-ALIGN] Normalizing tournament %d %q -> canonical %q\n", tr.id, tr.name, canonicalName)
			var existingCanonicalID int
			err := conn.QueryRow(ctx, "SELECT id FROM tournaments WHERE name = $1 AND year = $2 AND id != $3",
				canonicalName, tr.year, tr.id).Scan(&existingCanonicalID)

			if err == nil && existingCanonicalID > 0 {
				fmt.Printf("[PERIODIC-ALIGN] Merging duplicate tournament %d into canonical tournament %d (%q)\n",
					tr.id, existingCanonicalID, canonicalName)
				_, err = conn.Exec(ctx, "UPDATE matches SET tournament_id = $1 WHERE tournament_id = $2", existingCanonicalID, tr.id)
				if err != nil {
					fmt.Printf("[PERIODIC-ALIGN] Failed to move matches from %d to %d: %v\n", tr.id, existingCanonicalID, err)
				} else {
					_, _ = conn.Exec(ctx, "DELETE FROM tournaments WHERE id = $1", tr.id)
				}
			} else {
				_, _ = conn.Exec(ctx, "UPDATE tournaments SET name = $1 WHERE id = $2", canonicalName, tr.id)
			}
		}

		// B. Run full match alignment on the canonical tournament
		if err := AlignTournamentWithWTT(ctx, conn, canonicalName, tr.year, opts...); err != nil {
			fmt.Printf("[PERIODIC-ALIGN] Match alignment notice for %s (%d): %v\n", canonicalName, tr.year, err)
		} else {
			alignedCount++
		}
	}

	return alignedCount, nil
}
